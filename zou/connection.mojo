"""Connection to a Postgres server."""
from std.memory import ArcPointer
from zou.cache import StatementCache
from zou.cancel import CancelHandle
from zou.client import Client
from zou.column import ColumnMetadata
from zou.config import Config
from zou.copy import CopyIn, CopyOut
from zou.error import NoStatementError, PostgresError, PrepareError, SQLInputError, ZouError, _statement_error
from zou.inner_connection import CopyFormat, InnerConnection, Parameter
from zou.libpq.types import PQTRANS_ACTIVE, PQTRANS_IDLE, PQTRANS_INERROR, PQTRANS_INTRANS, PGconn
from zou.notice import Notice, NoticeHandler, NoticeHandlerFn
from zou.notification import Notification
from zou.params import Params
from zou.pending import PendingConnection, PendingQuery
from zou.pipeline import Pipeline
from zou.placeholder import ParsedSql, PlaceholderStyle
from zou.pool import _forget_one, _give_back, _PoolState
from zou.raw_statement import RawStatement
from zou.row import MappedRows, Row, Rows, RowTransformFn, TypedRows
from zou.sqlstate import SqlState
from zou.statement import Statement
from zou.stream import DEFAULT_CHUNK_SIZE, RowStream
from zou.transaction import IsolationLevel, Savepoint, Transaction, TransactionOptions, TransactionState
from zou.types.from_sql import FromSQL
from zou.types.value_ref import ValueRef
from zou.util import MoveDestructible, quote_identifier


def _to_column_metadata(row: Row) raises -> ColumnMetadata:
    return ColumnMetadata(
        row.get[String](0), row.get[Optional[String]](1), row.get[Bool](2), row.get[Bool](3), row.get[Bool](4)
    )


def _ignore_notice(notice: Notice):
    pass


