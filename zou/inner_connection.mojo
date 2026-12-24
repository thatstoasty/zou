"""Owner of the libpq connection. Not meant for library consumers; use `Connection`."""
from std.ffi import c_char, c_int
from zou.error import PostgresError
from zou.libpq.connection import PQconnectdbParams, PQdb, PQfinish, PQserverVersion, PQstatus, PQtransactionStatus
from zou.libpq.exec import PQclosePrepared, PQdescribePrepared, PQexec, PQexecParams, PQexecPrepared, PQprepare
from zou.libpq.result import PQclear, PQresultStatus
from zou.libpq.types import (
    CONNECTION_OK,
    PGRES_COMMAND_OK,
    PGRES_COPY_BOTH,
    PGRES_COPY_IN,
    PGRES_COPY_OUT,
    PGRES_EMPTY_QUERY,
    PGRES_TUPLES_OK,
    ImmExternalPointer,
    MutExternalPointer,
    Oid,
    PGconn,
    PGresult,
)
from zou.result import RawResult
from zou.sqlstate import SqlState
from zou.util import _c_string


comptime _CStringOrNull = Optional[ImmExternalPointer[c_char]]
comptime _TEXT_FORMAT: c_int = 0
comptime _BINARY_FORMAT: c_int = 1


struct Parameter(Copyable):
    """A bound parameter, in the form it is sent to the server."""

    var data: List[Byte]
    """The value followed by a NUL byte, which text values need."""
    var is_null: Bool
    """Whether the value is a SQL NULL."""
    var is_binary: Bool
    """Whether the value is sent in binary rather than text format."""

    def __init__(out self):
        """Creates a SQL NULL."""
        self.data = [Byte(0)]
        self.is_null = True
        self.is_binary = False

    def __init__(out self, value: ImmSpan[Byte, _], *, is_binary: Bool):
        """Creates a parameter by copying a value.

        Args:
            value: The value. Must not contain a NUL byte unless it is binary.
            is_binary: Whether to send the value in binary format.
        """
        self.data = List[Byte](capacity=len(value) + 1)
        self.data.extend(value)
        self.data.append(0)
        self.is_null = False
        self.is_binary = is_binary


struct _ParameterArrays:
    """The parallel arrays libpq takes parameters as. They point into the parameters they were made from."""

    var values: List[_CStringOrNull]
    var lengths: List[c_int]
    var formats: List[c_int]

    def __init__(out self, parameters: List[Parameter]):
        self.values = List[_CStringOrNull]()
        self.lengths = List[c_int]()
        self.formats = List[c_int]()
        for ref p in parameters:
            if p.is_null:
                self.values.append(None)
            else:
                self.values.append(
                    p.data.unsafe_ptr().unsafe_bitcast[c_char]().unsafe_origin_cast[ImmUntrackedOrigin]()
                )
            self.lengths.append(c_int(len(p.data) - 1))
            self.formats.append(_BINARY_FORMAT if p.is_binary else _TEXT_FORMAT)


