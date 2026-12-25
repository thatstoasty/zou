"""Error handling."""
from std.ffi import c_int
from zou.bind import BindIndexError
from zou.libpq.connection import PQerrorMessage
from zou.libpq.result import PQresultErrorField, PQresultErrorMessage
from zou.libpq.types import (
    PG_DIAG_COLUMN_NAME,
    PG_DIAG_CONSTRAINT_NAME,
    PG_DIAG_CONTEXT,
    PG_DIAG_MESSAGE_DETAIL,
    PG_DIAG_MESSAGE_HINT,
    PG_DIAG_MESSAGE_PRIMARY,
    PG_DIAG_SCHEMA_NAME,
    PG_DIAG_SEVERITY,
    PG_DIAG_SEVERITY_NONLOCALIZED,
    PG_DIAG_SOURCE_FUNCTION,
    PG_DIAG_SQLSTATE,
    PG_DIAG_STATEMENT_POSITION,
    PG_DIAG_TABLE_NAME,
    PGconn,
    PGresult,
)
from zou.params import InvalidParameterCountError
from zou.placeholder import ParsedSql
from zou.row import InvalidColumnIndexError, InvalidColumnNameError, RowTransformError
from zou.sqlstate import SqlState
from zou.transaction import (
    SavepointClosedUnexpectedlyError,
    TransactionClosedUnexpectedlyError,
    TransactionRolledBackError,
)
from zou.types.from_sql import FromSQLError
from zou.types.to_sql import ToSQLError
from zou.util import _c_string


struct PostgresError(Copyable, Writable):
    """An error reported by the server, or by libpq itself."""

    var message: String
    """The main error message."""
    var code: Optional[SqlState]
    """The SQLSTATE code. None for an error from libpq, e.g. a failed connection."""
    var severity: Optional[String]
    """`ERROR`, `FATAL` or `PANIC`."""
    var detail: Optional[String]
    """More about the problem, e.g. `Key (x)=(1) already exists.`."""
    var hint: Optional[String]
    """A suggestion about what to do."""
    var position: Optional[Int]
    """Where in the statement the error is: a 1-based character position in the SQL sent to the server,
    in which placeholders have been rewritten to `$N`. `SQLInputError.offset` refers to the original SQL."""
    var context: Optional[String]
    """What the server was doing, e.g. which PL/pgSQL function it was running. Not part of the printed error."""
    var schema: Optional[String]
    """The schema the error is about, if any."""
    var table: Optional[String]
    """The table the error is about, if any."""
    var column: Optional[String]
    """The column the error is about, if any."""
    var constraint: Optional[String]
    """The constraint that was violated, if any."""
    var routine: Optional[String]
    """The function in the server's source code that reported the error. It tells apart errors that share a code,
    whatever language the message is in. Not part of the printed error."""

    def __init__(out self, var message: String, code: Optional[SqlState] = None):
        """Creates an error that did not come with an error report from the server.

        Args:
            message: The error message.
            code: The SQLSTATE code that fits, if any.
        """
        self.message = message^
        self.code = code
        self.severity = None
        self.detail = None
        self.hint = None
        self.position = None
        self.context = None
        self.schema = None
        self.table = None
        self.column = None
        self.constraint = None
        self.routine = None

    @staticmethod
    def from_connection(conn: MutPointer[PGconn, _]) -> Self:
        """Reads the error of the connection's most recent operation.

        Args:
            conn: The connection.

        Returns:
            The error.
        """
        return Self(String(_c_string(PQerrorMessage(conn)).strip()))

    @staticmethod
    def from_result(result: ImmPointer[PGresult, _]) -> Self:
        """Reads the error report of a failed command.

        Args:
            result: The command's result.

        Returns:
            The error.
        """

        def field(code: c_int) {imm result} -> Optional[String]:
            if case .some(text) = PQresultErrorField(result, code):
                return String(_c_string(text))
            return None

        var message = field(PG_DIAG_MESSAGE_PRIMARY)
        if not message:
            # libpq generated the error, e.g. because the connection was lost.
            return Self(String(_c_string(PQresultErrorMessage(result)).strip()))

        var error = Self(message.take())
        if case .some(code) = field(PG_DIAG_SQLSTATE):
            error.code = SqlState(code)
        error.severity = field(PG_DIAG_SEVERITY_NONLOCALIZED)
        if not error.severity:
            error.severity = field(PG_DIAG_SEVERITY)
        error.detail = field(PG_DIAG_MESSAGE_DETAIL)
        error.hint = field(PG_DIAG_MESSAGE_HINT)
        if case .some(position) = field(PG_DIAG_STATEMENT_POSITION):
            try:
                error.position = Int(position)
            except:
                pass
        error.context = field(PG_DIAG_CONTEXT)
        error.schema = field(PG_DIAG_SCHEMA_NAME)
        error.table = field(PG_DIAG_TABLE_NAME)
        error.column = field(PG_DIAG_COLUMN_NAME)
        error.constraint = field(PG_DIAG_CONSTRAINT_NAME)
        error.routine = field(PG_DIAG_SOURCE_FUNCTION)
        return error^

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error, e.g. `Postgres Error (23505, unique_violation): duplicate key ...`.

        Args:
            writer: The writer to write to.
        """
        writer.write("Postgres Error")
        if self.code:
            var code = self.code.value()
            writer.write(" (", code)
            if case .some(name) = code.name():
                writer.write(", ", name)
            writer.write(")")
        writer.write(": ", self.message)
        if self.detail:
            writer.write(" DETAIL: ", self.detail.value())
        if self.hint:
            writer.write(" HINT: ", self.hint.value())


@fieldwise_init
struct ExecuteReturnedResultsError(Copyable, Writable):
    """Error when `execute` is called for a statement that returns rows. Use `query` or `one_row` instead."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the statement returned rows: use `query()` or `one_row()` instead of `execute()`")