struct Connection(Client):
    """A connection to a Postgres server."""

    var db: InnerConnection
    """The inner connection."""
    var cache: StatementCache
    """Idle statements kept for reuse by `prepare_cached()`."""
    var _placeholder_style: PlaceholderStyle
    """How placeholders are written."""
    var _changes: Int64
    """What `changes()` returns."""
    var _transaction_options: TransactionOptions
    """What `transaction()` uses for options it isn't given."""
    var _prepares: Bool
    """Whether `prepare()` prepares statements on the server."""
    var transactions: Int
    """How many transactions have been started. A `LargeObject` compares it to notice that its transaction is over."""
    var _pool: Optional[ArcPointer[_PoolState]]
    """The pool to go back to, if this came from one."""

    @staticmethod
    def open(out connection: Self, var conninfo: String = "") raises ZouError:
        """Opens a new connection to a Postgres server.

        ```mojo
        from zou import Connection

        def main() raises:
            var conn = Connection.open("postgresql://user@localhost:5432/mydb")
            # Or as keywords and values, which can also set other libpq options:
            var other = Connection.open("host=localhost dbname=mydb connect_timeout=5 sslmode=verify-full")
        ```

        What the connection string leaves out comes from the `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`,
        `PGDATABASE`, ... environment variables, a `.pgpass` file, or libpq's defaults. See
        [Connection Strings](https://www.postgresql.org/docs/current/libpq-connect.html#LIBPQ-CONNSTRING).
        `client_encoding` is always UTF8.

        Args:
            conninfo: The connection string or URI.

        Returns:
            The newly created connection.

        Raises:
            PostgresError: If connecting fails.
        """
        connection = Self(InnerConnection(conninfo^))

    @staticmethod
    def open(config: Config) raises ZouError -> Self:
        """Opens a new connection to a Postgres server.

        Args:
            config: The settings.

        Returns:
            The newly created connection.

        Raises:
            PostgresError: If connecting fails.
        """
        return Self.open(config.conninfo())

    @staticmethod
    def start_open(var conninfo: String = "") raises PostgresError -> PendingConnection:
        """Starts to open a connection without waiting for the server. See `PendingConnection`.

        Looking up a host name still blocks, unless the connection string gives its address as `hostaddr`.

        Args:
            conninfo: The connection string or URI.

        Returns:
            The connection in the making.

        Raises:
            PostgresError: If the connection string is invalid. Other errors are raised by the pending connection.
        """
        return PendingConnection(conninfo^)

    @staticmethod
    def start_open(config: Config) raises PostgresError -> PendingConnection:
        """Starts to open a connection without waiting for the server. See `PendingConnection`.

        Args:
            config: The settings.

        Returns:
            The connection in the making.

        Raises:
            PostgresError: If the settings are invalid. Other errors are raised by the pending connection.
        """
        return PendingConnection(config.conninfo())

    def __init__(out self, var conn: InnerConnection):
        """Initialize a new connection with the given inner connection.

        Args:
            conn: The inner connection to wrap.
        """
        self.db = conn^
        self.cache = StatementCache()
        self._placeholder_style = PlaceholderStyle.native
        self._changes = 0
        self._transaction_options = TransactionOptions()
        self._prepares = True
        self.transactions = 0
        self._pool = None

    def __init__(out self, var conninfo: String) raises ZouError:
        """Opens a new connection. See `open()`.

        Args:
            conninfo: The connection string or URI.

        Raises:
            PostgresError: If connecting fails.
        """
        self = Connection.open(conninfo^)

    def __deinit__(deinit self):
        """Closes the connection when it is deleted, or returns it to the pool it came from."""
        if self._pool:
            var pool = self._pool.take()
            _give_back(pool, self^)
        else:
            self^.close()

    def __enter__(var self) -> Self:
        """Enter the context manager.

        Returns:
            The connection itself.
        """
        return self^

    def close(deinit self):
        """Closes the connection. The server rolls back a transaction that is still open.

        One from a `ConnectionPool` is not returned to it; the pool opens a new one when needed.
        """
        if self._pool:
            _forget_one(self._pool.value())
        self.cache^.forget()
        self.db^.close()

    def unsafe_ptr(mut self) -> MutPointer[PGconn, origin_of(self)]:
        """Returns the underlying `PGconn*`, to call libpq functions zou does not wrap.

        Returns:
            The pointer. It must not be passed to `PQfinish` or `PQreset`.
        """
        return self.db._ptr.unsafe_origin_cast[origin_of(self)]()

    def is_closed(self) -> Bool:
        """Returns whether the connection to the server is known to be lost. `reset()` opens it again.

        This doesn't ask the server: a lost connection is only noticed when something on it fails. Use
        `is_valid()` to find out for certain.

        Returns:
            True if the connection can't be used.
        """
        return self.db.is_closed()

    def is_valid(mut self, timeout: Optional[Float64] = 5.0) raises PostgresError -> Bool:
        """Asks the server whether the connection still works, which takes a round trip.

        `is_closed()` doesn't ask, so it only knows about a lost connection once something has failed. If the server
        doesn't answer in time, the connection is given up: from then on it is closed, and `reset()` connects again.

        Args:
            timeout: How many seconds to wait, or None for as long as it takes.

        Returns:
            True if the server answered. Being in a transaction, even a failed one, makes no difference.

        Raises:
            PostgresError: If the connection is busy with a stream, COPY, pipeline or `PendingQuery`.
        """
        return self.db.is_valid(timeout)

    def reset(mut self) raises PostgresError:
        """Closes the connection to the server and opens a new one with the same options.

        The new session starts afresh. An open transaction is rolled back, and temporary tables, settings made
        with `SET` and `LISTEN` are gone. A stream or COPY that is still open raises an error when it is used
        further. Statements from `prepare_cached()` are prepared again when needed; others can't be used any more.
        What was set on this object, such as the notice handler, stays.

        Raises:
            PostgresError: If connecting fails. Calling `reset()` again tries again.
        """
        self.cache.clear()
        self._changes = 0
        self.db.reset()

    def cancel_handle(self) raises PostgresError -> CancelHandle:
        """Returns a handle that can stop what this connection is running, from another thread or a notice handler.

        For a simple time limit, `SET statement_timeout = '5s'` does the same without a thread.

        Returns:
            The handle. It doesn't borrow the connection. After `reset()`, a new one is needed.

        Raises:
            PostgresError: If the connection is closed.
        """
        return CancelHandle(self.db._ptr)

    def listen(mut self, channel: String) raises PostgresError:
        """Starts receiving the notifications sent to a channel. Read them with `notifications()`.

        Inside a transaction, this takes effect when it commits.

        Args:
            channel: The channel's name, at most 63 bytes. Upper and lower case differ, but not in SQL without
                quotes: `NOTIFY Jobs` sends to `jobs`.

        Raises:
            PostgresError: If the statement fails.
        """
        # The server would cut the name short, and nothing could ever be sent to the full one.
        if channel.byte_length() > 63:
            raise PostgresError("the channel name is longer than 63 bytes", SqlState.INVALID_PARAMETER_VALUE)
        _ = self.db.exec(String("LISTEN ", quote_identifier(channel)))

    def unlisten(mut self, channel: Optional[String] = None) raises PostgresError:
        """Stops receiving the notifications sent to a channel.

        Args:
            channel: The channel's name, or None for all channels.

        Raises:
            PostgresError: If the statement fails.
        """
        _ = self.db.exec(String("UNLISTEN ", quote_identifier(channel.value()) if channel else "*"))

    def notify(mut self, var channel: String, var payload: String = "") raises ZouError:
        """Sends a notification to every connection that listens to a channel, this one included.

        Inside a transaction, it is sent when that commits, and the server drops duplicates.

        Args:
            channel: The channel's name. Upper and lower case differ.
            payload: The message, less than 8000 bytes.

        Raises:
            PostgresError: If the server rejects the name or the message.
        """
        var parameters = List[Parameter]()
        parameters.append(Parameter(ValueRef.text(StringSpan(channel))))
        parameters.append(Parameter(ValueRef.text(StringSpan(payload))))
        _ = self.db.exec_params("SELECT pg_catalog.pg_notify($1::text, $2::text)", parameters)

    def notifications(mut self, timeout: Optional[Float64] = 0.0) raises PostgresError -> List[Notification]:
        """Returns the notifications that have arrived, waiting for one if there are none.

        ```mojo
        from zou import Connection

        def main() raises:
            var db = Connection.open()
            db.listen("jobs")
            db.notify("jobs", "42")
            for message in db.notifications(timeout=5.0):
                print(message.channel, message.payload)
        ```

        The server holds notifications back while a transaction is open on this connection.

        Args:
            timeout: How many seconds to wait for the first one, or None for as long as it takes. By default,
                this doesn't wait.

        Returns:
            The notifications, oldest first; none if the time ran out.

        Raises:
            PostgresError: If the connection is lost, or busy with a stream or COPY.
        """
        return self.db.notifications(timeout)

    def is_autocommit(self) -> Bool:
        """Returns whether the connection is outside of a transaction, so that each statement commits by itself.

        Returns:
            True if no transaction is open.
        """
        return self.db.transaction_status() == PQTRANS_IDLE

    def transaction_state(self) -> TransactionState:
        """Returns whether a transaction is open, and whether a statement in it has failed.

        Returns:
            The state.
        """
        var status = self.db.transaction_status()
        if status == PQTRANS_IDLE:
            return TransactionState.none
        if status == PQTRANS_ACTIVE:
            return TransactionState.active
        if status == PQTRANS_INTRANS:
            return TransactionState.open
        if status == PQTRANS_INERROR:
            return TransactionState.failed
        return TransactionState.unknown

    def changes(self) -> Int64:
        """Returns the number of rows changed, inserted, or deleted by the most recent `execute()` or `execute_batch()`,
        by `stream()` with a statement that returns no rows, or copied by `copy_in()` or `copy_out()`.

        Returns:
            The number of rows changed. For a batch, that of its last statement.
        """
        return self._changes

    def db_name(self) -> String:
        """Returns the name of the connected database.

        Returns:
            The name.
        """
        return self.db.db_name()

    def server_version(self) -> Int:
        """Returns the server's version as a number.

        Returns:
            The version, e.g. `180004` for 18.4.
        """
        return self.db.server_version()

    def _parse(self, var sql: String) raises ZouError -> ParsedSql:
        var parsed = ParsedSql(sql^, self._placeholder_style)
        if case .some(error) = parsed.error:
            raise PrepareError(
                SQLInputError(
                    PostgresError(error.message.copy(), SqlState.SYNTAX_ERROR),
                    error.message.copy(),
                    parsed.original.copy(),
                    error.offset,
                )
            )
        if not parsed.has_statement:
            raise NoStatementError()
        return parsed^

    def _prepare_raw(mut self, var sql: String) raises ZouError -> RawStatement:
        """Prepares exactly one SQL statement on the server.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            ZouError: See `prepare()`.
        """
        var parsed = self._parse(sql^)
        if not self._prepares:
            return RawStatement(parsed^)
        var name = self.db.next_statement_name()
        try:
            var description = self.db.prepare(name.copy(), parsed.sql.copy())
            return RawStatement(parsed^, name^, description.columns.copy())
        except e:
            raise _statement_error(e^, parsed)

    def prepare(mut self, sql: String) raises ZouError -> Statement[origin_of(self)]:
        """Prepares a SQL statement for execution.

        Parameters are written `$1`, `?1` or `:name`; see `zou.placeholder`. The server infers their types
        from how they are used, and rejects the statement if it can't. Add a cast in that case: `$1::int`.

        This takes two round trips to the server, so for a statement that runs only once use `execute()`
        or `one_row()` on the connection, which take one in all.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
            PostgresError: If the server rejects it otherwise.
            NoStatementError: If the SQL string contains no statement.
            MultipleStatementError: If multiple statements are found in the SQL string.
        """
        var stmt = self._prepare_raw(sql.copy())
        return Statement[origin_of(self)](Pointer(to=self), stmt^)

    def _unprepared(mut self, var sql: String) raises ZouError -> Statement[origin_of(self)]:
        """Returns a statement that is sent to the server when it is run, saving the round trips to prepare it.

        Args:
            sql: The SQL statement.

        Returns:
            The statement. Its columns are not known.

        Raises:
            NoStatementError: If the SQL string contains no statement.
        """
        var stmt = RawStatement(self._parse(sql^))
        return Statement[origin_of(self)](Pointer(to=self), stmt^)

    def prepare_cached(mut self, sql: String) raises ZouError -> Statement[origin_of(self)]:
        """Prepares a SQL statement, reusing a previously prepared one for the same SQL if available.

        The connection keeps a small least-recently-used cache of prepared statements, keyed
        by the SQL text with surrounding whitespace removed. When the returned `Statement` is
        dropped, its bindings are cleared, and it goes back into the cache instead
        of being closed. Use this for SQL that runs repeatedly to skip preparing it again.

        ```mojo
        from zou import Connection

        def main() raises:
            var db = Connection.open()
            db.execute_batch("CREATE TEMP TABLE t(x INTEGER)")
            for i in range(3):
                var stmt = db.prepare_cached("INSERT INTO t(x) VALUES ($1)")
                _ = stmt.execute((i,))
        ```

        If the type or number of columns a cached statement returns has changed, e.g. because of `ALTER TABLE`, it
        is prepared again when it is run. That is impossible inside a transaction, where it fails with "cached plan
        must not change result type" instead. The statement is then dropped from the cache, so trying again after
        rolling back works.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            PostgresError: If the server rejects the SQL.
            NoStatementError: If the SQL string contains no statement.
            MultipleStatementError: If multiple statements are found in the SQL string.
        """
        if not self._prepares:
            return self._unprepared(sql.copy())
        var key = String(sql.strip())
        var stmt = self._prepare_cached_raw(key)
        return Statement[origin_of(self)](Pointer(to=self), stmt^, key^)

    def _prepare_cached_raw(mut self, key: String) raises ZouError -> RawStatement:
        """Takes a statement from the cache, or prepares it.

        Args:
            key: The trimmed SQL.

        Returns:
            The prepared statement.

        Raises:
            ZouError: See `prepare_cached()`.
        """
        if case .some(index) = self.cache.find(key, self._placeholder_style):
            return self.cache.take(index)
        return self._prepare_raw(key.copy())

    def register_notice_handler[F: NoticeHandlerFn, //](mut self, var handler: F):
        """Registers a function to call with the notices and warnings the server sends.

        Without one, libpq prints them to stderr. There can only be one handler per connection: registering a new
        one replaces the previous one. Notices sent while connecting come too early for it.

        ```mojo
        from std.memory import ArcPointer
        from zou import Connection, Notice

        def main() raises:
            var db = Connection.open()
            var messages = ArcPointer(List[String]())

            def keep(notice: Notice) {var messages}:
                messages[].append(String(notice))

            db.register_notice_handler(keep)
            db.execute_batch("DROP TABLE IF EXISTS nothing_here")
            print(messages[])
        ```

        A closure must own what it captures, with `{var x}`; one that captures a reference is refused at compile
        time. The handler is called while a method of the connection is running, so it must not use the
        connection. The server only sends messages that `client_min_messages` lets through.

        Parameters:
            F: The type of the handler.

        Args:
            handler: The function or closure to call. It can't raise.
        """
        self.db.set_notice_handler(NoticeHandler(handler^))

    def silence_notices(mut self):
        """Ignores notices and warnings from now on, instead of printing them to stderr or calling a handler."""
        self.db.set_notice_handler(NoticeHandler(_ignore_notice))

    def clear_notice_handler(mut self):
        """Unregisters the notice handler, so that notices are printed to stderr again."""
        self.db.set_notice_handler(None)

    def set_placeholder_style(mut self, style: PlaceholderStyle):
        """Sets how placeholders are written in SQL given to this connection from now on.

        `PlaceholderStyle.pyformat` is for SQL written for psycopg:

        ```mojo
        from zou import Connection, PlaceholderStyle

        def main() raises:
            var db = Connection.open()
            db.set_placeholder_style(PlaceholderStyle.pyformat)
            print(db.one_column[Int]("SELECT %s::int + %s::int", (1, 2)))
            print(db.one_column[Int]("SELECT %(a)s::int %% 3", {"a": 5}))
        ```

        The key of a named parameter has no `%` or parentheses: `{"a": ...}`. In a statement with placeholders,
        any other `%` must be doubled.

        Args:
            style: The style. A new connection uses `PlaceholderStyle.native`.
        """
        self._placeholder_style = style

    def set_prepared_statements_enabled(mut self, enabled: Bool):
        """Sets whether `prepare()` and `prepare_cached()` create prepared statements on the server.

        Turn them off behind a connection pooler that runs each transaction on any of its server connections, without
        support for prepared statements. PgBouncer has that support from version 1.21 on, if its
        `max_prepared_statements` is not 0, and then this isn't needed.

        Statements are then sent along with each execution. `prepare()` doesn't contact the server, so mistakes in
        the SQL are only reported when it is run, the columns aren't known before that (`column_count()` is 0), and
        `execute()` only finds out that a statement returns rows after it has run. Existing statements stay as
        they are.

        Args:
            enabled: Whether to prepare statements. They are by default.
        """
        self._prepares = enabled
        if not enabled:
            self.flush_prepared_statement_cache()

    def set_prepared_statement_cache_capacity(mut self, capacity: Int):
        """Sets how many idle statements `prepare_cached()` keeps.

        The default is 16. Lowering the capacity closes the least recently used statements
        over the new limit. A capacity of zero disables caching: statements from `prepare_cached()`
        are then closed when dropped.

        Args:
            capacity: The maximum number of cached statements.
        """
        self.cache.set_capacity(capacity, self.db)

    def flush_prepared_statement_cache(mut self):
        """Closes every idle statement in the `prepare_cached()` cache.

        Statements currently in use are not affected; they return to the cache when dropped.
        """
        self.cache.flush(self.db)

    def prepared_statement_cache_len(self) -> Int:
        """Returns the number of idle statements in the `prepare_cached()` cache.

        Returns:
            The number of cached statements.
        """
        return len(self.cache)

    def execute[P: AnyType](mut self, var sql: String, params: P = ()) raises ZouError -> Int64:
        """Executes a SQL statement with the given parameters.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL statement to execute.
            params: The parameters to bind to the SQL statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The number of rows affected by the statement.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
            NoStatementError: If the SQL string contains no statement.
            MultipleStatementError: If multiple statements are found in the SQL string.
            ExecuteReturnedResultsError: If the statement returns rows. It has already run by then: an
                `INSERT ... RETURNING` has inserted its rows. Use `one_row()` or `one_column()` for those.
        """
        var stmt = self._unprepared(sql^)
        return stmt.execute(params)

    def execute_batch[*Ts: Writable](mut self, *sql: *Ts) raises PostgresError:
        """Executes a batch of SQL statements, ignoring any rows they return.

        The SQL is sent as it is, so it can't have parameters. Unless it contains `BEGIN` and `COMMIT`
        itself, the whole batch is one transaction: if a statement fails, those before it are undone.
        SQLite, in contrast, commits them one by one.

        Parameters:
            Ts: The types of the SQL pieces, which are written together into one string.

        Args:
            sql: The batch of SQL statements to execute.

        Raises:
            PostgresError: If a statement fails.
        """
        var result = self.db.exec(String(*sql))
        self._changes = 0 if len(result.columns) > 0 else result.affected_rows()

    def query[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Rows:
        """Runs a query and returns its rows. They are read in full before this returns.

        This takes a single round trip. For a result that doesn't fit in memory, use `stream()`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The rows. They stay valid whatever happens to the connection. For other types, call `map()` or `as_type()`.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
        """
        var stmt = self._unprepared(sql^)
        return stmt.query(params)

    def one_row[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Row:
        """Runs a query that returns exactly one row.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The row. It stays valid whatever happens to the connection.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
            QueryReturnedNoRowsError: If the query returned no rows.
            QueryReturnedMoreThanOneRowError: If the query returned more than one row.
        """
        var stmt = self._unprepared(sql^)
        return stmt.one_row(params)

    def maybe_one_row[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Optional[Row]:
        """Runs a query and returns its first row, if there is one.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The row, or None if the query returned no rows.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
        """
        var stmt = self._unprepared(sql^)
        return stmt.maybe_one_row(params)

    def one_column[T: Movable, P: AnyType](mut self, var sql: String, params: P = ()) raises ZouError -> T:
        """Fetches a single column from the first row of the result set.

        This is a convenience method for queries that return a single scalar
        value (e.g., `SELECT count(*) FROM users`), avoiding the need to
        define a transform function.

        Parameters:
            T: The type to retrieve the value as. Must conform to `FromSQL`.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The value of the first column in the first row of the result set.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
            QueryReturnedNoRowsError: If the query returned no rows.
        """
        comptime assert conforms_to(
            T, FromSQL
        ), t"`T` must conform to the `FromSQL` trait. {reflect[T].name()} does not implement `FromSQL`."
        var stmt = self._unprepared(sql^)
        return stmt.one_column[T](params)

    def one_row[
        T: Movable & Deinitable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](mut self, var sql: String, var transform: F, params: P = ()) raises ZouError -> T:
        """Executes a SQL query and returns a single row.

        Parameters:
            T: The type to transform the row into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            transform: A function (or capturing closure) that takes a `Row` and returns the desired type.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The single row returned by the query.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
            QueryReturnedNoRowsError: If the query returned no rows.
            QueryReturnedMoreThanOneRowError: If the query returned more than one row.
        """
        var stmt = self._unprepared(sql^)
        return stmt.one_row(transform^, params)

    def maybe_one_row[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](mut self, var sql: String, var transform: F, params: P = ()) raises ZouError -> Optional[T]:
        """Executes a SQL query and returns a single row, or None if no rows are returned.

        Parameters:
            T: The type to transform the row into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            transform: A function (or capturing closure) that takes a `Row` and returns the desired type.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The single row returned by the query, or None if the query returned no rows.

        Raises:
            PostgresError: If the server reports an error.
            SQLInputError: If the server rejects the SQL and says where (e.g. a syntax error).
        """
        var stmt = self._unprepared(sql^)
        return stmt.maybe_one_row(transform^, params)

    def _stream[
        P: AnyType
    ](mut self, var sql: String, params: P, chunk_size: Int) raises ZouError -> RowStream[origin_of(self)]:
        """Starts a stream. See `stream()`.

        Parameters:
            P: The type of the parameters to bind.

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind.
            chunk_size: How many rows to hold in memory at a time.

        Returns:
            The rows.

        Raises:
            ZouError: See `stream()`.
        """
        var stmt = self._unprepared(sql^)
        stmt._bind(params)
        var stream = stmt._stream(chunk_size)
        # The stream needs the connection, but not the unprepared statement, of which it has copied the SQL.
        return stream^._rebind_origin[origin_of(self)]()

    def stream[
        P: AnyType, //
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> RowStream[
        origin_of(self)
    ]:
        """Runs a query and returns its rows while the server is still sending them.

        This takes one round trip to start, like `one_row()`. The connection is busy until the last row has been
        read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            chunk_size: How many rows to hold in memory at a time. At least 1.

        Returns:
            The rows.

        Raises:
            PostgresError: If the server reports an error before the first rows, or the connection is busy with
                another stream. Later errors are raised while reading.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        return self._stream(sql^, params, chunk_size)

    def stream[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](
        mut self, var sql: String, var transform: F, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE
    ) raises ZouError -> MappedRows[T, F, RowStream[origin_of(self)]]:
        """Runs a query and transforms its rows while the server is still sending them.

        This takes one round trip to start, like `one_row()`. The connection is busy until the last row has been
        read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            T: The type that each row will be transformed into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            transform: A function that takes a `Row` and returns a `T`. Pass a closure with captures by name,
                as `transform=f`: otherwise the compiler takes it for `params`.
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            chunk_size: How many rows to hold in memory at a time. At least 1.

        Returns:
            An iterator that yields transformed rows.

        Raises:
            PostgresError: If the server reports an error before the first rows, or the connection is busy with
                another stream. Later errors are raised while reading.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        return self._stream(sql^, params, chunk_size).map(transform^)

    def stream[
        P: AnyType,
        //,
        T: MoveDestructible,
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> TypedRows[
        T, RowStream[origin_of(self)]
    ]:
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

        This takes one round trip to start, like `one_row()`. The connection is busy until the last row has been
        read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            T: The type that each row will be transformed into.

        Args:
            sql: The SQL query to execute.
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            chunk_size: How many rows to hold in memory at a time. At least 1.

        Returns:
            An iterator that yields converted rows.

        Raises:
            PostgresError: If the server reports an error before the first rows, or the connection is busy with
                another stream. Later errors are raised while reading.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        return self._stream(sql^, params, chunk_size).as_type[T]()

    def _start_copy(mut self, var sql: String, *, to_server: Bool) raises ZouError -> Tuple[ParsedSql, CopyFormat]:
        """Starts a COPY. See `copy_in()` and `copy_out()`.

        Args:
            sql: The statement.
            to_server: Whether it must be `FROM STDIN` rather than `TO STDOUT`.

        Returns:
            The statement and the format of the data.

        Raises:
            ZouError: If the server rejects the statement, or it is not such a COPY.
        """
        var parsed = self._parse(sql^)
        # Find out before running something else, such as a DELETE.
        if not parsed.starts_with("copy"):
            raise PostgresError("copy_in() and copy_out() only run COPY", SqlState.INVALID_PARAMETER_VALUE)
        try:
            var format = self.db.start_copy(parsed.sql.copy(), to_server=to_server)
            return (parsed^, format)
        except e:
            raise _statement_error(e^, parsed)

    def copy_in(mut self, var sql: String) raises ZouError -> CopyIn[origin_of(self)]:
        """Starts loading rows with `COPY ... FROM STDIN`, the fastest way to insert many.

        Use it in a `with` block. The connection is busy until the copy has ended. See `CopyIn`.

        Args:
            sql: The `COPY ... FROM STDIN` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self._start_copy(sql^, to_server=True)
        return CopyIn(Pointer(to=self), started[0].copy(), started[1])

    def copy_out(mut self, var sql: String) raises ZouError -> CopyOut[origin_of(self)]:
        """Starts exporting data with `COPY ... TO STDOUT`.

        Use it in a `with` block. The connection is busy until the copy has ended. See `CopyOut`.

        Args:
            sql: The `COPY ... TO STDOUT` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self._start_copy(sql^, to_server=False)
        return CopyOut(Pointer(to=self), started[0].copy(), started[1])

    def _declare_cursor[P: AnyType](mut self, var sql: String, params: P, scroll: Bool) raises ZouError -> String:
        """Declares a cursor. See `Transaction.cursor()`.

        Parameters:
            P: The type of the parameters to bind.

        Args:
            sql: The query.
            params: The parameters to bind.
            scroll: Whether it can move backwards.

        Returns:
            The cursor's name.

        Raises:
            ZouError: If the server rejects the query.
        """
        var stmt = self._unprepared(sql^)
        stmt._bind(params)
        # The counter that names statements makes this unique too.
        var name = self.db.next_statement_name()
        var prefix = String("DECLARE ", quote_identifier(name), " SCROLL" if scroll else " NO SCROLL", " CURSOR FOR ")
        try:
            _ = self.db.exec_params(prefix + stmt.stmt.parsed.sql, stmt.stmt.parameters)
        except e:
            if e.position:
                e.position = max(e.position.value() - prefix.byte_length(), 1)
            raise _statement_error(e^, stmt.stmt.parsed)
        return name^

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self)]:
        """Starts sending statements without waiting for the result of each. This saves a lot of time when the
        server is far away.

        Use it in a `with` block. The connection is busy until the block ends. See `Pipeline`.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(Pointer(to=self))

    def start_query[
        P: AnyType, //
    ](mut self, var sql: String, params: P = ()) raises ZouError -> PendingQuery[origin_of(self)]:
        """Sends a statement without waiting for its result, so that one thread can wait for several connections.

        The connection is busy until the result has been taken. See `PendingQuery`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL statement. It can return rows, but not be a `COPY`.
            params: The parameters to bind to the SQL statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The query in progress.

        Raises:
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
            PostgresError: If the connection is busy or lost. Errors in the statement are raised by the query.
        """
        return PendingQuery(Pointer(to=self), sql^, params)

    def column_metadata(
        mut self, table: String, column: String, schema: Optional[String] = None
    ) raises ZouError -> ColumnMetadata:
        """Returns how a column of a table or view was declared.

        Args:
            table: The name of the table, exactly as stored: unquoted names in SQL are stored in lower case.
            column: The name of the column, exactly as stored.
            schema: The schema to look in, or None for those on the search path.

        Returns:
            The column's type, collation and constraints.

        Raises:
            PostgresError: With the code `SqlState.UNDEFINED_COLUMN` if there is no such column.
        """
        comptime sql = """
            SELECT
                pg_catalog.format_type(a.atttypid, a.atttypmod),
                l.collname,
                a.attnotnull,
                EXISTS (
                    SELECT 1 FROM pg_catalog.pg_index i
                    WHERE i.indrelid = c.oid AND i.indisprimary AND a.attnum = ANY (i.indkey)
                ),
                -- A sequence that belongs to the column.
                EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_depend d
                    JOIN pg_catalog.pg_class s ON s.oid = d.objid AND s.relkind = 'S'
                    WHERE d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass
                        AND d.refclassid = 'pg_catalog.pg_class'::pg_catalog.regclass
                        AND d.refobjid = c.oid
                        AND d.refobjsubid = a.attnum
                        AND d.deptype IN ('a', 'i')
                )
            FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
            LEFT JOIN pg_catalog.pg_collation l ON l.oid = a.attcollation
            WHERE c.relname = $1::text
                AND a.attname = $2::text
                AND c.relkind IN ('r', 'p', 'f', 'v', 'm')
                AND a.attnum > 0
                AND NOT a.attisdropped
                AND CASE WHEN $3::text IS NULL THEN pg_catalog.pg_table_is_visible(c.oid)
                    ELSE n.nspname = $3::text END
        """
        var found = self.maybe_one_row(String(sql), _to_column_metadata, (table, column, schema))
        if not found:
            raise PostgresError(
                String(t'column "{column}" of relation "{table}" does not exist'), SqlState.UNDEFINED_COLUMN
            )
        return found.take()

    def table_exists(mut self, table: String, schema: Optional[String] = None) raises ZouError -> Bool:
        """Check if a table, partitioned table or foreign table exists.

        Args:
            table: The name of the table, exactly as stored: unquoted names in SQL are stored in lower case.
            schema: The schema to look in, or None for those on the search path.

        Returns:
            True if the table exists, False otherwise.

        Raises:
            PostgresError: If the server reports an error.
        """
        return self.exists(table, schema)

    def column_exists(mut self, table: String, column: String, schema: Optional[String] = None) raises ZouError -> Bool:
        """Check if `table`.`column` exists.

        Args:
            table: The name of the table, exactly as stored: unquoted names in SQL are stored in lower case.
            column: The name of the column, exactly as stored.
            schema: The schema to look in, or None for those on the search path.

        Returns:
            True if the column exists, False otherwise.

        Raises:
            PostgresError: If the server reports an error.
        """
        return self.exists(table, schema, column)

    def exists(
        mut self, table: String, schema: Optional[String] = None, column: Optional[String] = None
    ) raises ZouError -> Bool:
        """Check if a table or column exists.

        Args:
            table: The name of the table, exactly as stored: unquoted names in SQL are stored in lower case.
            schema: The schema to look in, or None for those on the search path.
            column: The name of the column, or None to check only table existence.

        Returns:
            True if the table/column exists, False otherwise.

        Raises:
            PostgresError: If the server reports an error.
        """
        comptime sql = """
            SELECT EXISTS (
                SELECT 1
                FROM pg_catalog.pg_class c
                JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                WHERE c.relname = $1::text
                    AND c.relkind IN ('r', 'p', 'f')
                    AND CASE WHEN $2::text IS NULL THEN pg_catalog.pg_table_is_visible(c.oid)
                        ELSE n.nspname = $2::text END
                    AND ($3::text IS NULL OR EXISTS (
                        SELECT 1 FROM pg_catalog.pg_attribute a
                        WHERE a.attrelid = c.oid AND a.attname = $3::text AND a.attnum > 0 AND NOT a.attisdropped
                    ))
            )
        """
        return self.one_column[Bool](String(sql), (table, schema, column))

    def transaction(
        mut self,
        isolation_level: Optional[IsolationLevel] = None,
        *,
        read_only: Optional[Bool] = None,
        deferrable: Optional[Bool] = None,
    ) raises ZouError -> Transaction[origin_of(self)]:
        """Begin a new transaction.

        Used in a `with` block, it is committed when the block ends normally and rolled back if the
        block raises. Otherwise it is rolled back when dropped, unless you call `commit()`.

        If a statement fails, the server rejects every further one until the transaction is rolled back.
        Use a savepoint around a statement whose failure you want to recover from.

        Args:
            isolation_level: How much the transaction sees of concurrent ones.
            read_only: Whether to reject statements that write.
            deferrable: Whether a serializable, read-only transaction may wait at its start in exchange for
                never failing with a serialization failure.

        Returns:
            A new Transaction object.

        Raises:
            PostgresError: If a transaction is already open, or beginning one fails.

        #### Example:

        ```mojo
        from zou import Connection, IsolationLevel

        def perform_queries(mut conn: Connection) raises:
            with conn.transaction(IsolationLevel.serializable) as tx:
                _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
                _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])
        ```
        """
        var options = self._transaction_options
        if isolation_level:
            options.isolation_level = isolation_level
        if read_only:
            options.read_only = read_only
        if deferrable:
            options.deferrable = deferrable
        return Transaction(Pointer(to=self), options)

    def set_transaction_options(mut self, options: TransactionOptions):
        """Sets what `transaction()` uses for the options it isn't given.

        Args:
            options: The new defaults. Those that are None are left to the server.
        """
        self._transaction_options = options

    def savepoint(mut self, name: Optional[String] = None) raises ZouError -> Savepoint[origin_of(self)]:
        """Begin a new savepoint.

        Outside of a transaction this also begins one, which ends with the savepoint.

        Used in a `with` block, it is committed when the block ends normally and rolled back if the
        block raises. Otherwise it is rolled back when dropped, unless you call `commit()`.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new Savepoint object.

        Raises:
            PostgresError: If the underlying Postgres call fails.

        #### Example:

        ```mojo
        from zou import Connection

        def perform_queries(mut conn: Connection) raises:
            with conn.savepoint() as sp:
                _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
                _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])
        ```
        """
        if name:
            return Savepoint[origin_of(self)](Pointer(to=self), name.value())
        else:
            return Savepoint[origin_of(self)](Pointer(to=self))
