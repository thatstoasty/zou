# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`zou` is a Mojo wrapper around libpq, the Postgres C client library. Its public API deliberately mirrors `slight`, the author's SQLite wrapper, so users can port code. When adding something `slight` also has, match its names and signatures unless Postgres forces a difference, and record the difference in README's "Porting from slight" table.

Planned work is in [FUTURE.md](FUTURE.md), one structured entry per feature. Start there when asked to plan or build one, and delete the entry when it ships.

## Commands

```bash
pixi run tests                  # every test/test_*.mojo, in parallel, against a throwaway server
pixi run all_tests              # tests + test_package + test_readme_examples + cabi_check
pixi run test_package           # runs two test files against the precompiled package
pixi run test_readme_examples   # compiles (does not run) the Mojo code blocks in README.md
pixi run test_static            # every test with libpq linked statically; takes test files as arguments
pixi run benchmarks             # benchmarks/run.mojo against a throwaway server
pixi run cabi_check             # checks the constants in zou/libpq/types.mojo against libpq-fe.h
pixi run examples               # runs examples/*.mojo against a throwaway server
pixi run postgres_shell         # a shell with PGHOST etc. pointing at a throwaway server
pixi run format                 # mojo format zou + isort (lint env)
pixi run lint_docs              # doc-string diagnostics
pixi run -e lint check_imports  # unused imports
```

Arguments after `pixi run tests` go to the runner (`-h` lists them): files, directories or `file::test_name`, `-k TEXT`, `-x`, `-v`, `-j N`. To run one file directly, inside `postgres_shell`:

```bash
mojo -D ASSERT=all -I . -I test test/test_connection.mojo
```

`scripts/with_postgres.py` starts the throwaway server on a Unix socket in a temporary directory. `ZOU_TEST_DATABASE_URL` makes the tests use another server. Tests connect with `open_db()` from `test/db.mojo`, which puts `pg_temp` first in `search_path`: a plain `CREATE TABLE` makes a temporary table, so parallel files can't collide.

Mojo only type-checks the body of a generic function when something instantiates it. A new generic method is unchecked until a test calls it.

## Architecture

```
zou/libpq/types.mojo        opaque types and constants (checked by cabi_check)
zou/libpq/handle.mojo       `libpq_handle`: dlopens libpq, holds every function pointer
zou/libpq/api.mojo          `libpq()`: lazily-initialized process-global handle
zou/libpq/{cancel,connection,exec,result}.mojo   one free function per C API; the only code that calls C
        ↓
zou/placeholder.mojo        `ParsedSql`: rewrites placeholders to $N, maps error offsets back
zou/notice.mojo             `NoticeHandler`: owns the user's notice handler and its C callback
zou/result.mojo             `RawResult`: owns a PGresult; decodes values by column OID
zou/inner_connection.mojo   `InnerConnection`: owns the PGconn
zou/raw_statement.mojo      `RawStatement`: SQL, parameters, and the server-side statement's name
        ↓
zou/{cancel,client,config,connection,copy,cursor,large_object,pending,pipeline,pool,statement,row,stream,transaction}.mojo   public API
```

To add a libpq function: its field and loading in `handle.mojo`, a wrapper in the matching `zou/libpq/*.mojo` with both branches (`external_call` if `LIBPQ_LINK_STATIC`, otherwise `libpq()`), then a safe method on `InnerConnection`, then the public method.

### Design decisions

