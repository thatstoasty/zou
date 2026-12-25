"""Transactions and savepoints."""
from zou.client import Client
from zou.connection import Connection
from zou.copy import CopyIn, CopyOut
from zou.cursor import Cursor
from zou.error import PostgresError, ZouError
from zou.large_object import LargeObject
from zou.libpq.types import Oid
from zou.pending import PendingQuery
from zou.pipeline import Pipeline
from zou.row import MappedRows, Row, Rows, RowTransformFn, TypedRows
from zou.sqlstate import SqlState
from zou.statement import Statement
from zou.stream import DEFAULT_CHUNK_SIZE, RowStream
from zou.util import MoveDestructible, quote_identifier


enum IsolationLevel(Equatable, ImplicitlyCopyable, Writable):
    """How much a transaction sees of what other transactions do while it runs.

    See [Transaction Isolation](https://www.postgresql.org/docs/current/transaction-iso.html) for details.
    Postgres treats READ UNCOMMITTED as READ COMMITTED, so it has no case here.
    """

    case read_committed
    """Each statement sees what was committed before it started. The server's default, unless configured otherwise."""
    case repeatable_read
    """Every statement sees what was committed before the transaction's first statement."""
    case serializable
    """As if transactions ran one after the other. Be ready to retry on `SqlState.SERIALIZATION_FAILURE`."""

    def to_sql(self) -> StaticString:
        """Returns the level as it is written in `BEGIN`.

        Returns:
            The SQL.
        """
        match self:
            case .read_committed:
                return "ISOLATION LEVEL READ COMMITTED"
            case .repeatable_read:
                return "ISOLATION LEVEL REPEATABLE READ"
            case .serializable:
                return "ISOLATION LEVEL SERIALIZABLE"


@fieldwise_init
struct TransactionOptions(ImplicitlyCopyable):
    """The characteristics of a transaction. The server's configured defaults apply to those left as None."""

    var isolation_level: Optional[IsolationLevel]
    """The isolation level."""
    var read_only: Optional[Bool]
    """Whether statements that write are rejected."""
    var deferrable: Optional[Bool]
    """Whether a serializable, read-only transaction may wait for a snapshot that can't cause a serialization failure."""

    def __init__(out self):
        """Creates options that leave everything to the server."""
        self.isolation_level = None
        self.read_only = None
        self.deferrable = None

    def to_sql(self) -> String:
        """Returns the statement that begins a transaction with these options.

        Returns:
            The SQL.
        """
        var modes = List[String]()
        if self.isolation_level:
            modes.append(String(self.isolation_level.value().to_sql()))
        if self.read_only:
            modes.append("READ ONLY" if self.read_only.value() else "READ WRITE")
        if self.deferrable:
            modes.append("DEFERRABLE" if self.deferrable.value() else "NOT DEFERRABLE")
        return String("BEGIN ", ", ".join(modes))


@fieldwise_init
struct DeleteBehavior(Equatable, ImplicitlyCopyable, TrivialRegisterPassable):
    """Options for how a Transaction or Savepoint should behave when it is deleted."""

    var value: Int
    """Internal enum value."""
    comptime ROLLBACK = Self(0)
    """Roll back the changes. This is the default."""
    comptime COMMIT = Self(1)
    """Commit the changes."""
    comptime IGNORE = Self(2)
    """Do not commit or roll back changes - this will leave the transaction or
    savepoint open, so should be used with care."""
    comptime PANIC = Self(3)
    """Panic. Used to enforce intentional behavior during development."""

    def __eq__(self, other: Self) -> Bool:
        """Check if two DeleteBehavior values are equal.

        Args:
            other: The other value to compare against.

        Returns:
            True if the values are equal, False otherwise.
        """
        return self.value == other.value