@fieldwise_init
struct QueryReturnedNoRowsError(Copyable, Writable):
    """Error when a query that was expected to return a row (e.g. `Connection.one_row`) did not return any."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the query returned no rows")


@fieldwise_init
struct QueryReturnedMoreThanOneRowError(Copyable, Writable):
    """Error when a query that was expected to return exactly one row (e.g. `Connection.one_row`) returned more."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the query returned more than one row")


@fieldwise_init
struct MultipleStatementError(Copyable, Writable):
    """Error when the SQL contains multiple statements."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the SQL contains more than one statement")


@fieldwise_init
struct NoStatementError(Copyable, Writable):
    """Error when the SQL contains no statement."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message.

        Args:
            writer: The writer to write to.
        """
        writer.write("the SQL contains no statement")


@fieldwise_init
struct ColumnConversionError(Copyable, Writable):
    """Error when the value of a particular column is requested, but cannot be converted to the requested Mojo type.

    Wraps the `FromSQLError` from the conversion with the column it came from.
    """

    var index: UInt
    """The 0-based index of the column."""
    var name: Optional[String]
    """The name of the column."""
    var error: FromSQLError
    """Why the conversion failed."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the column and the conversion error, e.g. `Column 1 ("name"): ...`.

        Args:
            writer: The writer to write to.
        """
        writer.write("Column ", self.index)
        if self.name:
            writer.write(' ("', self.name.value(), '")')
        writer.write(": ", self.error)


@fieldwise_init
struct SQLInputError(Copyable, Writable):
    """The server rejected a statement at a known place in the SQL.

    Raised instead of a plain `PostgresError` when the server reports where the problem is, e.g. for a
    syntax error or an unknown column.
    """

    var error: PostgresError
    """The underlying error."""
    var msg: String
    """The error message, e.g. `syntax error at or near "SELCT"`."""
    var sql: String
    """The SQL as it was given to zou."""
    var offset: Int
    """Byte offset into `sql` of the token the error refers to."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the message, the offset and the SQL from that point on.

        Args:
            writer: The writer to write to.
        """
        writer.write(self.msg, " at offset ", self.offset)
        if 0 <= self.offset < self.sql.byte_length():
            writer.write(": ", StringSpan(self.sql)[byte = self.offset :])


def _statement_error(var error: PostgresError, parsed: ParsedSql) -> ZouError:
    """Turns an error from running or preparing a statement into the most specific one.

    Args:
        error: The error.
        parsed: The statement that caused it.

    Returns:
        A `PrepareError` if the SQL itself is at fault, otherwise the error unchanged.
    """
    if error.position:
        var offset = parsed.original_offset(error.position.value())
        return PrepareError(SQLInputError(error.copy(), error.message.copy(), parsed.original.copy(), offset))
    # The server reports several statements as a syntax error without a position.
    if parsed.has_text_after_semicolon and error.code and error.code.value() == SqlState.SYNTAX_ERROR:
        return PrepareError(MultipleStatementError())
    return error^


union PrepareError(Copyable, Writable):
    """Why SQL could not be compiled into a statement."""

    case postgres(PostgresError)
    """The server rejected the SQL without saying where."""

    case sql_input(SQLInputError)
    """The server rejected the SQL at a known offset, e.g. a syntax error or unknown column."""

    case multiple_statements(MultipleStatementError)
    """The SQL contains more than one statement."""

    case no_statement(NoStatementError)
    """The SQL is empty or only a comment."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .postgres(e):
                e.write_to(writer)
            case .sql_input(e):
                e.write_to(writer)
            case .multiple_statements(e):
                e.write_to(writer)
            case .no_statement(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: PostgresError):
        """Wraps a `PostgresError`.

        Args:
            error: The error to wrap.
        """
        self = Self.postgres(error^)

    @implicit
    def __init__(out self, var error: SQLInputError):
        """Wraps a `SQLInputError`.

        Args:
            error: The error to wrap.
        """
        self = Self.sql_input(error^)

    @implicit
    def __init__(out self, var error: MultipleStatementError):
        """Wraps a `MultipleStatementError`.

        Args:
            error: The error to wrap.
        """
        self = Self.multiple_statements(error^)

    @implicit
    def __init__(out self, var error: NoStatementError):
        """Wraps a `NoStatementError`.

        Args:
            error: The error to wrap.
        """
        self = Self.no_statement(error^)

    def postgres_error(self) -> Optional[PostgresError]:
        """Returns the Postgres error behind this one, wherever it is nested.

        Returns:
            The `PostgresError`, or None for an error zou detected itself.
        """
        match self:
            case .postgres(e):
                return e.copy()
            case .sql_input(e):
                return e.error.copy()
            case _:
                return None


