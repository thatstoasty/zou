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
| [placeholders-psycopg](#placeholders-psycopg) | `%s` and `%(name)s` placeholders | S | High | |
| [notices](#notices) | Handle notices and warnings | S | High | |
| [types-datetime-uuid-json](#types-datetime-uuid-json) | Date, time, uuid and json types | M | High | |
| [copy-in](#copy-in) | `COPY FROM STDIN` writer | M | High | |
| [copy-out](#copy-out) | `COPY TO STDOUT` reader | M | High | |
| [streaming](#streaming) | Row-by-row results | M | High | |
| [cancel](#cancel) | Cancel a running query | M | Medium | |
| [arrays](#arrays) | Array parameters and columns | M | Medium | |
| [statement-reprepare](#statement-reprepare) | Re-prepare after a schema change | S | Medium | |
| [connection-health](#connection-health) | Status, reset and ping | S | Medium | |
| [listen-notify](#listen-notify) | `LISTEN` / `NOTIFY` | M | Medium | |
| [pipeline](#pipeline) | Pipeline mode | L | Medium | |
| [server-cursors](#server-cursors) | Server-side cursors | M | Medium | |
| [transaction-prepare](#transaction-prepare) | `prepare` on `Transaction` and `Savepoint` | S | Medium | |
| [column-metadata](#column-metadata) | Column source and declared type | S | Low | |
| [pooler-mode](#pooler-mode) | Work behind PgBouncer | S | Low | |
| [pool](#pool) | Connection pool | L | Low | connection-health |
| [async](#async) | Nonblocking API | L | Low | |
| [binary-results](#binary-results) | Binary result format | M | Low | benchmarks |
| [static-linking](#static-linking) | Link libpq statically | M | Low | |
| [large-objects](#large-objects) | Large object API | M | Low | |
| [benchmarks](#benchmarks) | Benchmark suite | S | Low | |

---

## placeholders-psycopg

- **Goal**: accept psycopg's `%s` and `%(name)s`, so SQL written for Python runs unchanged.
- **API**: **Decide** between always on and opt-in. `%` is also the modulo operator, and psycopg requires writing it as `%%` once parameters are passed. Always-on would change the meaning of existing SQL such as `a %s` or `LIKE '%s'`. Suggested: opt-in per connection, `db.set_placeholder_style(PlaceholderStyle.pyformat)`.
- **libpq**: none.
- **Touches**: `zou/placeholder.mojo` (`ParsedSql`), `zou/connection.mojo`, `zou/cache.mojo` (the style must be part of the key if it can change).
- **Pitfalls**:
  - psycopg replaces `%s` inside string literals too; zou's scanner skips literals. Keep skipping them and document it.
  - `%%` must become `%`, which needs an `_Edit`, so that `original_offset` keeps mapping error positions correctly.
  - Each `%s` is a new number, whereas a repeated `%(name)s` reuses one.
  - `{":name": ...}` includes the colon today. Choose what the key is for `%(name)s`; psycopg users expect `"name"`.
  - Mixing styles in one statement should be an error.
- **Tests**: `test/test_placeholder.mojo`: both forms, `%%`, modulo when opted out, literals, comments, offsets with multibyte text.

## notices

- **Goal**: let programs see `NOTICE` and `WARNING` messages. Today libpq prints them to stderr.
- **API**: `db.set_notice_handler(handler)` where the handler receives a `PostgresError`-like value; `None` silences them.
- **libpq**: `PQsetNoticeReceiver`, `PQresultErrorField` (bound).
- **Touches**: `zou/libpq/handle.mojo`, `zou/libpq/connection.mojo`, `zou/inner_connection.mojo`, `zou/error.mojo` (`PostgresError.from_result` already reads every field).
- **Pitfalls**:
  - The receiver is a C callback with a `void*` argument. It must point at something with a stable address, and `Connection` is movable, so heap-allocate the state.
  - The callback can't raise, and must not call libpq on the same connection.
  - libpq frees the result passed to the callback; copy what you keep.
  - See `slight/hooks.mojo` for how the sister package passes Mojo callbacks to C.
- **Tests**: `DO $$ BEGIN RAISE NOTICE 'x'; END $$` reaches the handler, silencing works, and moving the connection doesn't break it.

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

## copy-in

- **Goal**: bulk-load rows with `COPY ... FROM STDIN`, the fastest way to insert.
- **API**: like psycopg:
  ```mojo
  with db.copy_in("COPY t (a, b) FROM STDIN") as copy:
      copy.write_row((1, "x"))
  # copy.write(bytes) for data that is already formatted
  ```
- **libpq**: `PQputCopyData`, `PQputCopyEnd`, `PQgetResult`, `PQexec` (bound).
- **Touches**: new `zou/copy.mojo`; `zou/inner_connection.mojo`, which currently refuses every COPY with SQLSTATE 0A000 and restores the connection. That stays the behavior for `execute` and `execute_batch`.
- **Pitfalls**:
  - Text format needs its own escaping: `\\`, `\t`, `\n`, `\r`, and `\N` for NULL. A `\.` line ends the data.
  - Leaving the block because of an error must call `PQputCopyEnd` with a message, so that nothing is loaded.
  - After `PQputCopyEnd`, call `PQgetResult` until it returns null; errors in the data are only reported there.
  - The connection can't be used for anything else meanwhile. Holding a mutable borrow of it, as `Transaction` does, expresses that.
  - Buffer rows: one `PQputCopyData` per row is slow.
- **Tests**: round trip of special characters and NULL, an aborted copy, a bad row, and use of the connection afterwards.

## copy-out

- **Goal**: read `COPY ... TO STDOUT`, for exports.
- **API**: `db.copy_out(sql)` returns an iterator over chunks of bytes, with `.rows()` to parse text format.
- **libpq**: `PQgetCopyData`, `PQgetResult`, `PQfreemem` (bound).
- **Touches**: `zou/copy.mojo`, `zou/inner_connection.mojo`.
- **Pitfalls**: `PQgetCopyData` returns -1 when done and -2 on error, and either way `PQgetResult` must be drained. Dropping the iterator early must drain or cancel, or the connection is unusable. `COPY (query)` takes no parameters.
- **Tests**: a large export, stopping early, an error halfway.
- **Depends on**: nothing, but share the unescaping code with `copy-in`.

## streaming

- **Goal**: process results larger than memory. Today every result is buffered.
- **API**: `stmt.stream(params)` returning an iterator that borrows the connection. `query()` stays buffered.
- **libpq**: `PQsendQueryPrepared`, `PQsendQueryParams`, `PQsetSingleRowMode`, `PQsetChunkedRowsMode` (libpq 17), `PQgetResult`.
- **Touches**: `zou/inner_connection.mojo`, `zou/statement.mojo`, `zou/row.mojo`, `zou/result.mojo`, `zou/libpq/types.mojo` (`PGRES_SINGLE_TUPLE`, `PGRES_TUPLES_CHUNK`).
- **Pitfalls**:
  - An error can arrive after rows were delivered, so iteration can fail. `Rows.raise_if_error()` does nothing today and exists for this; `MappedRows` shows the pattern.
  - The connection is busy until the result is drained. Dropping the iterator early must drain or cancel.
  - `Row` owns a share of its `RawResult`, so chunked rows can stay valid at the cost of keeping their chunk alive. Keep that property.
  - Prefer chunks: single-row mode allocates one result per row.
- **Tests**: `generate_series(1, 1000000)` with bounded memory, an early stop, an error halfway (`SELECT 1/(5-g) FROM generate_series(1, 10) g`).

## cancel

- **Goal**: stop a running query from another thread or a timeout. slight calls this `get_interrupt_handle()`.
- **API**: `var handle = db.cancel_handle(); handle.cancel()`.
- **libpq**: the encrypted API of libpq 17: `PQcancelCreate`, `PQcancelBlocking`, `PQcancelStatus`, `PQcancelErrorMessage`, `PQcancelFinish`. Avoid the older `PQcancel`, which doesn't use encryption.
- **Touches**: new `zou/cancel.mojo`, handle, `zou/connection.mojo`.
- **Pitfalls**: the handle must stay usable while the connection is mutably borrowed by a running query, so it can't borrow the connection. A cancel can arrive too late, or hit the next query. The query fails with `57014` (add a name to `SqlState`). `SET statement_timeout` already covers simple timeouts: say so in the README.
- **Tests**: cancel `SELECT pg_sleep(30)` from a second thread, then reuse the connection.

## arrays

- **Goal**: `List[Int]` as a parameter for `= ANY($1)`, and array columns read as `List[T]`.
- **API**: `db.execute("... WHERE id = ANY($1)", ([1, 2, 3],))`.
- **libpq**: none; text form `{1,2,NULL,"a b"}`.
- **Touches**: `zou/types/to_sql.mojo`, `zou/types/from_sql.mojo`, `zou/oid.mojo`.
- **Pitfalls**:
  - `List[Byte]` already means `bytea`, so `List[UInt8]` can't mean `smallint[]`.
  - `execute(sql, [1, 2])` means two parameters, `execute(sql, ([1, 2],))` one array. Document this prominently.
  - Quote elements that are empty, contain `{},"\` or whitespace, or read `NULL` in any case.
  - Nested arrays, and lower bounds other than 1 (`[0:2]={1,2,3}`).
- **Tests**: round trips per element type, NULL elements, quoting, an empty array.

## statement-reprepare

- **Goal**: recover automatically when a schema change breaks a cached statement.
- **API**: none. Today the first use after the change raises "cached plan must not change result type" and drops the statement from the cache; see `test_schema_change_drops_statement`.
- **libpq**: none new.
- **Touches**: `zou/statement.mojo` (`_run`), `zou/raw_statement.mojo`.
- **Pitfalls**: only possible outside a transaction, since inside one the error has already aborted it. The error is 0A000, which other failures share, so check that the statement came from the cache and retry at most once. Column metadata must be refreshed.
- **Tests**: extend that test: outside a transaction it succeeds, inside one it raises.

## connection-health

- **Goal**: find out whether a connection still works, and reconnect.
- **API**: `db.is_closed()`, `db.reset()`, and a free function `ping(conninfo) -> ServerStatus`.
- **libpq**: `PQstatus` (bound), `PQreset`, `PQpingParams`.
- **Touches**: `zou/connection.mojo`, `zou/inner_connection.mojo`.
- **Pitfalls**: `PQstatus` only notices a lost connection after a command fails. `PQreset` forgets prepared statements, so empty the cache without closing them on the server, and session state (`SET`, temporary tables, listens) is gone. A live `Statement` can't exist during `reset()` because it borrows the connection; keep it that way.
- **Tests**: `pg_terminate_backend` (see `test_server_closes_connection`), then `reset()` and a cached statement.

## listen-notify

- **Goal**: receive `NOTIFY` messages.
- **API**: `db.listen("channel")`, `db.notifications(timeout)` returning `Notification(channel, payload, pid)`.
- **libpq**: `PQnotifies`, `PQconsumeInput`, `PQsocket` or `PQsocketPoll` (libpq 17), `PQfreemem` (bound).
- **Touches**: new `zou/notify.mojo`; `PGnotify` is the first struct zou would read directly, so add its layout to `scripts/cabi_check.py`.
- **Pitfalls**: `LISTEN` takes an identifier, so quote it with `quote_identifier`. Quoting preserves case where plain SQL doesn't. Messages only arrive between transactions. Some may already be queued before you wait, so check `PQnotifies` first.
- **Tests**: two connections, a timeout, a payload, a channel with an odd name.

## pipeline

- **Goal**: send many statements without waiting for each reply. A big gain over slow networks.
- **API**: `with db.pipeline() as p:` with `p.execute(...)` queued and results read afterwards. psycopg's `pipeline()` is a good model.
- **libpq**: `PQenterPipelineMode`, `PQexitPipelineMode`, `PQpipelineSync`, `PQsendFlushRequest`, `PQsendQueryParams`, `PQsendQueryPrepared`, `PQsendPrepare`, `PQgetResult`, `PQsetnonblocking`, `PQflush`.
- **Touches**: new `zou/pipeline.mojo`, `zou/inner_connection.mojo`, `zou/libpq/types.mojo` (`PGRES_PIPELINE_SYNC`, `PGRES_PIPELINE_ABORTED`).
- **Pitfalls**: `PQexec` and other synchronous calls fail in this mode. After an error, everything until the next sync is skipped. Sending a lot without reading can deadlock unless the connection is nonblocking. Without `BEGIN`, a segment is one implicit transaction.
- **Tests**: thousands of inserts, an error in the middle, use after leaving the mode.

## server-cursors

- **Goal**: scroll through a large result while running other statements on the connection, which `streaming` can't do.
- **API**: `tx.cursor(sql, params)` with `fetch(n)`.
- **libpq**: none: `DECLARE`, `FETCH`, `CLOSE`.
- **Touches**: new `zou/cursor.mojo`, `zou/transaction.mojo`.
- **Pitfalls**: needs a transaction unless declared `WITH HOLD`. Quote generated names. `CLOSE` fails in an aborted transaction, but the cursor is gone then anyway.
- **Tests**: fetch in batches while inserting on the same connection.

## transaction-prepare

- **Goal**: `tx.prepare(...)` instead of `tx.conn[].prepare(...)`.
- **API**: `prepare` and `prepare_cached` on `Transaction` and `Savepoint`.
- **libpq**: none.
- **Touches**: `zou/transaction.mojo`.
- **Pitfalls**: slight tried this and found no return type the compiler accepts: the origin through `self.conn[]` differs from `Self.conn_origin`. Retry with newer Mojo versions, or consider `rebind`.
- **Tests**: a prepared statement inside a transaction and a savepoint.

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
- **Depends on**: connection-health.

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