enum TransactionState(Equatable, ImplicitlyCopyable, Writable):
    """What a connection's session is doing."""

    case none
    """No transaction is open."""
    case active
    """A command is in progress."""
    case open
    """A transaction is open."""
    case failed
    """A transaction is open but a statement in it failed. Every further statement is rejected until the
    transaction, or a savepoint made before the failure, is rolled back."""
    case unknown
    """The connection is broken."""


@fieldwise_init
struct TransactionRolledBackError(Copyable, Writable):
    """Error when `commit` is called after a statement in the transaction failed.

    The server answers such a `COMMIT` by rolling back, and does not report that as an error.
    """

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the transaction was rolled back, because a statement in it had failed")


@fieldwise_init
struct TransactionClosedUnexpectedlyError(Copyable, Writable):
    """Error when a `Transaction` with the `PANIC` drop behavior is finished without being committed or rolled back."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the transaction was neither committed nor rolled back")


struct Transaction[conn_origin: MutOrigin](Client):
    """Represents a transaction on a database connection.

    Parameters:
        conn_origin: The origin of the database connection pointer.

    #### Note:

    Transactions will roll back by default. Use `commit` method to explicitly
    commit the transaction, or use `rollback` to roll back when the transaction is deleted.

    #### Example:

    ```mojo
    from zou import Connection
    def perform_queries(mut conn: Connection) raises:
        var tx = conn.transaction()

        _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
        _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])

        tx.commit()
    ```
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var delete_behavior: DeleteBehavior
    """The behavior when the transaction is deleted."""
    var finished: Bool
    """Whether the transaction has been finished (committed or rolled back)."""

    def __init__(
        out self,
        conn: Pointer[Connection, Self.conn_origin],
        options: TransactionOptions = TransactionOptions(),
        delete_behavior: DeleteBehavior = DeleteBehavior.ROLLBACK,
    ) raises ZouError:
        """Begin a new transaction.

        Args:
            conn: The database connection.
            options: The isolation level and access mode.
            delete_behavior: The cleanup behavior, defaults to ROLLBACK.

        Raises:
            Error: If the underlying Postgres call fails.
        """
        self.conn = conn
        self.delete_behavior = delete_behavior
        # Nothing to clean up if beginning fails.
        self.finished = True
        conn[].db.check_idle()
        # The server only warns about this, and committing the inner transaction would commit the outer one.
        if not conn[].is_autocommit():
            raise PostgresError("there is already a transaction in progress", SqlState.ACTIVE_SQL_TRANSACTION)
        conn[].execute_batch(options.to_sql())
        conn[].transactions += 1
        self.finished = False

    def __deinit__(deinit self):
        """Destructor for the Transaction.

        If the transaction has not been finished (committed or rolled back),
        it will be finished according to the current `delete_behavior`.
        """
        try:
            self^.finish()
        except:
            # There's not much we can do in a destructor if finish fails.
            # If a user wants to handle errors, they should use finish() directly.
            pass

    def __enter__(var self) -> Self:
        """Enter the transaction context manager.

        Returns:
            The transaction.
        """
        return self^

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Savepoint[Self.conn_origin]:
        """Create a new savepoint within this transaction.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            Error: If the underlying Postgres call fails.
        """
        if name:
            return Savepoint[Self.conn_origin](self.conn, name.value())
        else:
            return Savepoint[Self.conn_origin](self.conn)

    def execute[P: AnyType](self, var sql: String, params: P = ()) raises ZouError -> Int64:
        """Executes a SQL statement with the given parameters on the underlying connection.

        Thin forwarding method to `Connection.execute`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL statement to execute.
            params: The parameters to bind to the SQL statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The number of rows affected by the statement.

        Raises:
            Error: If parameter binding fails or the underlying Postgres call fails.
        """
        return self.conn[].execute(sql^, params)

    def execute_batch[*Ts: Writable](self, *sql: *Ts) raises PostgresError:
        """Executes a batch of SQL statements on the underlying connection.

        Thin forwarding method to `Connection.execute_batch`.

        Parameters:
            Ts: The types of the SQL pieces, which are written together into one string.

        Args:
            sql: The batch of SQL statements to execute.

        Raises:
            Error: If the underlying Postgres call fails.
        """
        self.conn[].execute_batch(String(*sql))

    def prepare(mut self, sql: String) raises ZouError -> Statement[origin_of(self, self.conn[])]:
        """Prepares a SQL statement for execution. See `Connection.prepare`.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            ZouError: If the server rejects the SQL.
        """
        comptime O = origin_of(self, self.conn[])
        return Statement[O](self.conn.unsafe_origin_cast[O](), self.conn[]._prepare_raw(sql.copy()))

    def prepare_cached(mut self, sql: String) raises ZouError -> Statement[origin_of(self, self.conn[])]:
        """Prepares a SQL statement, reusing one from the connection's cache if available. See
        `Connection.prepare_cached`.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            ZouError: If the server rejects the SQL.
        """
        comptime O = origin_of(self, self.conn[])
        var key = String(sql.strip())
        var stmt = self.conn[]._prepare_cached_raw(key)
        return Statement[O](self.conn.unsafe_origin_cast[O](), stmt^, key^)

    def cursor[
        P: AnyType, //
    ](mut self, var sql: String, params: P = (), *, scroll: Bool = False) raises ZouError -> Cursor[
        origin_of(self, self.conn[])
    ]:
        """Declares a server-side cursor, which returns the rows of a query in batches.

        Other statements can run on the connection between the batches, which `stream()` doesn't allow. The cursor
        lasts until it is dropped or the transaction ends. See `Cursor`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The query: a `SELECT` or `VALUES`.
            params: The parameters to bind to the query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            scroll: Whether the cursor can also move backwards. That can make the query slower.

        Returns:
            The cursor.

        Raises:
            PostgresError: If the server rejects the query. Some errors only occur when rows are fetched.
            InvalidParameterCountError: If the number of parameters given doesn't match the query.
        """
        var name = self.conn[]._declare_cursor(sql^, params, scroll)
        return Cursor(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), name^)

    def start_query[
        P: AnyType, //
    ](mut self, var sql: String, params: P = ()) raises ZouError -> PendingQuery[origin_of(self, self.conn[])]:
        """Sends a statement without waiting for its result. See `Connection.start_query`.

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
        return PendingQuery(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), sql^, params)

    def create_large_object(self) raises ZouError -> Oid:
        """Creates an empty large object. Open it to write to it.

        Returns:
            Its OID, to store in a table: nothing else refers to the object.

        Raises:
            PostgresError: If the server reports an error.
        """
        return self.conn[].one_column[Oid]("SELECT pg_catalog.lo_create(0)")

    def open_large_object(
        mut self, oid: Oid, *, read_only: Bool = False
    ) raises ZouError -> LargeObject[origin_of(self, self.conn[])]:
        """Opens a large object to read or write parts of it. See `LargeObject`.

        Args:
            oid: The OID of the object.
            read_only: Whether to refuse writing.

        Returns:
            The object, positioned at its start.

        Raises:
            PostgresError: If there is no such object, or it may not be opened.
        """
        return LargeObject(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), oid, read_only=read_only)

    def delete_large_object(self, oid: Oid) raises ZouError:
        """Deletes a large object. Deleting the row that holds its OID doesn't do that.

        Args:
            oid: The OID of the object.

        Raises:
            PostgresError: If there is no such object, or it may not be deleted.
        """
        _ = self.conn[].one_column[Int]("SELECT pg_catalog.lo_unlink($1::pg_catalog.oid)", (oid,))

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

    def notify(self, var channel: String, var payload: String = "") raises ZouError:
        """Sends a notification when the transaction commits. See `Connection.notify`.

        Args:
            channel: The channel's name. Upper and lower case differ.
            payload: The message, less than 8000 bytes.

        Raises:
            PostgresError: If the server rejects the name or the message.
        """
        self.conn[].notify(channel^, payload^)

    def one_row[
        T: Movable & Deinitable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](self, var sql: String, var transform: F, params: P = ()) raises ZouError -> T:
        """Executes a SQL query and returns a single row, using the underlying connection.

        Thin forwarding method to `Connection.one_row`.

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
            ZouError: If the query fails, or returns no rows or more than one
                (`QueryReturnedNoRowsError`, `QueryReturnedMoreThanOneRowError`).
        """
        return self.conn[].one_row(sql^, transform^, params)

    def maybe_one_row[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](self, var sql: String, var transform: F, params: P = ()) raises ZouError -> Optional[T]:
        """Executes a SQL query and returns a single row, or None if no rows are returned.

        Thin forwarding method to `Connection.maybe_one_row`.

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
            Error: If the query fails.
        """
        return self.conn[].maybe_one_row(sql^, transform^, params)

    def query[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Rows:
        """Runs a query and returns its rows. See `Connection.query`.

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
        return self.conn[].query(sql^, params)

    def one_row[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Row:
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
        return self.conn[].one_row(sql^, params)

    def maybe_one_row[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Optional[Row]:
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
        return self.conn[].maybe_one_row(sql^, params)

    def one_column[T: Movable, P: AnyType](self, var sql: String, params: P = ()) raises ZouError -> T:
        """Fetches a single column from the first row of the result set, using the underlying connection.

        Thin forwarding method to `Connection.one_column`.

        Parameters:
            T: The type to retrieve the value as. Must conform to `FromSQL`.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The value of the first column in the first row of the result set.

        Raises:
            Error: If the query fails or no rows are returned.
        """
        return self.conn[].one_column[T](sql^, params)

    def stream[
        P: AnyType, //
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> RowStream[
        origin_of(self, self.conn[])
    ]:
        """Runs a query and returns its rows while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]()

    def stream[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](
        mut self, var sql: String, var transform: F, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE
    ) raises ZouError -> MappedRows[T, F, RowStream[origin_of(self, self.conn[])]]:
        """Runs a query and transforms its rows while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return (
            self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]().map(transform^)
        )

    def stream[
        P: AnyType,
        //,
        T: MoveDestructible,
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> TypedRows[
        T, RowStream[origin_of(self, self.conn[])]
    ]:
        """Runs a query and converts its rows into the struct `T` while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]().as_type[T]()

    def copy_in(mut self, var sql: String) raises ZouError -> CopyIn[origin_of(self, self.conn[])]:
        """Starts loading rows with `COPY ... FROM STDIN`, the fastest way to insert many.

        Use it in a `with` block. The underlying connection is busy until the copy has ended. See `CopyIn`.

        Args:
            sql: The `COPY ... FROM STDIN` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self.conn[]._start_copy(sql^, to_server=True)
        return CopyIn(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), started[0].copy(), started[1])

    def copy_out(mut self, var sql: String) raises ZouError -> CopyOut[origin_of(self, self.conn[])]:
        """Starts exporting data with `COPY ... TO STDOUT`.

        Use it in a `with` block. The underlying connection is busy until the copy has ended. See `CopyOut`.

        Args:
            sql: The `COPY ... TO STDOUT` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self.conn[]._start_copy(sql^, to_server=False)
        return CopyOut(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), started[0].copy(), started[1])

    def changes(self) -> Int64:
        """Returns the number of rows changed, inserted, or deleted by the most
        recent SQL statement on the underlying connection.

        Thin forwarding method to `Connection.changes`.

        Returns:
            The number of rows changed by the last operation.
        """
        return self.conn[].changes()

    def commit(mut self) raises ZouError:
        """Commits the transaction.

        Raises:
            TransactionRolledBackError: If a statement in the transaction had failed. It is rolled back.
            PostgresError: If the commit fails, e.g. because of a deferred constraint. The server then rolls
                the transaction back.
        """
        self._check_open()
        var failed = self.conn[].transaction_state() == TransactionState.failed
        try:
            self.conn[].execute_batch("COMMIT")
        finally:
            self.finished = self.conn[].is_autocommit()
        if failed:
            raise TransactionRolledBackError()

    def rollback(mut self) raises PostgresError:
        """Rolls back the transaction.

        Raises:
            PostgresError: If the rollback fails.
        """
        self._check_open()
        self.conn[].execute_batch("ROLLBACK")
        self.finished = True

    def _check_open(self) raises PostgresError:
        # The server only warns about ending a transaction that is not open.
        if self.finished or self.conn[].is_autocommit():
            raise PostgresError("there is no transaction in progress", SqlState.NO_ACTIVE_SQL_TRANSACTION)

    def finish(deinit self) raises ZouError:
        """Consumes the transaction, committing or rolling back according to the
        current setting (see `delete_behavior`).

        Functionally equivalent to the destructor implementation, but allows
        callers to see any errors that occur.

        Raises:
            PostgresError: If the finish operation fails.
            TransactionClosedUnexpectedlyError: If the delete behavior is set to PANIC, the Transaction is deinitialized, and it's not already finished.
        """
        if self.finished:
            return

        if self.conn[].is_autocommit():
            return

        if self.delete_behavior == DeleteBehavior.COMMIT or self.delete_behavior == DeleteBehavior.ROLLBACK:
            # Refusing to end the transaction because of a stream would leave it open without anyone knowing.
            self.conn[].db.interrupt()

        if self.delete_behavior == DeleteBehavior.COMMIT:
            try:
                self.commit()
            except e:
                # A failed commit normally ends the transaction, but make sure.
                if not self.conn[].is_autocommit():
                    self.rollback()
                raise e^
        elif self.delete_behavior == DeleteBehavior.ROLLBACK:
            self.rollback()
        elif self.delete_behavior == DeleteBehavior.IGNORE:
            return
        elif self.delete_behavior == DeleteBehavior.PANIC:
            raise TransactionClosedUnexpectedlyError()


@fieldwise_init
struct SavepointClosedUnexpectedlyError(Copyable, Writable):
    """Error when a `Savepoint` with the `PANIC` drop behavior is finished without being committed or rolled back."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the savepoint was neither committed nor rolled back")


struct Savepoint[conn_origin: MutOrigin](Client):
    """Represents a savepoint on a database connection.

    Parameters:
        conn_origin: The origin of the database connection pointer.

    #### Note:

    Savepoints will roll back by default. Use `commit` method to explicitly
    commit the savepoint, or use `rollback` to roll back when the savepoint is deleted.

    #### Example:

    ```mojo
    from zou import Connection

    def perform_queries(mut conn: Connection) raises:
        var sp = conn.savepoint()

        _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
        _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])

        sp.commit()
    ```
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var name: String
    """The name of the savepoint."""
    var delete_behavior: DeleteBehavior
    """The behavior when the savepoint is deleted."""
    var committed: Bool
    """Whether the savepoint has been committed."""
    var _owns_transaction: Bool
    """Whether creating the savepoint began a transaction, which has to end with it."""

    def __init__(
        out self,
        conn: Pointer[Connection, Self.conn_origin],
        name: String = "zou_sp",
        delete_behavior: DeleteBehavior = DeleteBehavior.ROLLBACK,
    ) raises ZouError:
        """Begin a new savepoint.

        Postgres only has savepoints inside a transaction. Outside of one, this begins a transaction that
        ends when the savepoint is committed or finished, which is what SQLite does.

        Args:
            conn: The database connection.
            name: The name of the savepoint. Defaults to "zou_sp".
            delete_behavior: The cleanup behavior, defaults to ROLLBACK.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        self.conn = conn
        self.name = name
        self.delete_behavior = delete_behavior
        # Nothing to clean up if creating it fails.
        self.committed = True
        self._owns_transaction = False
        conn[].db.check_idle()
        self._owns_transaction = conn[].is_autocommit()
        if self._owns_transaction:
            conn[].execute_batch("BEGIN; SAVEPOINT ", quote_identifier(name))
            conn[].transactions += 1
        else:
            conn[].execute_batch("SAVEPOINT ", quote_identifier(name))
        self.committed = False

    def __deinit__(deinit self):
        """Destructor for the Savepoint.

        If the savepoint has not been committed, it will be rolled back.
        """
        try:
            self^.finish()
        except:
            # There's not much we can do in a destructor if finish fails.
            # If a user wants to handle errors, they should use finish() directly.
            pass

    def __enter__(var self) -> Self:
        """Enter the savepoint context manager.

        Returns:
            The savepoint.
        """
        return self^

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Self:
        """Create a new nested savepoint within this savepoint.

        Args:
            name: The name of the nested savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            Error: If the underlying Postgres call fails.
        """
        if name:
            return Self(self.conn, name.value())
        else:
            return Self(self.conn)

    def execute[P: AnyType](self, var sql: String, params: P = ()) raises ZouError -> Int64:
        """Executes a SQL statement with the given parameters on the underlying connection.

        Thin forwarding method to `Connection.execute`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL statement to execute.
            params: The parameters to bind to the SQL statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The number of rows affected by the statement.

        Raises:
            ZouError: If parameter binding fails or the underlying Postgres call fails.
        """
        return self.conn[].execute(sql^, params)

    def execute_batch[*Ts: Writable](self, *sql: *Ts) raises PostgresError:
        """Executes a batch of SQL statements on the underlying connection.

        Thin forwarding method to `Connection.execute_batch`.

        Parameters:
            Ts: The types of the SQL pieces, which are written together into one string.

        Args:
            sql: The batch of SQL statements to execute.

        Raises:
            PostgresError: If the underlying Postgres call fails.
        """
        self.conn[].execute_batch(String(*sql))

    def prepare(mut self, sql: String) raises ZouError -> Statement[origin_of(self, self.conn[])]:
        """Prepares a SQL statement for execution. See `Connection.prepare`.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            ZouError: If the server rejects the SQL.
        """
        comptime O = origin_of(self, self.conn[])
        return Statement[O](self.conn.unsafe_origin_cast[O](), self.conn[]._prepare_raw(sql.copy()))

    def prepare_cached(mut self, sql: String) raises ZouError -> Statement[origin_of(self, self.conn[])]:
        """Prepares a SQL statement, reusing one from the connection's cache if available. See
        `Connection.prepare_cached`.

        Args:
            sql: The SQL statement to prepare.

        Returns:
            The prepared statement.

        Raises:
            ZouError: If the server rejects the SQL.
        """
        comptime O = origin_of(self, self.conn[])
        var key = String(sql.strip())
        var stmt = self.conn[]._prepare_cached_raw(key)
        return Statement[O](self.conn.unsafe_origin_cast[O](), stmt^, key^)

    def cursor[
        P: AnyType, //
    ](mut self, var sql: String, params: P = (), *, scroll: Bool = False) raises ZouError -> Cursor[
        origin_of(self, self.conn[])
    ]:
        """Declares a server-side cursor, which returns the rows of a query in batches.

        Other statements can run on the connection between the batches, which `stream()` doesn't allow. The cursor
        lasts until it is dropped or the transaction ends. See `Cursor`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The query: a `SELECT` or `VALUES`.
            params: The parameters to bind to the query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            scroll: Whether the cursor can also move backwards. That can make the query slower.

        Returns:
            The cursor.

        Raises:
            PostgresError: If the server rejects the query. Some errors only occur when rows are fetched.
            InvalidParameterCountError: If the number of parameters given doesn't match the query.
        """
        var name = self.conn[]._declare_cursor(sql^, params, scroll)
        return Cursor(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), name^)

    def start_query[
        P: AnyType, //
    ](mut self, var sql: String, params: P = ()) raises ZouError -> PendingQuery[origin_of(self, self.conn[])]:
        """Sends a statement without waiting for its result. See `Connection.start_query`.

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
        return PendingQuery(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), sql^, params)

    def create_large_object(self) raises ZouError -> Oid:
        """Creates an empty large object. Open it to write to it.

        Returns:
            Its OID, to store in a table: nothing else refers to the object.

        Raises:
            PostgresError: If the server reports an error.
        """
        return self.conn[].one_column[Oid]("SELECT pg_catalog.lo_create(0)")

    def open_large_object(
        mut self, oid: Oid, *, read_only: Bool = False
    ) raises ZouError -> LargeObject[origin_of(self, self.conn[])]:
        """Opens a large object to read or write parts of it. See `LargeObject`.

        Args:
            oid: The OID of the object.
            read_only: Whether to refuse writing.

        Returns:
            The object, positioned at its start.

        Raises:
            PostgresError: If there is no such object, or it may not be opened.
        """
        return LargeObject(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), oid, read_only=read_only)

    def delete_large_object(self, oid: Oid) raises ZouError:
        """Deletes a large object. Deleting the row that holds its OID doesn't do that.

        Args:
            oid: The OID of the object.

        Raises:
            PostgresError: If there is no such object, or it may not be deleted.
        """
        _ = self.conn[].one_column[Int]("SELECT pg_catalog.lo_unlink($1::pg_catalog.oid)", (oid,))

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

    def notify(self, var channel: String, var payload: String = "") raises ZouError:
        """Sends a notification when the transaction commits. See `Connection.notify`.

        Args:
            channel: The channel's name. Upper and lower case differ.
            payload: The message, less than 8000 bytes.

        Raises:
            PostgresError: If the server rejects the name or the message.
        """
        self.conn[].notify(channel^, payload^)

    def one_row[
        T: Movable & Deinitable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](self, var sql: String, var transform: F, params: P = ()) raises ZouError -> T:
        """Executes a SQL query and returns a single row, using the underlying connection.

        Thin forwarding method to `Connection.one_row`.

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
            ZouError: If the query fails, or returns no rows or more than one
                (`QueryReturnedNoRowsError`, `QueryReturnedMoreThanOneRowError`).
        """
        return self.conn[].one_row(sql^, transform^, params)

    def maybe_one_row[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](self, var sql: String, var transform: F, params: P = ()) raises ZouError -> Optional[T]:
        """Executes a SQL query and returns a single row, or None if no rows are returned.

        Thin forwarding method to `Connection.maybe_one_row`.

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
            Error: If the query fails.
        """
        return self.conn[].maybe_one_row(sql^, transform^, params)

    def query[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Rows:
        """Runs a query and returns its rows. See `Connection.query`.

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
        return self.conn[].query(sql^, params)

    def one_row[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Row:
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
        return self.conn[].one_row(sql^, params)

    def maybe_one_row[P: AnyType, //](self, var sql: String, params: P = ()) raises ZouError -> Optional[Row]:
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
        return self.conn[].maybe_one_row(sql^, params)

    def one_column[T: Movable, P: AnyType](self, var sql: String, params: P = ()) raises ZouError -> T:
        """Fetches a single column from the first row of the result set, using the underlying connection.

        Thin forwarding method to `Connection.one_column`.

        Parameters:
            T: The type to retrieve the value as. Must conform to `FromSQL`.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL query to execute.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The value of the first column in the first row of the result set.

        Raises:
            Error: If the query fails or no rows are returned.
        """
        return self.conn[].one_column[T](sql^, params)

    def stream[
        P: AnyType, //
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> RowStream[
        origin_of(self, self.conn[])
    ]:
        """Runs a query and returns its rows while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]()

    def stream[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](
        mut self, var sql: String, var transform: F, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE
    ) raises ZouError -> MappedRows[T, F, RowStream[origin_of(self, self.conn[])]]:
        """Runs a query and transforms its rows while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return (
            self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]().map(transform^)
        )

    def stream[
        P: AnyType,
        //,
        T: MoveDestructible,
    ](mut self, var sql: String, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> TypedRows[
        T, RowStream[origin_of(self, self.conn[])]
    ]:
        """Runs a query and converts its rows into the struct `T` while the server is still sending them.

        The underlying connection is busy until the last row has been read. See `Connection.stream`.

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
        return self.conn[]._stream(sql^, params, chunk_size)._rebind_origin[origin_of(self, self.conn[])]().as_type[T]()

    def copy_in(mut self, var sql: String) raises ZouError -> CopyIn[origin_of(self, self.conn[])]:
        """Starts loading rows with `COPY ... FROM STDIN`, the fastest way to insert many.

        Use it in a `with` block. The underlying connection is busy until the copy has ended. See `CopyIn`.

        Args:
            sql: The `COPY ... FROM STDIN` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self.conn[]._start_copy(sql^, to_server=True)
        return CopyIn(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), started[0].copy(), started[1])

    def copy_out(mut self, var sql: String) raises ZouError -> CopyOut[origin_of(self, self.conn[])]:
        """Starts exporting data with `COPY ... TO STDOUT`.

        Use it in a `with` block. The underlying connection is busy until the copy has ended. See `CopyOut`.

        Args:
            sql: The `COPY ... TO STDOUT` statement. It can't have parameters.

        Returns:
            The copy.

        Raises:
            PostgresError: If the server rejects the statement, the SQL is not such a COPY, or the connection is
                busy.
        """
        var started = self.conn[]._start_copy(sql^, to_server=False)
        return CopyOut(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])](), started[0].copy(), started[1])

    def changes(self) -> Int64:
        """Returns the number of rows changed, inserted, or deleted by the most
        recent SQL statement on the underlying connection.

        Thin forwarding method to `Connection.changes`.

        Returns:
            The number of rows changed by the last operation.
        """
        return self.conn[].changes()

    def commit(mut self) raises PostgresError:
        """Commits the savepoint, keeping its changes if the transaction around it is committed too.

        Raises:
            PostgresError: If the commit fails, e.g. because a statement failed after the savepoint was made.
        """
        self.conn[].execute_batch("RELEASE ", quote_identifier(self.name))
        self.committed = True
        if self._owns_transaction:
            self.conn[].execute_batch("COMMIT")

    def rollback(mut self) raises PostgresError:
        """Roll back a savepoint.

        ## Note

        Unlike Transactions, savepoints remain active after they have been
        rolled back, and can be rolled back again or committed.

        Raises:
            PostgresError: If the rollback fails.
        """
        self.conn[].execute_batch("ROLLBACK TO ", quote_identifier(self.name))

    def finish(deinit self) raises ZouError:
        """Consumes the savepoint, committing or rolling back according to the
        current setting (see `delete_behavior`).

        Functionally equivalent to the destructor implementation, but allows
        callers to see any errors that occur.

        Raises:
            PostgresError: If the finish operation fails.
            SavepointClosedUnexpectedlyError: If the delete behavior is PANIC and the savepoint was not committed.
        """
        if self.committed:
            return

        if self.delete_behavior == DeleteBehavior.COMMIT or self.delete_behavior == DeleteBehavior.ROLLBACK:
            # As for a transaction.
            self.conn[].db.interrupt()

        if self.delete_behavior == DeleteBehavior.COMMIT:
            try:
                self.commit()
            except e:
                # Undo what the savepoint did, so that the transaction around it can go on.
                if not self.conn[].is_autocommit():
                    self.rollback()
                    self.commit()
                raise e^
        elif self.delete_behavior == DeleteBehavior.ROLLBACK:
            self.rollback()
            self.commit()  # Release the savepoint after rollback
        elif self.delete_behavior == DeleteBehavior.IGNORE:
            pass
        elif self.delete_behavior == DeleteBehavior.PANIC:
            raise SavepointClosedUnexpectedlyError()