- **`query()` buffers its result; `stream()` holds one chunk.** `Row` shares ownership of the `RawResult`, a whole result or a chunk, so rows outlive the statement and connection and need no origin parameters.
- **A busy connection refuses everything else.** While a stream, COPY, pipeline or `PendingQuery` is open, another command would make libpq silently throw away the unread rows or abort the COPY, and the borrow checker doesn't prevent that. Every method of `InnerConnection` that sends something calls `check_idle()` first. Statements dropped meanwhile are closed afterwards (`_pending_close`). A transaction dropped meanwhile calls `interrupt()`, which makes the stream, COPY or pipeline raise.
- **Values travel as text**, except `bytea` parameters and some results, which are binary. A prepared statement asks for binary results if `_prefers_binary()` (`zou/result.mojo`) allows it: one format applies to all columns, and only types that read as exactly the same value qualify. `real` doesn't: 0.1 would become 0.10000000149. Parameters are sent without a type, so the server infers it. Results are decoded by column OID (`DataType.from_oid`); a type without a case is text.
- **One round trip for one-shot SQL.** `Connection.execute`, `one_row`, `maybe_one_row` and `one_column` use an unprepared statement (`PQexecParams`). `prepare` is `PQprepare` + `PQdescribePrepared`. This is why `execute` can refuse a row-returning prepared statement before running it, but a one-shot one only afterwards.
- **Statements are closed with `PQclosePrepared`** (libpq 17), because `DEALLOCATE` fails inside an aborted transaction.
- **Never let a commit fail silently.** `COMMIT` of an aborted transaction succeeds with the command tag `ROLLBACK`; zou turns that into `TransactionRolledBackError`. A pipeline's segment can fail to commit after every statement has succeeded; `end_segment()` returns that error. `BEGIN` inside a transaction is only a warning in Postgres; zou raises.
- **A `with` block on a transaction or savepoint commits in `__exit__`**, and rolls back if the block raised or the commit fails. The destructor only ever rolls back: it can't tell why it runs, and can't raise. `__enter__` returns a handle (`OpenTransaction`, `OpenSavepoint`), because the `with` statement must keep the transaction itself for `__exit__` to be called. The methods these four structs share are in `ConnectionMethods`, except those whose result borrows the connection: a trait can't declare the origin their return type needs, so they are repeated in each struct.
- **A top-level savepoint owns a transaction**, as in SQLite. Postgres would reject it.
- **SQL and text with NUL bytes are refused**: C would silently cut them short.
- **COPY only runs through `copy_in()` and `copy_out()`.** Everything else refuses it and brings the connection back to idle. The server's COPY state must be ended before `PQgetResult` makes progress: until then it returns the same status forever. `discard_results()` takes care of that.
- **Pipelines keep the connection in blocking mode**, against libpq's advice: when sending blocks, libpq reads what has arrived, so there is no deadlock (`test_large_in_both_directions`). Ending a pipeline's segment commits it, so an abandoned one gets a statement that fails first.
- **A stale cached statement is prepared again**, only outside a transaction and only once. `PostgresError.routine` identifies the error: others share its code, and running those statements again could repeat their effects.
- **Cursors are closed with `PQclosePortal`** (libpq 17), because `CLOSE` of a cursor that is gone would abort the transaction.
- **A pooled connection is a plain `Connection`** whose destructor gives it back (`_pool`), because a `with` block can't hand out a reference. The pool's functions take the `ArcPointer`, not `mut self`: that would promise the compiler that no other thread changes the fields, and it then reads them outside the lock.
- **A `PendingQuery` puts the connection into nonblocking mode** until it is idle again (`_close_pending`). It is only ready after the NULL that follows the result, because the commit can still fail.
- **Large objects use the server's SQL functions**, not libpq's `lo_*`, which lose the SQLSTATE. A `LargeObject` has no destructor that closes it: closing one that a savepoint's rollback has closed would abort the transaction.
- **Arrays are a case of their own** in `ValueRef` and `DataType`, so that nested arrays differ from text that looks like one. Only built-in array types are recognized: other OIDs depend on the database.
- **Dates, times, intervals and uuids are read from `ValueRef.text`**, without `DataType` cases, so that reading them as `String` keeps working. Their structs hold what Postgres stores. `timestamp` and `timestamptz` are told apart by the offset. Text in another `DateStyle` or `IntervalStyle` raises: zou doesn't set them, which would cost a round trip and which users could undo. `Interval` is sent with a sign on every part, because `sql_standard` applies a leading minus to all parts without one.
- **Parameters and COPY share `_append_value`** (`zou/types/encode.mojo`), so that a value is written the same way in both.

- **`Client` only has methods whose result doesn't borrow the connection.** The others return a different type in each struct, because of their origins. A method added to all of them belongs in it too, and in `ConnectionMethods`.
- **`is_valid()` shuts the socket down after a timeout**, because a late answer would be taken for the next statement's. `PQfinish` can't be used: the connection must stay usable for `reset()`.
- **Error unions print only their inner message**, and `repr()` the nesting, which is the derived one. A new case needs a branch in `write_to`.
- **psycopg placeholders are opt-in per connection**, because `%` is also the modulo operator. The style is part of the statement cache's key. `ParsedSql.error` holds mistakes in them; `Connection` raises it before sending anything.

### Resource ownership

`InnerConnection` and `RawStatement` opt out of implicit destruction (`not Deinitable else "..."`), so the compiler forces an explicit `close()`/`finalize()`. Don't turn these into regular destructors.

A type holding a raw C pointer derived from another Mojo value must carry that value's origin or shared ownership. Mojo destroys a value after its last visible use, not at the end of the scope. This is not transitive: `RowStream[origin_of(tx)]` keeps `tx` alive but not the connection `tx` points to, so name both, as in `origin_of(self, self.conn[])`. Assigning to a variable or field frees its old value right after that value's last visible use, even if an untracked pointer into it is used in between.

libpq holds a raw pointer to the notice handler, which is on the heap so that moving the connection doesn't invalidate it. It is destroyed only after `PQfinish`, or after another one is set. Origins can't express that, so `NoticeHandler` refuses closures that capture references, by reflection on their fields.

A context manager's `__exit__` for errors must be `__exit__[E: AnyType](mut self, error: E) -> Bool`. With another bound on `E`, the compiler silently calls the `__exit__` without an argument instead.

## Known, accepted limitations

`Params`, `ToSQL`, `FromSQL` and `RowIndex` conformance is checked with comptime asserts in functions that take `AnyType`, not in their signatures. This matches `slight`, and waits on Mojo's extension system.
