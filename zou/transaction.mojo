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


trait ConnectionMethods(Client):
    """The `Connection` methods that transactions, savepoints and their `with` block handles all offer, and whose
    result doesn't borrow the connection.

    Each one runs on the underlying connection, so it makes no difference whether a statement goes
    through `tx`, through a savepoint inside it, or through the connection itself.
    """

    # The methods whose result borrows, such as `prepare()`, are repeated in each struct instead: their return type
    # has to name the connection's origin, and a trait can't declare an origin for its structs to provide.

    def _connection(self) -> Pointer[Connection, MutUntrackedOrigin]:
        """Returns the underlying connection.

        The origin is untracked because a trait can't name the implementing struct's connection
        origin. The methods below only use the pointer while `self` keeps the connection borrowed,
        and return nothing that refers to it.

        Returns:
            A pointer to the connection.
        """
        ...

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
        return self._connection()[].execute(sql^, params)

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
        self._connection()[].execute_batch(String(*sql))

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
        return self._connection()[].query(sql^, params)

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
        return self._connection()[].one_row(sql^, transform^, params)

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
        return self._connection()[].one_row(sql^, params)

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
        return self._connection()[].maybe_one_row(sql^, transform^, params)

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
        return self._connection()[].maybe_one_row(sql^, params)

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
        return self._connection()[].one_column[T](sql^, params)

    def notify(self, var channel: String, var payload: String = "") raises ZouError:
        """Sends a notification when the transaction commits. See `Connection.notify`.

        Args:
            channel: The channel's name. Upper and lower case differ.
            payload: The message, less than 8000 bytes.

        Raises:
            PostgresError: If the server rejects the name or the message.
        """
        self._connection()[].notify(channel^, payload^)

    def changes(self) -> Int64:
        """Returns the number of rows changed, inserted, or deleted by the most
        recent SQL statement on the underlying connection.

        Thin forwarding method to `Connection.changes`.

        Returns:
            The number of rows changed by the last operation.
        """
        return self._connection()[].changes()

    def create_large_object(self) raises ZouError -> Oid:
        """Creates an empty large object. Open it to write to it.

        Returns:
            Its OID, to store in a table: nothing else refers to the object.

        Raises:
            PostgresError: If the server reports an error.
        """
        return self._connection()[].one_column[Oid]("SELECT pg_catalog.lo_create(0)")

    def delete_large_object(self, oid: Oid) raises ZouError:
        """Deletes a large object. Deleting the row that holds its OID doesn't do that.

        Args:
            oid: The OID of the object.

        Raises:
            PostgresError: If there is no such object, or it may not be deleted.
        """
        _ = self._connection()[].one_column[Int]("SELECT pg_catalog.lo_unlink($1::pg_catalog.oid)", (oid,))


struct Transaction[conn_origin: MutOrigin](ConnectionMethods):
    """A transaction on a database connection.

    In a `with` block, the transaction is committed when the block ends normally, including by
    `return` or `break`. If the block raises, its changes are rolled back and the error is raised further. If
    the commit itself fails, the changes are rolled back and the commit's error is raised.

    Without `with`, the transaction is rolled back when dropped unless you call `commit()`.

    Parameters:
        conn_origin: The origin of the database connection.

    #### Example:

    ```mojo
    from zou import Connection

    def add_users(mut conn: Connection) raises:
        with conn.transaction() as tx:
            _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
            _ = tx.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])
    ```
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var finished: Bool
    """Whether the transaction has been committed or rolled back."""

    def __init__(
        out self,
        conn: Pointer[Connection, Self.conn_origin],
        options: TransactionOptions = TransactionOptions(),
    ) raises ZouError:
        """Begin a new transaction.

        Args:
            conn: The database connection.
            options: The isolation level and access mode.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        self.conn = conn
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
        """Rolls the transaction back if it is still open. Errors are ignored: a destructor can't raise."""
        self._abandon()

    def __enter__(mut self) -> OpenTransaction[Self.conn_origin, origin_of(self)]:
        """Starts a `with` block.

        Returns:
            A handle to this transaction, for use inside the block.
        """
        return OpenTransaction(Pointer(to=self))

    def __exit__(mut self) raises ZouError:
        """Commits when a `with` block ends normally, unless that was already done in the block.

        Raises:
            TransactionRolledBackError: If a statement in the transaction had failed. It is rolled back.
            PostgresError: If the commit fails. The changes are rolled back first.
        """
        if self.finished:
            return
        # Refusing to commit because of a stream would lose the changes. A COPY or pipeline cut short makes the
        # commit fail.
        self.conn[].db.interrupt()
        try:
            self.commit()
        except e:
            self._abandon()
            raise e^

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Rolls back when a `with` block raises.

        Parameters:
            E: The type of the error.

        Args:
            error: The error the block raised.

        Returns:
            False, so that the error is raised further.
        """
        self._abandon()
        return False

    def _connection(self) -> Pointer[Connection, MutUntrackedOrigin]:
        """Returns the underlying connection.

        Returns:
            A pointer to the connection.
        """
        return self.conn.unsafe_origin_cast[MutUntrackedOrigin]()

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Savepoint[Self.conn_origin]:
        """Creates a savepoint within this transaction.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        return _nested_savepoint(self.conn, name)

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

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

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
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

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

    def _abandon(mut self):
        """Rolls back and closes the transaction if it is still open, ignoring errors."""
        if self.finished or self.conn[].is_autocommit():
            return
        self.finished = True
        # Refusing to end the transaction because of a stream would leave it open without anyone knowing.
        self.conn[].db.interrupt()
        try:
            self.conn[].execute_batch("ROLLBACK")
        except:
            pass