union BindError(Copyable, Writable):
    """Why parameters could not be bound to a statement."""

    case parameter_count(InvalidParameterCountError)
    """The number of parameters given does not match the number the statement expects."""

    case index(BindIndexError)
    """A parameter index or name is not present in the statement."""

    case to_sql(ToSQLError)
    """A parameter value could not be converted to a Postgres value."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .parameter_count(e):
                e.write_to(writer)
            case .index(e):
                e.write_to(writer)
            case .to_sql(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: InvalidParameterCountError):
        """Wraps a `InvalidParameterCountError`.

        Args:
            error: The error to wrap.
        """
        self = Self.parameter_count(error^)

    @implicit
    def __init__(out self, var error: BindIndexError):
        """Wraps a `BindIndexError`.

        Args:
            error: The error to wrap.
        """
        self = Self.index(error^)

    @implicit
    def __init__(out self, var error: ToSQLError):
        """Wraps a `ToSQLError`.

        Args:
            error: The error to wrap.
        """
        self = Self.to_sql(error^)


union ColumnError(Copyable, Writable):
    """Why a result column could not be read."""

    case invalid_index(InvalidColumnIndexError)
    """The column index is out of range for the result."""

    case invalid_name(InvalidColumnNameError)
    """No column of the result has the requested name."""

    case conversion(ColumnConversionError)
    """The column value cannot be converted to the requested Mojo type."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .invalid_index(e):
                e.write_to(writer)
            case .invalid_name(e):
                e.write_to(writer)
            case .conversion(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: InvalidColumnIndexError):
        """Wraps a `InvalidColumnIndexError`.

        Args:
            error: The error to wrap.
        """
        self = Self.invalid_index(error^)

    @implicit
    def __init__(out self, var error: InvalidColumnNameError):
        """Wraps a `InvalidColumnNameError`.

        Args:
            error: The error to wrap.
        """
        self = Self.invalid_name(error^)

    @implicit
    def __init__(out self, var error: ColumnConversionError):
        """Wraps a `ColumnConversionError`.

        Args:
            error: The error to wrap.
        """
        self = Self.conversion(error^)


