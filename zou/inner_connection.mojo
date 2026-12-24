"""Owner of the libpq connection. Not meant for library consumers; use `Connection`."""
from std.ffi import c_char, c_int
from zou.enums import DataType
from zou.error import PostgresError
from zou.libpq.connection import (
    PQconnectdbParams,
    PQdb,
    PQfinish,
    PQserverVersion,
    PQsetNoticeReceiver,
    PQstatus,
    PQtransactionStatus,
)
from zou.libpq.exec import (
    PQclosePrepared,
    PQdescribePrepared,
    PQexec,
    PQexecParams,
    PQexecPrepared,
    PQgetCopyData,
    PQgetResult,
    PQprepare,
    PQputCopyData,
    PQputCopyEnd,
    PQsendQueryParams,
    PQsendQueryPrepared,
    PQsetChunkedRowsMode,
)
from zou.libpq.result import PQbinaryTuples, PQclear, PQfreemem, PQnfields, PQresultStatus
from zou.libpq.types import (
    CONNECTION_OK,
    PGRES_COMMAND_OK,
    PGRES_COPY_BOTH,
    PGRES_COPY_IN,
    PGRES_COPY_OUT,
    PGRES_EMPTY_QUERY,
    PGRES_TUPLES_CHUNK,
    PGRES_TUPLES_OK,
    PQTRANS_ACTIVE,
    ImmExternalPointer,
    MutExternalPointer,
    Oid,
    PGconn,
    PGresult,
)
from zou.notice import NoticeHandler
from zou.result import RawResult
from zou.sqlstate import SqlState
from zou.types.encode import _append_value
from zou.types.to_sql import ToSQLError
from zou.types.value_ref import ValueRef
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

    def __init__(out self, value: ValueRef) raises ToSQLError:
        """Creates a parameter by copying a value.

        Args:
            value: The value.

        Raises:
            ToSQLError.nul_byte: If a text contains a NUL byte.
        """
        self.data = List[Byte]()
        _append_value(value, self.data)
        self.data.append(0)
        self.is_null = value.data_type() == DataType.null
        # For `bytea`, the binary format is just the bytes.
        self.is_binary = value.data_type() == DataType.blob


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


@fieldwise_init
struct CopyFormat(ImplicitlyCopyable):
    """What the server says about a COPY when it starts."""

    var column_count: Int
    """The number of columns."""
    var is_binary: Bool
    """Whether the data is in the binary format, rather than text or CSV."""