struct OpenTransaction[conn_origin: MutOrigin, transaction_origin: MutOrigin](ConnectionMethods):
    """The `tx` in `with conn.transaction() as tx`: a handle to a `Transaction` that the `with` block owns.

    Parameters:
        conn_origin: The origin of the database connection.
        transaction_origin: The origin of the `Transaction`, which keeps the handle from outliving the block.
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var _transaction: Pointer[Transaction[Self.conn_origin], Self.transaction_origin]
    """The transaction this handle controls."""

    def __init__(out self, transaction: Pointer[Transaction[Self.conn_origin], Self.transaction_origin]):
        """Creates a handle.

        Args:
            transaction: The transaction to control.
        """
        self.conn = transaction[].conn
        self._transaction = transaction

    def _connection(self) -> Pointer[Connection, MutUntrackedOrigin]:
        """Returns the underlying connection.

        Returns:
            A pointer to the connection.
        """
        return self.conn.unsafe_origin_cast[MutUntrackedOrigin]()

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Savepoint[Self.conn_origin]:
        """Creates a savepoint within this transaction.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        return _nested_savepoint(self.conn, name)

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

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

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
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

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

    def commit(self) raises ZouError:
        """Commits the transaction now, instead of when the block ends.

        Statements that run after this in the block are outside any transaction and take effect at once.

        Raises:
            TransactionRolledBackError: If a statement in the transaction had failed. It is rolled back.
            PostgresError: If the commit fails, e.g. because of a deferred constraint. The server then rolls
                the transaction back.
        """
        self._transaction[].commit()

    def rollback(self) raises PostgresError:
        """Rolls the transaction back, so that the end of the block commits nothing.

        Statements that run after this in the block are outside any transaction and take effect at once.

        Raises:
            PostgresError: If the rollback fails.
        """
        self._transaction[].rollback()


def _nested_savepoint[
    conn_origin: MutOrigin, //
](conn: Pointer[Connection, conn_origin], name: Optional[String]) raises ZouError -> Savepoint[conn_origin]:
    """Creates a savepoint, with the default name if `name` is None.

    Parameters:
        conn_origin: The origin of the database connection.

    Args:
        conn: The database connection.
        name: The savepoint name, if any.

    Returns:
        The savepoint.

    Raises:
        ZouError: If the underlying Postgres call fails.
    """
    guard case .some(savepoint_name) = name else:
        return Savepoint(conn)
    return Savepoint(conn, savepoint_name)


