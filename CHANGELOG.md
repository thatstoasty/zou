# Changelog

All notable changes to `zou` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the version is below 1.0.0, minor releases may contain breaking changes;
these are listed under **Breaking** in each release.

## [0.1.0] - Unreleased

Requires Mojo 1.3.0 and libpq 17.

### Added

- `Connection`, `Statement`, `Row` and the row iterators, with the same API as `slight` where Postgres allows it.
- `$1`, `?1` and `:name` placeholders, and psycopg's `%s` and `%(name)s` with `set_placeholder_style()`.
- `query[T]()`, `stream[T]()` and `as_type[T]()`, which read each row into a struct, matching columns to fields by name, or into a type such as `Int` if there is one column.
- Transactions with isolation levels, and nested savepoints. A `with` block commits when it ends and rolls back when it raises.
- A prepared statement cache.
- `stream()`, for results larger than memory.
- `copy_in()` and `copy_out()`, for bulk loading and exporting.
- `register_notice_handler()` and `silence_notices()`, for notices and warnings from the server.
- `pipeline()`, to send statements without waiting for each reply.
- `Transaction.cursor()`, for server-side cursors.
- `List`, `Array` and `Span` as array parameters, and array columns as `List`.
- `Uuid`, `Date`, `Time`, `Timestamp`, `TimestampTz` and `Interval`.
- `listen()`, `notify()` and `notifications()`.
- `cancel_handle()`, to stop a running statement.
- `is_closed()`, `is_valid()`, `reset()` and `ping()`.
- `query()` on `Connection`, `Transaction` and `Savepoint`, and `one_row()` and `maybe_one_row()` that return a `Row`.
- `Client`, a trait for functions that work with a connection, a transaction or a savepoint.
- `Config`, which quotes connection settings and hides passwords when printed.
- `prepare()` and `prepare_cached()` on `Transaction` and `Savepoint`.
- Cached statements are prepared again after a schema change.
- `ConnectionPool`, to share connections between threads.
- `start_query()`, `Connection.start_open()` and `wait_any()`, which don't block the thread.
- `LargeObject`, to read and write parts of large objects.
- `column_decltype()`, `column_source()` and `column_metadata()`.
- `set_prepared_statements_enabled()`, for connection poolers without support for prepared statements.
- Prepared statements return binary results when that gives the same values faster.
- `-D LIBPQ_STATIC`, to link libpq statically.
- Benchmarks.
- `ZouError` and `SqlState`. Printing an error gives its message; `repr()` also gives its cases.