struct InnerConnection(not Deinitable else "InnerConnection must be explicitly destroyed. Use close().", Movable):
    """Owns a `PGconn*`."""

    var _ptr: MutExternalPointer[PGconn]
    """The libpq connection."""
    var _statement_counter: Int
    """How many prepared statements have been created. Used to name them."""
    var _pending_close: List[String]
    """Names of prepared statements that were dropped while the connection was busy, to be closed afterwards."""
    var interruptions: Int
    """How often `interrupt()` has cut a command short. A stream compares it to notice that its rows are gone."""

    var _notice_handler: Optional[NoticeHandler]
    """The user's notice handler, if there is one. libpq has a pointer into it."""
    var _default_receiver: Optional[MutExternalPointer[NoneType]]
    """libpq's own notice receiver, which prints to stderr."""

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
        self._pending_close = List[String]()
        self.interruptions = 0
        self._notice_handler = None
        self._default_receiver = PQsetNoticeReceiver(ptr, None, None)

    def close(deinit self):
        """Closes the connection."""
        PQfinish(self._ptr)
        # Only now is libpq done with it. A result that outlives the connection still has a pointer to it, but only
        # uses it to complain about row and column numbers that are out of range, which zou checks first.
        _ = self._notice_handler^

    def set_notice_handler(mut self, var handler: Optional[NoticeHandler]):
        """Replaces the function that receives notices.

        Args:
            handler: The handler, or None to print them to stderr.
        """
        if handler:
            _ = PQsetNoticeReceiver(self._ptr, handler.value()._receiver, handler.value()._handler)
        else:
            _ = PQsetNoticeReceiver(self._ptr, self._default_receiver, None)
        # Destroys the previous one, which libpq no longer refers to.
        self._notice_handler = handler^

    def transaction_status(self) -> c_int:
        """Returns the transaction status.

        Returns:
            A `PQTRANS_*` code.
        """
        return PQtransactionStatus(self._ptr)

    def is_busy(self) -> Bool:
        """Returns whether the results of a command have not all been read yet.

        Returns:
            True while a stream or COPY is open.
        """
        return self.transaction_status() == PQTRANS_ACTIVE

    def check_idle(self) raises PostgresError:
        """Must be called before sending anything: libpq would silently throw away the rows still to be read.

        Raises:
            PostgresError: If the connection is busy.
        """
        if self.is_busy():
            raise PostgresError(
                (
                    "the connection is busy: a stream or COPY on it has not ended. Finish it first, or use another"
                    " connection"
                ),
                SqlState.OBJECT_IN_USE,
            )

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
        self.check_idle()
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
        self.check_idle()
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
        self.check_idle()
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
        self.check_idle()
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

    def close_prepared(mut self, var name: String) raises PostgresError:
        """Closes a prepared statement on the server, or arranges for it if the connection is busy.

        Args:
            name: The statement's name.

        Raises:
            PostgresError: If the server can't be reached.
        """
        if self.is_busy():
            # Closing it now would discard the rows still to be read.
            self._pending_close.append(name^)
            return
        _ = self._result(PQclosePrepared(self._ptr, name.as_c_string_span().ptr()))

    def send_params(mut self, var sql: String, parameters: List[Parameter], chunk_size: Int) raises PostgresError:
        """Sends a single statement without preparing it first. Read its results with `next_result()`.

        Args:
            sql: The SQL, with `$N` placeholders.
            parameters: The parameters.
            chunk_size: The maximum number of rows per result.

        Raises:
            PostgresError: If the statement can't be sent.
        """
        self.check_idle()
        _check_no_nul(sql)
        var arrays = _ParameterArrays(parameters)
        var sent = PQsendQueryParams(
            self._ptr,
            sql.as_c_string_span().ptr(),
            c_int(len(parameters)),
            Optional[ImmExternalPointer[Oid]](None),
            arrays.values.unsafe_ptr(),
            arrays.lengths.unsafe_ptr(),
            arrays.formats.unsafe_ptr(),
            _TEXT_FORMAT,
        )
        self._start_chunks(sent, chunk_size)

    def send_prepared(mut self, var name: String, parameters: List[Parameter], chunk_size: Int) raises PostgresError:
        """Runs a prepared statement without waiting for its result. Read its results with `next_result()`.

        Args:
            name: The statement's name.
            parameters: The parameters.
            chunk_size: The maximum number of rows per result.

        Raises:
            PostgresError: If the statement can't be sent.
        """
        self.check_idle()
        var arrays = _ParameterArrays(parameters)
        var sent = PQsendQueryPrepared(
            self._ptr,
            name.as_c_string_span().ptr(),
            c_int(len(parameters)),
            arrays.values.unsafe_ptr(),
            arrays.lengths.unsafe_ptr(),
            arrays.formats.unsafe_ptr(),
            _TEXT_FORMAT,
        )
        self._start_chunks(sent, chunk_size)

    def _start_chunks(self, sent: c_int, chunk_size: Int) raises PostgresError:
        if sent == 0:
            raise PostgresError.from_connection(self._ptr)
        # If this failed, all rows would arrive as one result, which is read correctly too.
        _ = PQsetChunkedRowsMode(self._ptr, c_int(min(chunk_size, Int(c_int.max))))

    def next_result(mut self) raises PostgresError -> Optional[RawResult]:
        """Waits for the next result of a command that was sent.

        Returns:
            The result, or None once the command is done and the connection is idle again.

        Raises:
            PostgresError: If the command failed. The connection is idle again.
        """
        var maybe = PQgetResult(self._ptr)
        if not maybe:
            self._close_pending()
            return None
        try:
            return self._result(maybe)
        except e:
            self.discard_results()
            raise e^

    def end_results(mut self) raises PostgresError:
        """Reads and discards the remaining results of a command that was sent, leaving the connection idle.

        Raises:
            PostgresError: If the command failed.
        """
        while self.next_result():
            pass

    def discard_results(mut self):
        """Like `end_results()`, but ignores errors. A COPY to the server is aborted, one from it read to its end."""
        while case .some(ptr) = PQgetResult(self._ptr):
            var status = PQresultStatus(ptr)
            PQclear(ptr)
            # libpq keeps returning a COPY status until the COPY has been ended.
            if status == PGRES_COPY_IN or status == PGRES_COPY_BOTH:
                var reason = String("the COPY was abandoned")
                if PQputCopyEnd(self._ptr, _ptr(reason)) != 1:
                    break
            if status == PGRES_COPY_OUT or status == PGRES_COPY_BOTH:
                if self._skip_copy_data() != -1:
                    break
        self._close_pending()

    def _skip_copy_data(self) -> c_int:
        """Reads and discards the data of a COPY from the server.

        Returns:
            -1 if everything was read, -2 on error.
        """
        while True:
            var buffer = Optional[MutExternalPointer[Byte]](None)
            var length = PQgetCopyData(self._ptr, Pointer(to=buffer), 0)
            if case .some(data) = buffer:
                PQfreemem(data)
            if length < 0:
                return length

    def start_copy(mut self, var sql: String, *, to_server: Bool) raises PostgresError -> CopyFormat:
        """Starts a COPY. Any other statement is run, but then raises an error.

        Args:
            sql: The COPY statement.
            to_server: Whether it must be `FROM STDIN` rather than `TO STDOUT`.

        Returns:
            The format of the data.

        Raises:
            PostgresError: If the statement fails, or is not such a COPY.
        """
        self.check_idle()
        _check_no_nul(sql)
        # Unlike `PQexec`, this makes the server reject several statements.
        var arrays = _ParameterArrays([])
        var maybe = PQexecParams(
            self._ptr,
            sql.as_c_string_span().ptr(),
            0,
            Optional[ImmExternalPointer[Oid]](None),
            arrays.values.unsafe_ptr(),
            arrays.lengths.unsafe_ptr(),
            arrays.formats.unsafe_ptr(),
            _TEXT_FORMAT,
        )
        if case .some(ptr) = maybe:
            if PQresultStatus(ptr) == (PGRES_COPY_IN if to_server else PGRES_COPY_OUT):
                var format = CopyFormat(Int(PQnfields(ptr)), PQbinaryTuples(ptr) != 0)
                PQclear(ptr)
                return format
        _ = self._result(maybe)
        raise PostgresError(
            String(
                "the statement ran on the server, but it is not a COPY ",
                "FROM STDIN" if to_server else "TO STDOUT",
            ),
            SqlState.INVALID_PARAMETER_VALUE,
        )

    def put_copy_data(mut self, data: ImmSpan[Byte, _]) raises PostgresError:
        """Sends data during a COPY to the server.

        Args:
            data: The data.

        Raises:
            PostgresError: If the connection is lost.
        """
        comptime MAX_PIECE = 1 << 30  # libpq takes the length as a C int.
        var start = 0
        while start < len(data):
            var end = min(start + MAX_PIECE, len(data))
            if PQputCopyData(self._ptr, data[start:end].unsafe_ptr(), c_int(end - start)) != 1:
                raise PostgresError.from_connection(self._ptr)
            start = end

    def end_copy_in(mut self, var abort_reason: Optional[String] = None) raises PostgresError -> Int64:
        """Ends a COPY to the server, leaving the connection idle.

        Args:
            abort_reason: Why to throw the data away, or None to keep it.

        Returns:
            The number of rows loaded.

        Raises:
            PostgresError: If the server rejects the data, or `abort_reason` was given.
        """
        var message: _CStringOrNull = None
        if abort_reason:
            message = _ptr(abort_reason.value())
        var sent = PQputCopyEnd(self._ptr, message)
        _ = abort_reason^  # `message` points into it.
        if sent != 1:
            var error = PostgresError.from_connection(self._ptr)
            self.discard_results()
            raise error^
        return self._copy_result()

    def get_copy_data(mut self) raises PostgresError -> Optional[List[Byte]]:
        """Waits for the next piece of data of a COPY from the server.

        Returns:
            The data, or None at the end. `end_copy_out()` must follow then.

        Raises:
            PostgresError: If the connection is lost.
        """
        var buffer = Optional[MutExternalPointer[Byte]](None)
        var length = PQgetCopyData(self._ptr, Pointer(to=buffer), 0)
        if case .some(data) = buffer:
            var bytes = List[Byte](Span(unsafe_ptr=data, length=Int(length)))
            PQfreemem(data)
            return bytes^
        if length == -1:
            return None
        var error = PostgresError.from_connection(self._ptr)
        self.discard_results()
        raise error^

    def end_copy_out(mut self, *, at_end: Bool) raises PostgresError -> Int64:
        """Reads a COPY from the server to its end, leaving the connection idle.

        Args:
            at_end: Whether `get_copy_data()` has returned None.

        Returns:
            The number of rows copied.

        Raises:
            PostgresError: If the COPY failed.
        """
        if not at_end and self._skip_copy_data() != -1:
            var error = PostgresError.from_connection(self._ptr)
            self.discard_results()
            raise error^
        return self._copy_result()

    def _copy_result(mut self) raises PostgresError -> Int64:
        var rows = Int64(0)
        while True:
            var result = self.next_result()
            if not result:
                return rows
            rows = result.value().affected_rows()

    def interrupt(mut self):
        """Makes a busy connection usable for ending its transaction, at the expense of the stream or COPY on it.

        It raises an error when it is used further.
        """
        if self.is_busy():
            self.discard_results()
            self.interruptions += 1

    def _close_pending(mut self):
        """Closes the statements that were dropped while the connection was busy."""
        # Still being busy here means that libpq ran out of memory.
        while len(self._pending_close) > 0 and not self.is_busy():
            try:
                self.close_prepared(self._pending_close.pop())
            except:
                pass  # The connection is gone, and the statements with it.

    def _result(mut self, maybe: Optional[MutExternalPointer[PGresult]]) raises PostgresError -> RawResult:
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
        if (
            status == PGRES_COMMAND_OK
            or status == PGRES_TUPLES_OK
            or status == PGRES_TUPLES_CHUNK
            or status == PGRES_EMPTY_QUERY
        ):
            return RawResult(ptr)
        if status == PGRES_COPY_IN or status == PGRES_COPY_OUT or status == PGRES_COPY_BOTH:
            PQclear(ptr)
            self.discard_results()
            raise PostgresError(
                "COPY FROM STDIN must be run with `copy_in()`, and COPY TO STDOUT with `copy_out()`",
                SqlState.FEATURE_NOT_SUPPORTED,
            )
        var error = PostgresError.from_result(ptr)
        PQclear(ptr)
        raise error^


def _check_no_nul(sql: String) raises PostgresError:
    # C would see the SQL end at the NUL and run only the part before it.
    if Byte(0) in sql.as_bytes():
        raise PostgresError("the SQL contains a NUL byte", SqlState.SYNTAX_ERROR)


def _ptr(mut s: String) -> _CStringOrNull:
    return s.as_c_string_span().ptr().unsafe_origin_cast[ImmUntrackedOrigin]()
