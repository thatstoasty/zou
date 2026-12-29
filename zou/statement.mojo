"""SQL statement wrapper."""
from zou.bind import BindIndexError
from zou.column import ColumnSource
from zou.connection import Connection
from zou.enums import DataType
from zou.error import (
    BindError,
    ExecuteReturnedResultsError,
    PostgresError,
    QueryReturnedMoreThanOneRowError,
    QueryReturnedNoRowsError,
    ZouError,
    _statement_error,
)
from zou.inner_connection import Parameter
from zou.libpq.types import Oid
from zou.params import List, Params
from zou.raw_statement import RawStatement
from zou.result import Column, RawResult
from zou.row import (
    InvalidColumnIndexError,
    InvalidColumnNameError,
    MappedRows,
    Row,
    Rows,
    RowTransformFn,
    TypedRows,
    _eq_ignore_ascii_case,
)
from zou.sqlstate import SqlState
from zou.stream import DEFAULT_CHUNK_SIZE, RowStream
from zou.types.from_sql import FromSQL
from zou.types.to_sql import ToSQL
from zou.types.value_ref import ValueRef
from zou.util import MoveDestructible


struct Statement[conn: MutOrigin](Movable):
    """A prepared SQL statement that can be executed multiple times with different parameters.

    The statement lives on the server until it is dropped, or for one from `Connection.prepare_cached()`,
    until it leaves the connection's cache.

    Parameters:
        conn: The origin of the connection that created this statement, used for lifetime management.
    """

    var connection: Pointer[Connection, Self.conn]
    """A pointer to the connection that created this statement."""
    var stmt: RawStatement
    """The raw statement."""
    var cache_key: Optional[String]
    """The key this statement is cached under, if it came from `Connection.prepare_cached()`.

    When set, dropping the statement returns it to the connection's statement cache
    instead of closing it.
    """

    def __init__(
        out self,
        connection: Pointer[Connection, Self.conn],
        var stmt: RawStatement,
        var cache_key: Optional[String] = None,
    ):
        """Initializes a new Statement with the given connection and raw statement.

        Args:
            connection: A pointer to the connection.
            stmt: The raw statement.
            cache_key: The statement cache key, if the statement came from `Connection.prepare_cached()`.
        """
        self.connection = connection
        self.stmt = stmt^
        self.cache_key = cache_key^

    def __deinit__(deinit self):
        """Closes the statement on the server, or returns it to the connection's statement cache if it
        came from `Connection.prepare_cached()`.

        Errors are ignored. To handle them, call `finalize()` before the statement goes out of scope.
        """
        if self.cache_key:
            # The statement holds a mutable borrow of the connection for its whole lifetime,
            # so writing to the connection's cache through it does not alias any other access.
            self.connection[].cache.put(self.cache_key.take(), self.stmt^, self.connection[].db)
            return
        try:
            self.stmt^.finalize(self.connection[].db)
        except:
            pass

    def discard(deinit self):
        """Closes the statement without returning it to the statement cache.

        For a statement from `Connection.prepare_cached()`, use this when the statement
        will not be needed again, so it does not take up a cache slot. For any other
        statement it is the same as dropping it.
        """
        try:
            self.stmt^.finalize(self.connection[].db)
        except:
            pass

    def finalize(deinit self) raises PostgresError:
        """Closes the statement on the server.

        Raises:
            PostgresError: If the server can't be reached.
        """
        self.stmt^.finalize(self.connection[].db)

    def __repr__(self) -> String:
        """Returns a string representation of the statement for debugging purposes.

        Returns:
            A string representation of the statement.
        """
        return String(t"Statement({self.sql()})")

    def sql(self) -> ref[self.stmt.parsed.original] String:
        """Returns the SQL text the statement was prepared from.

        Returns:
            The SQL as it was given to zou, before placeholders were rewritten.
        """
        return self.stmt.parsed.original

    def _run(mut self) raises ZouError -> RawResult:
        """Runs the statement with the parameters bound to it.

        Returns:
            The result.

        Raises:
            ZouError: If the server reports an error.
        """
        try:
            return self._run_once()
        except e:
            if not self._prepare_again_if_stale(e):
                raise _statement_error(e^, self.stmt.parsed)
        try:
            return self._run_once()
        except e:
            raise _statement_error(e^, self.stmt.parsed)

    def _run_once(mut self) raises PostgresError -> RawResult:
        if self.stmt.name:
            return self.connection[].db.exec_prepared(
                self.stmt.name.copy(), self.stmt.parameters, binary=self.stmt.binary
            )
        return self.connection[].db.exec_params(self.stmt.parsed.sql.copy(), self.stmt.parameters)

    def _prepare_again_if_stale(mut self, error: PostgresError) raises ZouError -> Bool:
        """Called when running the statement failed. Prepares it again if that can help, and it came from the cache.

        A cached statement can have been prepared long ago. A schema change can have changed its columns since, or
        something else, such as `DISCARD ALL`, closed it.

        Args:
            error: Why it failed.

        Returns:
            True if the statement was prepared again. It did not run, so running it now doesn't run it twice.

        Raises:
            ZouError: If the server now rejects the SQL.
        """
        if not self.cache_key or not self.stmt.name or not error.code:
            return False
        var code = error.code.value()
        # Other errors share these codes, and come from statements that did run. A procedure can even have committed.
        var stale = (
            code == SqlState.FEATURE_NOT_SUPPORTED
            and error.routine
            and error.routine.value() == "RevalidateCachedQuery"
        ) or (code == SqlState.INVALID_SQL_STATEMENT_NAME and self.stmt.name in error.message)
        # Inside a transaction, the error has aborted it, and nothing can run until it is rolled back.
        if not stale or not self.connection[].is_autocommit():
            self._forget_if_stale(code)
            return False
        try:
            self.stmt.prepare_again(self.connection[].db)
        except e:
            self.cache_key = None
            raise _statement_error(e^, self.stmt.parsed)
        return True

    def _forget_if_stale(mut self, code: Optional[SqlState]):
        """Keeps the statement out of the cache if running it failed because it is of no more use.

        That happens after a schema change ("cached plan must not change result type") and `DEALLOCATE ALL`.
        Preparing the statement again then helps.
        """
        if code and code.value() in (SqlState.FEATURE_NOT_SUPPORTED, SqlState.INVALID_SQL_STATEMENT_NAME):
            self.cache_key = None

    def _bind[P: AnyType](mut self, params: P) raises BindError:
        comptime assert conforms_to(P, Params), (
            t"`params` must conform to the `Params` trait. {reflect[P].name()} does not implement `Params`. Try a tuple"
            t" or a list of parameters. If it is a closure that transforms rows, pass it by name: `transform=f`."
        )
        params.bind(self)

    def execute[P: AnyType](mut self, params: P = ()) raises ZouError -> Int64:
        """Executes the statement with the given parameters and returns the number of affected rows.

        This method is intended for statements that don't return rows (INSERT, UPDATE, DELETE).
        For SELECT statements, and for anything with a RETURNING clause, use `query()` or `one_row()` instead.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The number of rows that were changed, inserted, or deleted.

        Raises:
            ExecuteReturnedResultsError: If the statement returns rows. A prepared statement is not run in that case.
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        if len(self.stmt.columns) > 0:
            raise ExecuteReturnedResultsError()
        var result = self._run()
        # An unprepared statement's columns are only known now.
        if len(result.columns) > 0:
            raise ExecuteReturnedResultsError()
        self.connection[]._changes = result.affected_rows()
        return self.connection[]._changes

    def _set_parameter(mut self, index: UInt, var parameter: Parameter) raises BindIndexError:
        if index < 1 or index > UInt(len(self.stmt.parameters)):
            raise BindIndexError(
                t"Parameter index {index} is out of range for a statement with {len(self.stmt.parameters)} parameter(s)"
            )
        self.stmt.parameters[Int(index) - 1] = parameter^

    def bind_null(mut self, index: UInt) raises BindError:
        """Binds a NULL value to the specified parameter.

        Args:
            index: The 1-based index of the parameter to bind.

        Raises:
            BindIndexError: If the statement has no such parameter.
        """
        self._set_parameter(index, Parameter())

    def bind_bool(mut self, index: UInt, value: Bool) raises BindError:
        """Binds a boolean value to the specified parameter.

        Args:
            index: The 1-based index of the parameter to bind.
            value: The value to bind.

        Raises:
            BindIndexError: If the statement has no such parameter.
        """
        self._set_parameter(index, Parameter(ValueRef[ImmStaticOrigin].boolean(value)))

    def bind_int64(mut self, index: UInt, value: Int64) raises BindError:
        """Binds a 64-bit integer value to the specified parameter.

        Args:
            index: The 1-based index of the parameter to bind.
            value: The value to bind.

        Raises:
            BindIndexError: If the statement has no such parameter.
        """
        self._set_parameter(index, Parameter(ValueRef[ImmStaticOrigin].integer(value)))

    def bind_double(mut self, index: UInt, value: Float64) raises BindError:
        """Binds a double-precision float value to the specified parameter.

        Args:
            index: The 1-based index of the parameter to bind.
            value: The value to bind.

        Raises:
            BindIndexError: If the statement has no such parameter.
        """
        self._set_parameter(index, Parameter(ValueRef[ImmStaticOrigin].real(value)))

    def bind_text(mut self, index: UInt, value: StringSpan) raises BindError:
        """Binds a value in text form to the specified parameter.

        This works for every type: the server parses the text as whatever type the parameter has.

        Args:
            index: The 1-based index of the parameter to bind.
            value: The value to bind. It is copied.

        Raises:
            BindIndexError: If the statement has no such parameter.
            ToSQLError.nul_byte: If the text contains a NUL byte.
        """
        self._set_parameter(index, Parameter(ValueRef.text(value)))

    def bind_blob(mut self, index: UInt, value: ImmSpan[Byte, _]) raises BindError:
        """Binds bytes to the specified parameter.

        They are sent in Postgres' binary format, which for a `bytea` parameter is just the bytes.

        Args:
            index: The 1-based index of the parameter to bind.
            value: The bytes to bind. They are copied.

        Raises:
            BindIndexError: If the statement has no such parameter.
        """
        self._set_parameter(index, Parameter(ValueRef.blob(value)))

    def bind_parameter[T: AnyType](mut self, parameter: T, index: UInt) raises BindError:
        """Binds a parameter to a specific position in the statement.

        Parameters:
            T: The type of the parameter to bind. Must conform to `ToSQL`.

        Args:
            parameter: The parameter value to bind. Must conform to `ToSQL`.
            index: The 1-based position where to bind the parameter.

        Raises:
            BindIndexError: If the statement has no such parameter.
            ToSQLError: If converting the parameter to a Postgres value fails.
        """
        comptime assert conforms_to(
            T, ToSQL
        ), t"`parameter` must conform to `ToSQL` trait. {reflect[T].name()} does not implement `ToSQL`."
        var output = parameter.to_sql()
        match output:
            case .owned(value):
                self._set_parameter(index, Parameter(value.as_ref()))
            case .borrowed(value):
                self._set_parameter(index, Parameter(value))

    def bind_parameter_count(self) -> Int32:
        """Returns the number of parameters in the statement.

        Returns:
            The highest parameter number the SQL uses, counting names as numbered.
        """
        return Int32(len(self.stmt.parameters))

    def parameter_index(self, name: String) -> Optional[UInt]:
        """Returns the index of the parameter with the specified name.

        Args:
            name: The name of the parameter, including its colon if it was written `:id`.

        Returns:
            The 1-based index of the parameter, or None if there is none with the name.
        """
        return self.stmt.parsed.parameter_index(name)

    def parameter_name(self, index: UInt) -> Optional[String]:
        """Returns the name of a parameter, including the colon of `:name`.

        The reverse of `parameter_index`.

        Args:
            index: The 1-based parameter index.

        Returns:
            The name, or None for a parameter that is only used by number or an index out of range.
        """
        if index < 1 or index > UInt(len(self.stmt.parsed.names)):
            return None
        return self.stmt.parsed.names[Int(index) - 1].copy()

    def clear_bindings(mut self):
        """Sets every parameter back to NULL."""
        self.stmt.clear_bindings()

    def reset(mut self):
        """Does nothing: a statement can always be run again. Kept so code written for slight still compiles."""
        pass

    def query[P: AnyType, //](mut self, params: P = ()) raises ZouError -> Rows:
        """Runs the statement as a query and returns its rows.

        The server's answer is read in full before this returns. An error while running the query is
        therefore raised here, and never while iterating over the rows.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The rows, which don't borrow the statement.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        return Rows(self._run())

    def query[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](mut self, var transform: F, params: P = ()) raises ZouError -> MappedRows[T, F]:
        """Executes the query and returns a mapped iterator that transforms each row.

        This method applies a transformation function to each row returned by the query,
        allowing you to convert database rows into custom types.

        Parameters:
            T: The type that each row will be transformed into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            transform: A function that takes a `Row` and returns a `T`. Pass a closure with captures by name,
                as `transform=f`: otherwise the compiler takes it for `params`.
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            A MappedRows iterator that yields transformed values of type T.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        return Rows(self._run()).map(transform^)

    def query[
        P: AnyType,
        //,
        T: MoveDestructible,
    ](mut self, params: P = ()) raises ZouError -> TypedRows[T]:
        """Executes the query and returns an iterator that converts each row to `T`.

        If `T` implements `FromSQL`, the query must return one column, which is converted to `T`. Otherwise `T` must be
        a struct, and each field is read from the column with the same name, ignoring case. If the columns don't match
        `T`, reading the first row raises a `RowTransformError`.

        ```mojo
        from zou import Connection

        def main() raises:
            var db = Connection.open()
            var stmt = db.prepare("SELECT generate_series(1, 2)")
            for n in stmt.query[Int]():
                print(n)
        ```

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            T: The type to convert each row into: a type that implements `FromSQL`, or a struct whose fields do.

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            A TypedRows iterator that yields values of type `T`.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        return TypedRows[T](Rows(self._run()))

    def _stream(mut self, chunk_size: Int) raises ZouError -> RowStream[origin_of(self, self.connection[])]:
        """Runs the statement with the parameters bound to it, without waiting for all of its rows.

        Args:
            chunk_size: How many rows to hold in memory at a time.

        Returns:
            The rows.

        Raises:
            ZouError: If the server reports an error before the first rows.
        """
        if chunk_size < 1:
            raise PostgresError(
                String(t"chunk_size must be at least 1, not {chunk_size}"), SqlState.INVALID_PARAMETER_VALUE
            )
        try:
            return self._stream_once(chunk_size)
        except e:
            var error = e.postgres_error()
            if not error or not self._prepare_again_if_stale(error.value()):
                raise e^
        return self._stream_once(chunk_size)

    def _stream_once(mut self, chunk_size: Int) raises ZouError -> RowStream[origin_of(self, self.connection[])]:
        try:
            if self.stmt.name:
                self.connection[].db.send_prepared(
                    self.stmt.name.copy(), self.stmt.parameters, chunk_size, binary=self.stmt.binary
                )
            else:
                self.connection[].db.send_params(self.stmt.parsed.sql.copy(), self.stmt.parameters, chunk_size)
        except e:
            raise _statement_error(e^, self.stmt.parsed)
        # The statement outlives its stream, and the connection outlives the statement.
        var stream = RowStream(
            self.connection.unsafe_origin_cast[origin_of(self, self.connection[])](), self.stmt.parsed.copy()
        )
        # Wait for the first rows, so that a mistake in the SQL is raised here.
        stream._fetch()
        return stream^

    def stream[
        P: AnyType, //
    ](mut self, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> RowStream[
        origin_of(self, self.connection[])
    ]:
        """Runs a query and returns its rows while the server is still sending them.

        Unlike `query()`, this holds `chunk_size` rows in memory rather than all of them. The connection is busy
        until the last row has been read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            chunk_size: How many rows to hold in memory at a time. At least 1.

        Returns:
            The rows.

        Raises:
            PostgresError: If the server reports an error before the first rows, or the connection is busy with
                another stream. Later errors are raised while reading.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        return self._stream(chunk_size)

    def stream[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](
        mut self, var transform: F, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE
    ) raises ZouError -> MappedRows[T, F, RowStream[origin_of(self, self.connection[])]]:
        """Runs a query and transforms its rows while the server is still sending them.

        Unlike `query()`, this holds `chunk_size` rows in memory rather than all of them. The connection is busy
        until the last row has been read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            T: The type that each row will be transformed into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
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
        self._bind(params)
        return self._stream(chunk_size).map(transform^)

    def stream[
        P: AnyType,
        //,
        T: MoveDestructible,
    ](mut self, params: P = (), *, chunk_size: Int = DEFAULT_CHUNK_SIZE) raises ZouError -> TypedRows[
        T, RowStream[origin_of(self, self.connection[])]
    ]:
        """Runs a query and converts its rows into `T`s while the server is still sending them.

        `T` is a type that implements `FromSQL`, for a query with one column, or a struct whose fields are read from
        the columns with the same names. See `TypedRows`.

        Unlike `query()`, this holds `chunk_size` rows in memory rather than all of them. The connection is busy
        until the last row has been read. See `RowStream`, also for why to use a `with` block.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            T: The type that each row will be transformed into.

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).
            chunk_size: How many rows to hold in memory at a time. At least 1.

        Returns:
            An iterator that yields converted rows.

        Raises:
            PostgresError: If the server reports an error before the first rows, or the connection is busy with
                another stream. Later errors are raised while reading.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        return self._stream(chunk_size).as_type[T]()

    def exists[P: AnyType](mut self, params: P = ()) raises ZouError -> Bool:
        """Checks if the query returns at least one row.

        This is a convenience method that executes the query and returns True
        if any rows are found, False otherwise. Every row is
        fetched, so add `LIMIT 1` to a query that can return many.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: Parameters to bind to the statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            True if the query returns at least one row, False otherwise.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        self._bind(params)
        var rows = Rows(self._run())
        if rows.next():
            return True
        return False

    def one_row[P: AnyType, //](mut self, params: P = ()) raises ZouError -> Row:
        """Runs the statement as a query that returns exactly one row.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The row, which doesn't borrow the statement.

        Raises:
            QueryReturnedNoRowsError: Query returned no rows.
            QueryReturnedMoreThanOneRowError: Query returned more than one row.
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        var rows = self.query(params)
        guard case .some(row) = rows.next() else:
            raise QueryReturnedNoRowsError()
        if rows.next():
            raise QueryReturnedMoreThanOneRowError()
        return row

    def maybe_one_row[P: AnyType, //](mut self, params: P = ()) raises ZouError -> Optional[Row]:
        """Runs the statement as a query and returns its first row, if there is one.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The row, which doesn't borrow the statement, or None if the query returned no rows.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        var rows = self.query(params)
        return rows.next()

    def one_row[
        T: Movable & Deinitable, F: RowTransformFn[T], P: AnyType, //
    ](mut self, var transform: F, params: P = ()) raises ZouError -> T:
        """Executes a SQL query and returns a single row.

        Parameters:
            T: The type that the single row will be transformed into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            transform: A function (or capturing closure) that takes a `Row` and returns a `T`.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The single row returned by the query.

        Raises:
            QueryReturnedNoRowsError: Query returned no rows.
            QueryReturnedMoreThanOneRowError: Query returned more than one row.
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        var rows = self.query(transform^, params)
        if not rows._advance():
            raise QueryReturnedNoRowsError()
        var row = rows._current()
        if rows._advance():
            raise QueryReturnedMoreThanOneRowError()
        return row^

    def maybe_one_row[
        T: Movable, F: RowTransformFn[T], P: AnyType, //
    ](mut self, var transform: F, params: P = ()) raises ZouError -> Optional[T]:
        """Executes a SQL query and returns a single row, or None if no rows are returned.

        Parameters:
            T: The type that the single row will be transformed into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            transform: A function (or capturing closure) that takes a `Row` and returns a `T`.
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The single row returned by the query, or None if the query returned no rows.

        Raises:
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        var rows = self.query(transform^, params)
        return rows.next()

    def one_column[T: Movable, P: AnyType](mut self, params: P = ()) raises ZouError -> T:
        """Fetches a single column from the first row of the result set.

        This is a convenience method for queries that return a single scalar
        value (e.g., `SELECT count(*) FROM users`), avoiding the need to
        define a transform function.

        Parameters:
            T: The type to retrieve the value as. Must conform to `FromSQL`.
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            params: The parameters to bind to the SQL query. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The value of the first column in the first row of the result set.

        Raises:
            QueryReturnedNoRowsError: Query returned no rows.
            PostgresError: If the server reports an error.
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
        """
        comptime assert conforms_to(
            T, FromSQL
        ), t"`T` must conform to the `FromSQL` trait. {reflect[T].name()} does not implement `FromSQL`."
        self._bind(params)
        var rows = Rows(self._run())
        guard case .some(row) = rows.next() else:
            raise QueryReturnedNoRowsError()
        return row.get[T](0)

    def column_count(self) -> UInt:
        """Returns the number of columns in the result set.

        Returns:
            The number of columns the statement returns; 0 if it does not return rows.
        """
        return UInt(len(self.stmt.columns))

    def _check_column_index(self, idx: UInt) raises InvalidColumnIndexError:
        if idx >= self.column_count():
            raise InvalidColumnIndexError(Int(idx), Int(self.column_count()))

    def column_name(self, idx: UInt) raises InvalidColumnIndexError -> String:
        """Returns the name of the column at the specified index.

        Args:
            idx: The column index (0-based).

        Returns:
            The name of the column.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        self._check_column_index(idx)
        return self.stmt.columns[Int(idx)].name.copy()

    def column_names(self) -> List[String]:
        """Get all the column names in the result set of the prepared statement.

        Returns:
            A list of column names.
        """
        var names = List[String](capacity=len(self.stmt.columns))
        for column in self.stmt.columns:
            names.append(column.name.copy())
        return names^

    def column_index(self, name: StringSpan) raises InvalidColumnNameError -> UInt:
        """Returns the index of the first column with the specified name, ignoring ASCII case.

        Args:
            name: The name of the column.

        Returns:
            The column index (0-based).

        Raises:
            InvalidColumnNameError: If no column with the specified name exists.
        """
        for i in range(len(self.stmt.columns)):
            if _eq_ignore_ascii_case(name.as_bytes(), self.stmt.columns[i].name.as_bytes()):
                return UInt(i)
        raise InvalidColumnNameError(String(name))

    def column_type(self, idx: UInt) raises InvalidColumnIndexError -> DataType:
        """Returns how zou reads the values of a column.

        Args:
            idx: The column index (0-based).

        Returns:
            The kind of value. Any value can also be NULL.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        self._check_column_index(idx)
        return self.stmt.columns[Int(idx)].data_type()

    def column_oid(self, idx: UInt) raises InvalidColumnIndexError -> Oid:
        """Returns the OID of a column's Postgres type, i.e. its row in `pg_type`.

        Args:
            idx: The column index (0-based).

        Returns:
            The OID.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        self._check_column_index(idx)
        return self.stmt.columns[Int(idx)].oid

    def column_decltype(mut self, idx: UInt) raises ZouError -> String:
        """Returns the type of a column as it would be written in SQL, with its modifier, such as `numeric(10,2)`.

        This asks the server.

        Args:
            idx: The column index (0-based).

        Returns:
            The type. Unlike in SQLite, an expression has one too.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
            PostgresError: If the server can't be asked, e.g. because a stream is open.
        """
        self._check_column_index(idx)
        ref column = self.stmt.columns[Int(idx)]
        return self.connection[].one_column[String](
            "SELECT pg_catalog.format_type($1::pg_catalog.oid, $2::pg_catalog.int4)",
            (column.oid, column.type_modifier),
        )

    def column_source(mut self, idx: UInt) raises ZouError -> Optional[ColumnSource]:
        """Returns the schema, table and column a result column is read from.

        This asks the server. The OID and number it knows them by are in `column()`.

        Args:
            idx: The column index (0-based).

        Returns:
            Where the column comes from, or None for an expression such as `count(*)`. For a column of a view, that is
            the view.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
            PostgresError: If the server can't be asked, e.g. because a stream is open.
        """
        self._check_column_index(idx)
        ref column = self.stmt.columns[Int(idx)]
        if column.table_oid == 0:
            return None
        return self.connection[].maybe_one_row(
            """
            SELECT n.nspname, c.relname, a.attname
            FROM pg_catalog.pg_attribute a
            JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
            JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE a.attrelid = $1::pg_catalog.oid AND a.attnum = $2::pg_catalog.int4
            """,
            _to_column_source,
            (column.table_oid, column.table_column),
        )

    def column(self, idx: UInt) raises InvalidColumnIndexError -> Column:
        """Returns what the server said about a column when the statement was prepared.

        Args:
            idx: The column index (0-based).

        Returns:
            The column.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        self._check_column_index(idx)
        return self.stmt.columns[Int(idx)].copy()


def _to_column_source(row: Row) raises -> ColumnSource:
    return ColumnSource(row.get[String](0), row.get[String](1), row.get[String](2))