union QueryError(Copyable, Writable):
    """A query returned a different result than the method expects."""

    case no_rows(QueryReturnedNoRowsError)
    """A query expected to return a row returned none."""

    case more_than_one_row(QueryReturnedMoreThanOneRowError)
    """A query expected to return exactly one row returned more."""

    case execute_returned_results(ExecuteReturnedResultsError)
    """`execute` was used for a statement that returns rows."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .no_rows(e):
                e.write_to(writer)
            case .more_than_one_row(e):
                e.write_to(writer)
            case .execute_returned_results(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: QueryReturnedNoRowsError):
        """Wraps a `QueryReturnedNoRowsError`.

        Args:
            error: The error to wrap.
        """
        self = Self.no_rows(error^)

    @implicit
    def __init__(out self, var error: QueryReturnedMoreThanOneRowError):
        """Wraps a `QueryReturnedMoreThanOneRowError`.

        Args:
            error: The error to wrap.
        """
        self = Self.more_than_one_row(error^)

    @implicit
    def __init__(out self, var error: ExecuteReturnedResultsError):
        """Wraps a `ExecuteReturnedResultsError`.

        Args:
            error: The error to wrap.
        """
        self = Self.execute_returned_results(error^)


union TransactionError(Copyable, Writable):
    """A transaction or savepoint did not end the way it was meant to."""

    case transaction_closed(TransactionClosedUnexpectedlyError)
    """A `Transaction` with the `PANIC` drop behavior was finished without being committed or rolled back."""

    case savepoint_closed(SavepointClosedUnexpectedlyError)
    """A `Savepoint` with the `PANIC` drop behavior was finished without being committed or rolled back."""

    case rolled_back(TransactionRolledBackError)
    """`commit` was called after a statement in the transaction had failed, so the server rolled it back."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .transaction_closed(e):
                e.write_to(writer)
            case .savepoint_closed(e):
                e.write_to(writer)
            case .rolled_back(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: TransactionClosedUnexpectedlyError):
        """Wraps a `TransactionClosedUnexpectedlyError`.

        Args:
            error: The error to wrap.
        """
        self = Self.transaction_closed(error^)

    @implicit
    def __init__(out self, var error: SavepointClosedUnexpectedlyError):
        """Wraps a `SavepointClosedUnexpectedlyError`.

        Args:
            error: The error to wrap.
        """
        self = Self.savepoint_closed(error^)

    @implicit
    def __init__(out self, var error: TransactionRolledBackError):
        """Wraps a `TransactionRolledBackError`.

        Args:
            error: The error to wrap.
        """
        self = Self.rolled_back(error^)