struct InnerConnection(not Deinitable else "InnerConnection must be explicitly destroyed. Use close().", Movable):
    """Owns a `PGconn*`."""

    var _ptr: MutExternalPointer[PGconn]
    """The libpq connection."""
    var _statement_counter: Int
    """How many prepared statements have been created. Used to name them."""

    def __init__(out self, var conninfo: String) raises PostgresError:
        """Connects to a server.

        Args:
            conninfo: A connection string or URI.

        Raises:
            PostgresError: If connecting fails.
        """
        var dbname_key = String("dbname")
        var encoding_key = String("client_encoding")
        var encoding = String("UTF8")
        var name_key = String("fallback_application_name")
        var name = String("zou")
        # An entry after `dbname` overrides what the connection string in it says: Mojo strings are UTF-8, so
        # no other encoding would work.
        var keys: List[_CStringOrNull] = [_ptr(dbname_key), _ptr(encoding_key), _ptr(name_key), None]
        var values: List[_CStringOrNull] = [_ptr(conninfo), _ptr(encoding), _ptr(name), None]
        var maybe = PQconnectdbParams(keys.unsafe_ptr(), values.unsafe_ptr(), 1)
        # The arrays hold untracked pointers, so keep the strings alive until here.
        _ = (dbname_key^, encoding_key^, encoding^, name_key^, name^, conninfo^)
        guard case .some(ptr) = maybe else:
            raise PostgresError("out of memory")
        if PQstatus(ptr) != CONNECTION_OK:
            var error = PostgresError.from_connection(ptr)
            PQfinish(ptr)
            raise error^
        self._ptr = ptr
        self._statement_counter = 0

    def close(deinit self):
        """Closes the connection."""
        PQfinish(self._ptr)

    def transaction_status(self) -> c_int:
        """Returns the transaction status.

        Returns:
            A `PQTRANS_*` code.
        """
        return PQtransactionStatus(self._ptr)

    def server_version(self) -> Int:
        """Returns the server's version.

        Returns:
            The version, e.g. `180004` for 18.4.
        """
        return Int(PQserverVersion(self._ptr))

    def db_name(self) -> String:
        """Returns the name of the database.

        Returns:
            The name.
        """
        return String(_c_string(PQdb(self._ptr).value())) if PQdb(self._ptr) else String()

    def next_statement_name(mut self) -> String:
        """Returns a name for a new prepared statement that this connection has not used yet.

        Returns:
            The name.
        """
        self._statement_counter += 1
        return String("zou_", self._statement_counter)

    def exec(mut self, var sql: String) raises PostgresError -> RawResult:
        """Runs one or more statements without parameters.

        Args:
            sql: The SQL.

        Returns:
            The result of the last statement.

        Raises:
            PostgresError: If a statement fails.
        """
        _check_no_nul(sql)
        return self._result(PQexec(self._ptr, sql.as_c_string_span().ptr()))

    def exec_params(mut self, var sql: String, parameters: List[Parameter]) raises PostgresError -> RawResult:
        """Runs a single statement without preparing it first.

        Args:
            sql: The SQL, with `$N` placeholders.
            parameters: The parameters.

        Returns:
            The result.

        Raises:
            PostgresError: If the statement fails.
        """
        _check_no_nul(sql)
        var arrays = _ParameterArrays(parameters)
        return self._result(
            PQexecParams(
                self._ptr,
                sql.as_c_string_span().ptr(),
                c_int(len(parameters)),
                Optional[ImmExternalPointer[Oid]](None),
                arrays.values.unsafe_ptr(),
                arrays.lengths.unsafe_ptr(),
                arrays.formats.unsafe_ptr(),
                _TEXT_FORMAT,
            )
        )

    def prepare(mut self, var name: String, var sql: String) raises PostgresError -> RawResult:
        """Creates a prepared statement.

        Args:
            name: The name for the statement.
            sql: The SQL, with `$N` placeholders.

        Returns:
            A result without rows whose columns are those the statement will return.

        Raises:
            PostgresError: If the SQL is rejected.
        """
        _check_no_nul(sql)
        _ = self._result(
            PQprepare(
                self._ptr,
                name.as_c_string_span().ptr(),
                sql.as_c_string_span().ptr(),
                0,
                Optional[ImmExternalPointer[Oid]](None),
            )
        )
        return self._result(PQdescribePrepared(self._ptr, name.as_c_string_span().ptr()))

    def exec_prepared(mut self, var name: String, parameters: List[Parameter]) raises PostgresError -> RawResult:
        """Runs a prepared statement.

        Args:
            name: The statement's name.
            parameters: The parameters.

        Returns:
            The result.

        Raises:
            PostgresError: If the statement fails.
        """
        var arrays = _ParameterArrays(parameters)
        return self._result(
            PQexecPrepared(
                self._ptr,
                name.as_c_string_span().ptr(),
                c_int(len(parameters)),
                arrays.values.unsafe_ptr(),
                arrays.lengths.unsafe_ptr(),
                arrays.formats.unsafe_ptr(),
                _TEXT_FORMAT,
            )
        )

    def _result(self, maybe: Optional[MutExternalPointer[PGresult]]) raises PostgresError -> RawResult:
        """Takes ownership of what a command returned.

        Args:
            maybe: The result, or None if the command could not be sent.

        Returns:
            The result, if the command succeeded.

        Raises:
            PostgresError: If it failed.
        """
        guard case .some(ptr) = maybe else:
            raise PostgresError.from_connection(self._ptr)
        var status = PQresultStatus(ptr)
        if status == PGRES_COMMAND_OK or status == PGRES_TUPLES_OK or status == PGRES_EMPTY_QUERY:
            return RawResult(ptr)
        if status == PGRES_COPY_IN or status == PGRES_COPY_OUT or status == PGRES_COPY_BOTH:
            PQclear(ptr)
            # The next command makes libpq end the COPY, so run an empty one to get the connection back.
            var empty = String()
            if case .some(drained) = PQexec(self._ptr, empty.as_c_string_span().ptr()):
                PQclear(drained)
            raise PostgresError(
                "zou does not support COPY FROM STDIN or COPY TO STDOUT yet", SqlState.FEATURE_NOT_SUPPORTED
            )
        var error = PostgresError.from_result(ptr)
        PQclear(ptr)
        raise error^


def _close_prepared(conn: MutExternalPointer[PGconn], var name: String) raises PostgresError:
    """Closes a prepared statement on the server.

    Args:
        conn: The connection.
        name: The statement's name.

    Raises:
        PostgresError: If the server can't be reached.
    """
    guard case .some(ptr) = PQclosePrepared(conn, name.as_c_string_span().ptr()) else:
        raise PostgresError.from_connection(conn)
    if PQresultStatus(ptr) != PGRES_COMMAND_OK:
        var error = PostgresError.from_result(ptr)
        PQclear(ptr)
        raise error^
    PQclear(ptr)


def _check_no_nul(sql: String) raises PostgresError:
    # C would see the SQL end at the NUL and run only the part before it.
    if Byte(0) in sql.as_bytes():
        raise PostgresError("the SQL contains a NUL byte", SqlState.SYNTAX_ERROR)


def _ptr(mut s: String) -> _CStringOrNull:
    return s.as_c_string_span().ptr().unsafe_origin_cast[ImmUntrackedOrigin]()