struct Savepoint[conn_origin: MutOrigin](ConnectionMethods):
    """A savepoint on a database connection.

    In a `with` block, the savepoint is released, which keeps its changes, when the block ends normally, including by
    `return` or `break`. If the block raises, its changes are rolled back and the error is raised further. If
    the commit itself fails, the changes are rolled back and the commit's error is raised.

    Without `with`, the savepoint is rolled back when dropped unless you call `commit()`.

    Parameters:
        conn_origin: The origin of the database connection.

    #### Example:

    ```mojo
    from zou import Connection

    def add_users(mut conn: Connection) raises:
        with conn.savepoint() as sp:
            _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])
            _ = sp.execute("INSERT INTO users (name) VALUES ($1)", ["Bob"])
    ```
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var name: String
    """The name of the savepoint."""
    var committed: Bool
    """Whether the savepoint has been committed (released)."""
    var _owns_transaction: Bool
    """Whether creating the savepoint began a transaction, which has to end with it."""

    def __init__(
        out self,
        conn: Pointer[Connection, Self.conn_origin],
        name: String = "zou_sp",
    ) raises ZouError:
        """Begin a new savepoint.

        Postgres only has savepoints inside a transaction. Outside of one, this begins a transaction that
        ends when the savepoint is committed or dropped, which is what SQLite does.

        Args:
            conn: The database connection.
            name: The name of the savepoint. Defaults to "zou_sp".

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        self.conn = conn
        self.name = name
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
        """Rolls the savepoint back if it is still open. Errors are ignored: a destructor can't raise."""
        self._abandon()

    def __enter__(mut self) -> OpenSavepoint[Self.conn_origin, origin_of(self)]:
        """Starts a `with` block.

        Returns:
            A handle to this savepoint, for use inside the block.
        """
        return OpenSavepoint(Pointer(to=self))

    def __exit__(mut self) raises PostgresError:
        """Commits when a `with` block ends normally, unless that was already done in the block.

        Raises:
            PostgresError: If the commit fails. The changes are rolled back first.
        """
        if self.committed:
            return
        # Refusing to commit because of a stream would lose the changes. A COPY or pipeline cut short makes the
        # commit fail.
        self.conn[].db.interrupt()
        try:
            self.commit()
        except e:
            self._abandon()
            raise e^

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Rolls back when a `with` block raises.

        Parameters:
            E: The type of the error.

        Args:
            error: The error the block raised.

        Returns:
            False, so that the error is raised further.
        """
        self._abandon()
        return False

    def _connection(self) -> Pointer[Connection, MutUntrackedOrigin]:
        """Returns the underlying connection.

        Returns:
            A pointer to the connection.
        """
        return self.conn.unsafe_origin_cast[MutUntrackedOrigin]()

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Savepoint[Self.conn_origin]:
        """Creates a savepoint within this savepoint.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        return _nested_savepoint(self.conn, name)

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

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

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
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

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
        """Rolls the savepoint back.

        Unlike a transaction, a savepoint stays open after it is rolled back: you can keep writing
        in it, roll it back again or commit it.

        Raises:
            PostgresError: If the rollback fails.
        """
        self.conn[].execute_batch("ROLLBACK TO ", quote_identifier(self.name))

    def _abandon(mut self):
        """Rolls back and closes the savepoint if it is still open, ignoring errors."""
        if self.committed or self.conn[].is_autocommit():
            return
        self.committed = True
        # As for a transaction.
        self.conn[].db.interrupt()
        try:
            if self._owns_transaction:
                self.conn[].execute_batch("ROLLBACK")
            else:
                self.conn[].execute_batch("ROLLBACK TO ", quote_identifier(self.name))
                self.conn[].execute_batch("RELEASE ", quote_identifier(self.name))
        except:
            pass


struct OpenSavepoint[conn_origin: MutOrigin, savepoint_origin: MutOrigin](ConnectionMethods):
    """The `sp` in `with conn.savepoint() as sp`: a handle to a `Savepoint` that the `with` block owns.

    Parameters:
        conn_origin: The origin of the database connection.
        savepoint_origin: The origin of the `Savepoint`, which keeps the handle from outliving the block.
    """

    var conn: Pointer[Connection, Self.conn_origin]
    """A pointer to the database connection."""
    var _savepoint: Pointer[Savepoint[Self.conn_origin], Self.savepoint_origin]
    """The savepoint this handle controls."""

    def __init__(out self, savepoint: Pointer[Savepoint[Self.conn_origin], Self.savepoint_origin]):
        """Creates a handle.

        Args:
            savepoint: The savepoint to control.
        """
        self.conn = savepoint[].conn
        self._savepoint = savepoint

    def _connection(self) -> Pointer[Connection, MutUntrackedOrigin]:
        """Returns the underlying connection.

        Returns:
            A pointer to the connection.
        """
        return self.conn.unsafe_origin_cast[MutUntrackedOrigin]()

    def savepoint(self, name: Optional[String] = None) raises ZouError -> Savepoint[Self.conn_origin]:
        """Creates a savepoint within this savepoint.

        Args:
            name: The name of the savepoint. If None, a default name is used.

        Returns:
            A new `Savepoint` instance.

        Raises:
            ZouError: If the underlying Postgres call fails.
        """
        return _nested_savepoint(self.conn, name)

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

    def pipeline(mut self) raises ZouError -> Pipeline[origin_of(self, self.conn[])]:
        """Starts sending statements without waiting for their results. See `Connection.pipeline`.

        A statement that fails aborts the transaction, as always.

        Returns:
            The pipeline.

        Raises:
            PostgresError: If the connection is busy.
        """
        return Pipeline(self.conn.unsafe_origin_cast[origin_of(self, self.conn[])]())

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
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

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

    def commit(self) raises PostgresError:
        """Commits the savepoint now, instead of when the block ends.

        Raises:
            PostgresError: If the commit fails, e.g. because a statement failed after the savepoint was made.
        """
        self._savepoint[].commit()

    def rollback(self) raises PostgresError:
        """Rolls back everything done in the savepoint so far.

        The savepoint stays open. Changes made after this are kept if the block ends normally.

        Raises:
            PostgresError: If the rollback fails.
        """
        self._savepoint[].rollback()
