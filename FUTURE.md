# Future enhancements

Features left out of the first version, written so that Claude (or anyone) can turn an entry into a plan without rediscovering the background. Read [CLAUDE.md](CLAUDE.md) first for the architecture.

**How to use this file**

- Each entry has the same fields. *Goal*: what a user gains. *API*: a starting point, not a commitment. *libpq*: functions to bind; none are bound yet unless noted. *Touches*: files likely to change. *Pitfalls*: what is easy to get wrong. *Tests*: what proves it works. *Depends on*: other entries by ID.
- Sizes: S is a few hours for a person, M a day or two, L more.
- Entries marked **Decide** have an open question for the maintainer. Ask before building.
- Signatures here were not compiled. libpq facts come from its documentation; check them against the [libpq manual](https://www.postgresql.org/docs/current/libpq.html) when planning.
- When a feature ships, delete its entry and add it to CHANGELOG.md and README.md.

## Index

| ID | Feature | Size | Priority | Depends on |
|---|---|---|---|---|
| [types-datetime-uuid-json](#types-datetime-uuid-json) | Date, time, uuid and json types | M | High | |
| [column-metadata](#column-metadata) | Column source and declared type | S | Low | |
| [pooler-mode](#pooler-mode) | Work behind PgBouncer | S | Low | |
| [pool](#pool) | Connection pool | L | Low | |
| [async](#async) | Nonblocking API | L | Low | |
| [binary-results](#binary-results) | Binary result format | M | Low | benchmarks |
| [static-linking](#static-linking) | Link libpq statically | M | Low | |
| [large-objects](#large-objects) | Large object API | M | Low | |
| [benchmarks](#benchmarks) | Benchmark suite | S | Low | |

---

## types-datetime-uuid-json

- **Goal**: read and write `date`, `time`, `timestamp`, `timestamptz`, `interval`, `uuid`, `json` and `jsonb` as something better than `String`.
- **API**: **Decide** which Mojo types to use: new structs in `zou/types/`, or a third-party package. `FromSQL`/`ToSQL` extensions are enough to plug them in.
- **libpq**: none.
- **Touches**: `zou/oid.mojo`, `zou/enums.mojo`, `zou/types/`.
- **Pitfalls**:
  - The text form depends on the `DateStyle` and `IntervalStyle` settings. Either parse only ISO and set it when connecting, or raise on anything else.
  - `timestamptz` is printed in the session's `TimeZone` with an offset that can include minutes and seconds.
  - Timestamps can be `infinity`, `-infinity` or BC; years can exceed 9999.
  - `json` keeps the text exactly; `jsonb` normalizes it.
  - Reading these as `String` works today and must keep working.
- **Tests**: round trips, the edge cases above, and a session with a different time zone.

## column-metadata

- **Goal**: know where a column comes from and its declared type. slight has `column_decltype()`, `column_source()` and `column_metadata()`.
- **API**: `stmt.column_source(i)` with table OID and column number; `stmt.column_decltype(i)` such as `numeric(10,2)`.
- **libpq**: `PQftable`, `PQftablecol`, `PQfmod`, `PQfsize`.
- **Touches**: `zou/result.mojo` (`Column`), `zou/statement.mojo`.
- **Pitfalls**: names need a catalog query (`format_type(oid, typmod)`, `pg_attribute`), so don't look them up for every statement.
- **Tests**: a table column, an expression, a type with a modifier.

## pooler-mode

- **Goal**: work behind PgBouncer in transaction mode, where the next statement may run on another server connection.
- **API**: a documented setting. `prepare` could hold back preparing and use `PQexecParams` each time, as `Connection.execute` already does.
- **libpq**: none new.
- **Touches**: `zou/raw_statement.mojo` (a statement without a `name` is already sent unprepared), `zou/connection.mojo`.
- **Pitfalls**: recent PgBouncer versions support protocol-level prepared statements when configured to. Check the version and `max_prepared_statements` first: this may only need documentation.
- **Tests**: hard to automate; at least assert that `pg_prepared_statements` stays empty.

## pool

- **Goal**: reuse connections between threads.
- **API**: `ConnectionPool.open(conninfo, size)`, `with pool.connection() as db:`.
- **libpq**: none new; check `PQisthreadsafe`.
- **Touches**: new `zou/pool.mojo`.
- **Pitfalls**: roll back an open transaction before returning a connection, and consider `DISCARD ALL`, which also drops prepared statements, so flush the cache. **Decide** whether this belongs in zou; it depends on how mature Mojo's threading primitives are.
- **Tests**: a connection returned in the middle of a transaction, a dead one, exhaustion.

## async

- **Goal**: wait for the server without blocking the thread.
- **API**: open until Mojo's async support and an event loop settle. Not worth starting before that.
- **libpq**: `PQconnectStartParams`, `PQconnectPoll`, `PQsendQueryParams`, `PQconsumeInput`, `PQisBusy`, `PQgetResult`, `PQsocket`, `PQsetnonblocking`, `PQflush`.
- **Touches**: `zou/inner_connection.mojo`, plus a parallel public API.
- **Pitfalls**: keep decoding (`RawResult`) and placeholders shared with the blocking API.
- **Tests**: many concurrent queries on one thread.

## binary-results

- **Goal**: decode large results faster. Values arrive as text today.
- **API**: none, or a per-statement option.
- **libpq**: `resultFormat = 1`, `PQfformat`.
- **Touches**: `zou/inner_connection.mojo`, `zou/result.mojo`, `zou/types/value_ref.mojo`.
- **Pitfalls**: one format applies to all columns of a result, and binary makes every type zou doesn't know unreadable as `String`. Only usable when every column's type is known, which a prepared statement can tell from its metadata. Integers and floats are big-endian, `numeric` is base 10000.
- **Tests**: run the type tests in both formats.
- **Depends on**: benchmarks. Measure before building.

## static-linking

- **Goal**: programs that don't need libpq installed. slight has `-D SQLITE_STATIC`.
- **API**: `-D LIBPQ_STATIC`.
- **libpq**: all bound functions through `external_call`.
- **Touches**: every function in `zou/libpq/`, `pixi.toml`, a `test_static` task and workflow step.
- **Pitfalls**: a static libpq also needs `libpgcommon`, `libpgport`, OpenSSL, and often Kerberos, LDAP and ICU. conda-forge may only ship the shared library. Check that first. See "FFI" in slight's CLAUDE.md for the pattern.
- **Tests**: the whole suite, built statically.

## large-objects

- **Goal**: read and write large objects as streams; slight has incremental BLOB I/O.
- **API**: `tx.open_large_object(oid)` with `read`, `write` and `seek`.
- **libpq**: `lo_creat`, `lo_open`, `lo_read`, `lo_write`, `lo_lseek64`, `lo_truncate64`, `lo_close`, `lo_unlink`.
- **Touches**: new `zou/large_object.mojo`.
- **Pitfalls**: descriptors are only valid within a transaction. `bytea` is the better choice up to a few hundred MB, so check there is demand.
- **Tests**: write, seek and read, and use after the transaction ends.

## benchmarks

- **Goal**: measure overhead, and find regressions.
- **API**: `pixi run benchmarks`, as in slight.
- **libpq**: none.
- **Touches**: new `benchmarks/`, `pixi.toml`, `DEFAULT_PATHS` in `scripts/check_unused_imports.py`.
- **Pitfalls**: separate server time from client time. Decoding a large buffered result measures zou; `SELECT 1` measures the round trip.
- **Tests**: none.