union ZouError(Copyable, Writable):
    """Every error the `zou` API can raise.

    The cases group errors by what failed, and the groups are smaller unions you can match on
    directly: `case .column(.invalid_index(e)):`. Methods that can only fail one way raise the
    group itself, e.g. `Row.get` raises `ColumnError`. Every error type converts to `ZouError`
    implicitly, so a function that raises `ZouError` can raise or propagate any of them.

    To check for a particular Postgres failure wherever it happened, use `postgres_error()` or
    `code()`: `if e.code() == SqlState.UNIQUE_VIOLATION:`.
    """

    case postgres(PostgresError)
    """An error from the server or libpq."""

    case prepare(PrepareError)
    """SQL could not be compiled into a statement."""

    case bind(BindError)
    """Parameters could not be bound to a statement."""

    case column(ColumnError)
    """A result column could not be read."""

    case query(QueryError)
    """A query returned a different result than the method expects."""

    case transform(RowTransformError)
    """A row transform function raised."""

    case transaction(TransactionError)
    """A transaction or savepoint did not end the way it was meant to."""

    case from_sql(FromSQLError)
    """A Postgres value could not be converted to the requested Mojo type."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .postgres(e):
                e.write_to(writer)
            case .prepare(e):
                e.write_to(writer)
            case .bind(e):
                e.write_to(writer)
            case .column(e):
                e.write_to(writer)
            case .query(e):
                e.write_to(writer)
            case .transform(e):
                e.write_to(writer)
            case .transaction(e):
                e.write_to(writer)
            case .from_sql(e):
                e.write_to(writer)

    @implicit
    def __init__(out self, var error: PostgresError):
        """Wraps a `PostgresError`.

        Args:
            error: The error to wrap.
        """
        self = Self.postgres(error^)

    @implicit
    def __init__(out self, var error: PrepareError):
        """Wraps a `PrepareError`.

        Args:
            error: The error to wrap.
        """
        self = Self.prepare(error^)

    @implicit
    def __init__(out self, var error: BindError):
        """Wraps a `BindError`.

        Args:
            error: The error to wrap.
        """
        self = Self.bind(error^)

    @implicit
    def __init__(out self, var error: ColumnError):
        """Wraps a `ColumnError`.

        Args:
            error: The error to wrap.
        """
        self = Self.column(error^)

    @implicit
    def __init__(out self, var error: QueryError):
        """Wraps a `QueryError`.

        Args:
            error: The error to wrap.
        """
        self = Self.query(error^)

    @implicit
    def __init__(out self, var error: RowTransformError):
        """Wraps a `RowTransformError`.

        Args:
            error: The error to wrap.
        """
        self = Self.transform(error^)

    @implicit
    def __init__(out self, var error: TransactionError):
        """Wraps a `TransactionError`.

        Args:
            error: The error to wrap.
        """
        self = Self.transaction(error^)

    @implicit
    def __init__(out self, var error: FromSQLError):
        """Wraps a `FromSQLError`.

        Args:
            error: The error to wrap.
        """
        self = Self.from_sql(error^)

    @implicit
    def __init__(out self, var error: SQLInputError):
        """Wraps a `SQLInputError` in its `PrepareError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.prepare(PrepareError(error^))

    @implicit
    def __init__(out self, var error: MultipleStatementError):
        """Wraps a `MultipleStatementError` in its `PrepareError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.prepare(PrepareError(error^))

    @implicit
    def __init__(out self, var error: NoStatementError):
        """Wraps a `NoStatementError` in its `PrepareError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.prepare(PrepareError(error^))

    @implicit
    def __init__(out self, var error: InvalidParameterCountError):
        """Wraps a `InvalidParameterCountError` in its `BindError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.bind(BindError(error^))

    @implicit
    def __init__(out self, var error: BindIndexError):
        """Wraps a `BindIndexError` in its `BindError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.bind(BindError(error^))

    @implicit
    def __init__(out self, var error: ToSQLError):
        """Wraps a `ToSQLError` in its `BindError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.bind(BindError(error^))

    @implicit
    def __init__(out self, var error: InvalidColumnIndexError):
        """Wraps a `InvalidColumnIndexError` in its `ColumnError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.column(ColumnError(error^))

    @implicit
    def __init__(out self, var error: InvalidColumnNameError):
        """Wraps a `InvalidColumnNameError` in its `ColumnError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.column(ColumnError(error^))

    @implicit
    def __init__(out self, var error: ColumnConversionError):
        """Wraps a `ColumnConversionError` in its `ColumnError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.column(ColumnError(error^))

    @implicit
    def __init__(out self, var error: QueryReturnedNoRowsError):
        """Wraps a `QueryReturnedNoRowsError` in its `QueryError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.query(QueryError(error^))

    @implicit
    def __init__(out self, var error: QueryReturnedMoreThanOneRowError):
        """Wraps a `QueryReturnedMoreThanOneRowError` in its `QueryError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.query(QueryError(error^))

    @implicit
    def __init__(out self, var error: ExecuteReturnedResultsError):
        """Wraps a `ExecuteReturnedResultsError` in its `QueryError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.query(QueryError(error^))

    @implicit
    def __init__(out self, var error: TransactionClosedUnexpectedlyError):
        """Wraps a `TransactionClosedUnexpectedlyError` in its `TransactionError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.transaction(TransactionError(error^))

    @implicit
    def __init__(out self, var error: SavepointClosedUnexpectedlyError):
        """Wraps a `SavepointClosedUnexpectedlyError` in its `TransactionError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.transaction(TransactionError(error^))

    @implicit
    def __init__(out self, var error: TransactionRolledBackError):
        """Wraps a `TransactionRolledBackError` in its `TransactionError` group.

        Args:
            error: The error to wrap.
        """
        self = Self.transaction(TransactionError(error^))

    def postgres_error(self) -> Optional[PostgresError]:
        """Returns the Postgres error behind this one, wherever it is nested.

        Returns:
            The `PostgresError`, or None for an error zou detected itself.
        """
        match self:
            case .postgres(e):
                return e.copy()
            case .prepare(e):
                return e.postgres_error()
            case _:
                return None

    def code(self) -> Optional[SqlState]:
        """Returns the SQLSTATE code behind this error, wherever it is nested.

        Returns:
            The code, or None for an error that did not come from the server.
        """
        var error = self.postgres_error()
        if not error:
            return None
        return error.value().code
