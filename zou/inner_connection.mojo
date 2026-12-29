"""Owner of the libpq connection. Not meant for library consumers; use `Connection`."""
from std.ffi import ErrNo, c_char, c_int, external_call, get_errno
from zou.enums import DataType
from zou.error import PostgresError
from zou.libpq.connection import (
    PQconnectdbParams,
    PQconnectStartParams,
    PQconsumeInput,
    PQdb,
    PQfinish,
    PQflush,
    PQgetCurrentTimeUSec,
    PQisBusy,
    PQnotifies,
    PQreset,
    PQserverVersion,
    PQsetnonblocking,
    PQsetNoticeReceiver,
    PQsocket,
    PQsocketPoll,
    PQstatus,
    PQtransactionStatus,
)
from zou.libpq.exec import (
    PQclosePortal,
    PQclosePrepared,
    PQdescribePrepared,
    PQenterPipelineMode,
    PQexec,
    PQexecParams,
    PQexecPrepared,
    PQexitPipelineMode,
    PQgetCopyData,
    PQgetResult,
    PQpipelineStatus,
    PQpipelineSync,
    PQprepare,
    PQputCopyData,
    PQputCopyEnd,
    PQsendPrepare,
    PQsendQueryParams,
    PQsendQueryPrepared,
    PQsetChunkedRowsMode,
)
from zou.libpq.result import PQbinaryTuples, PQclear, PQfreemem, PQnfields, PQresultStatus
from zou.libpq.types import (
    CONNECTION_BAD,
    CONNECTION_OK,
    PGRES_COMMAND_OK,
    PGRES_COPY_BOTH,
    PGRES_COPY_IN,
    PGRES_COPY_OUT,
    PGRES_EMPTY_QUERY,
    PGRES_FATAL_ERROR,
    PGRES_PIPELINE_ABORTED,
    PGRES_PIPELINE_SYNC,
    PGRES_TUPLES_CHUNK,
    PGRES_TUPLES_OK,
    PQ_PIPELINE_OFF,
    PQTRANS_ACTIVE,
    ImmExternalPointer,
    MutExternalPointer,
    Oid,
    PGconn,
    PGresult,
)
from zou.notice import NoticeHandler
from zou.notification import Notification
from zou.result import RawResult
from zou.sqlstate import SqlState
from zou.types.encode import _append_value
from zou.types.to_sql import ToSQLError
from zou.types.value_ref import ValueRef
from zou.util import _c_string


comptime _CStringOrNull = Optional[ImmExternalPointer[c_char]]
comptime _TEXT_FORMAT: c_int = 0
comptime _BINARY_FORMAT: c_int = 1
comptime _SHUT_RDWR: c_int = 2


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

    var _nonblocking: Bool
    """Whether sending doesn't wait for the socket. Only while a `PendingQuery` is open."""

    def __init__(out self, var conninfo: String) raises PostgresError:
        """Connects to a server.

        Args:
            conninfo: A connection string or URI.

        Raises:
            PostgresError: If connecting fails.
        """
        self = Self(_connect(conninfo^, wait=True))

    def __init__(out self, ptr: MutExternalPointer[PGconn]):
        """Takes ownership of a connection.

        Args:
            ptr: The connection, which must be open.
        """
        self._ptr = ptr
        self._statement_counter = 0
        self._pending_close = List[String]()
        self.interruptions = 0
        self._notice_handler = None
        self._default_receiver = PQsetNoticeReceiver(ptr, None, None)
        self._nonblocking = False

    def close(deinit self):
        """Closes the connection."""
        PQfinish(self._ptr)
        # Only now is libpq done with it. A result that outlives the connection still has a pointer to it, but only
        # uses it to complain about row and column numbers that are out of range, which zou checks first.
        _ = self._notice_handler^

    def is_closed(self) -> Bool:
        """Returns whether the connection is known to be lost.

        Returns:
            True if it can't be used.
        """
        return PQstatus(self._ptr) != CONNECTION_OK

    def check_alive(mut self) -> Bool:
        """Returns whether the server has not closed the connection, as far as can be told without asking it.

        Returns:
            False if the connection is lost.
        """
        # The first call can read a farewell message, and only the second one sees the end after it.
        return PQconsumeInput(self._ptr) == 1 and PQconsumeInput(self._ptr) == 1 and not self.is_closed()

    def is_valid(mut self, timeout: Optional[Float64]) raises PostgresError -> Bool:
        """Waits for the server to answer an empty statement. If it doesn't, the connection is given up.

        Args:
            timeout: How many seconds to wait, or None for as long as it takes.

        Returns:
            True if the server answered.

        Raises:
            PostgresError: If the connection is busy, or waiting fails.
        """
        self.check_idle()
        # Reading first notices a connection that the server has closed.
        if not self.check_alive():
            return False
        try:
            self._send_params("", [])
        except:
            return False
        var deadline = _deadline(timeout)
        while not self.is_closed():
            if PQconsumeInput(self._ptr) == 1 and PQisBusy(self._ptr) == 0:
                # The answer is there, so this doesn't wait for long.
                self.discard_results()
                return not self.is_closed()
            if not self._wait_readable(deadline):
                # An answer that comes later would be taken for the next statement's, so it must not arrive.
                _ = external_call["shutdown", c_int](PQsocket(self._ptr), _SHUT_RDWR)
                _ = self.check_alive()
        return False

    def _wait_readable(self, deadline: Int64) raises PostgresError -> Bool:
        """Waits for the server to send something. Returns False if the time ran out."""
        while True:
            var ready = PQsocketPoll(PQsocket(self._ptr), 1, 0, deadline)
            if ready >= 0:
                return ready > 0
            var errno = get_errno()
            # A signal, which doesn't concern this.
            if errno != ErrNo.EINTR:
                raise PostgresError(String("waiting for the server failed: ", errno))

    def _set_nonblocking(mut self, value: Bool):
        if self._nonblocking != value:
            self._nonblocking = value
            _ = PQsetnonblocking(self._ptr, c_int(value))

    def start_params(mut self, var sql: String, parameters: List[Parameter]) raises PostgresError:
        """Sends a single statement without waiting for anything. `try_finish()` then has to be called repeatedly.

        Args:
            sql: The SQL, with `$N` placeholders.
            parameters: The parameters.

        Raises:
            PostgresError: If the statement can't be sent.
        """
        self.check_idle()
        self._set_nonblocking(True)
        try:
            self._send_params(sql^, parameters)
        except e:
            self._set_nonblocking(False)
            raise e^

    def try_finish(mut self, mut result: Optional[RawResult]) raises PostgresError -> Bool:
        """Gets on with a statement from `start_params()` as far as is possible without waiting.

        Args:
            result: Set to the statement's result when that arrives, which can be before the statement is done.

        Returns:
            True once the statement is done and the connection is idle again.

        Raises:
            PostgresError: If the statement failed. The connection is idle again.
        """
        _ = PQflush(self._ptr)
        _ = PQconsumeInput(self._ptr)
        # If the connection is lost, `next_result()` doesn't wait but raises an error.
        while PQisBusy(self._ptr) == 0 or self.is_closed():
            var next = self.next_result()
            if not next:
                return True
            result = next^
        return False

    def has_unsent(self) -> Bool:
        """Returns whether part of a statement from `start_params()` is waiting for the socket to take it.

        Returns:
            True if `try_finish()` must also be called when the socket can be written to.
        """
        return PQflush(self._ptr) == 1

    def reset(mut self) raises PostgresError:
        """Connects to the server again.

        Raises:
            PostgresError: If that fails.
        """
        # Statement names are never used twice, not even in the new session.
        self._pending_close.clear()
        self.interruptions += 1
        self._set_nonblocking(False)
        PQreset(self._ptr)
        if self.is_closed():
            raise PostgresError.from_connection(self._ptr)

    def notifications(mut self, timeout: Optional[Float64]) raises PostgresError -> List[Notification]:
        """Returns the notifications that have arrived, waiting for one if there are none.

        Args:
            timeout: How many seconds to wait, or None for as long as it takes.

        Returns:
            The notifications; none if the time ran out.

        Raises:
            PostgresError: If the connection is lost or busy.
        """
        self.check_idle()
        var deadline = _deadline(timeout)
        var received = List[Notification]()
        while True:
            var ok = PQconsumeInput(self._ptr) == 1
            while case .some(ptr) = PQnotifies(self._ptr):
                received.append(Notification(ptr))
                PQfreemem(ptr.unsafe_bitcast[Byte]())
            if len(received) > 0:
                return received^
            if not ok:
                raise PostgresError.from_connection(self._ptr)
            if not self._wait_readable(deadline):
                return received^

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
            True while a stream, COPY or pipeline is open.
        """
        return self.transaction_status() == PQTRANS_ACTIVE or self.in_pipeline()

    def check_idle(self) raises PostgresError:
        """Must be called before sending anything: libpq would silently throw away the rows still to be read.

        Raises:
            PostgresError: If the connection is busy.
        """
        if self.is_busy():
            raise PostgresError(
                (
                    "the connection is busy: a stream, COPY or pipeline on it has not ended. Finish it first, or use"
                    " another connection"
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

    def exec_params(
        mut self, var sql: String, parameters: List[Parameter], *, binary: Bool = False
    ) raises PostgresError -> RawResult:
        """Runs a single statement without preparing it first.

        Args:
            sql: The SQL, with `$N` placeholders.
            parameters: The parameters.
            binary: Whether to return the rows in the binary format.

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
                _BINARY_FORMAT if binary else _TEXT_FORMAT,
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

    def exec_prepared(
        mut self, var name: String, parameters: List[Parameter], *, binary: Bool = False
    ) raises PostgresError -> RawResult:
        """Runs a prepared statement.

        Args:
            name: The statement's name.
            parameters: The parameters.
            binary: Whether to return the rows in the binary format.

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
                _BINARY_FORMAT if binary else _TEXT_FORMAT,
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

    def close_cursor(mut self, var name: String) raises PostgresError:
        """Closes a cursor. It is no error if there is none.

        Args:
            name: The cursor's name.

        Raises:
            PostgresError: If the connection is busy, or the server can't be reached.
        """
        self.check_idle()
        _ = self._result(PQclosePortal(self._ptr, name.as_c_string_span().ptr()))

    def in_pipeline(self) -> Bool:
        """Returns whether the connection is in pipeline mode.

        Returns:
            True while a pipeline is open.
        """
        return PQpipelineStatus(self._ptr) != PQ_PIPELINE_OFF

    def start_pipeline(mut self) raises PostgresError:
        """Enters pipeline mode, in which only the `pipeline_*` methods can be used.

        Raises:
            PostgresError: If the connection is busy.
        """
        self.check_idle()
        if PQenterPipelineMode(self._ptr) != 1:
            raise PostgresError.from_connection(self._ptr)

    # The connection stays in blocking mode. libpq's manual recommends nonblocking mode, because both sides could
    # wait for each other to read. But when sending blocks, libpq reads what has arrived into its own memory (see
    # `pqSendSome` in its source code), so that can't happen.

    def pipeline_prepare(mut self, var name: String, var sql: String) raises PostgresError:
        """Queues the creation of a prepared statement.

        Args:
            name: The name for the statement.
            sql: The SQL, with `$N` placeholders.

        Raises:
            PostgresError: If the connection is lost.
        """
        _check_no_nul(sql)
        if (
            PQsendPrepare(
                self._ptr,
                name.as_c_string_span().ptr(),
                sql.as_c_string_span().ptr(),
                0,
                Optional[ImmExternalPointer[Oid]](None),
            )
            != 1
        ):
            raise PostgresError.from_connection(self._ptr)

    def pipeline_execute(mut self, var name: String, var sql: String, parameters: List[Parameter]) raises PostgresError:
        """Queues a statement.

        Args:
            name: The name of a prepared statement, or an empty string to use the SQL.
            sql: The SQL, with `$N` placeholders.
            parameters: The parameters.

        Raises:
            PostgresError: If the connection is lost.
        """
        var arrays = _ParameterArrays(parameters)
        var sent: c_int
        if name:
            sent = PQsendQueryPrepared(
                self._ptr,
                name.as_c_string_span().ptr(),
                c_int(len(parameters)),
                arrays.values.unsafe_ptr(),
                arrays.lengths.unsafe_ptr(),
                arrays.formats.unsafe_ptr(),
                _TEXT_FORMAT,
            )
        else:
            _check_no_nul(sql)
            sent = PQsendQueryParams(
                self._ptr,
                sql.as_c_string_span().ptr(),
                c_int(len(parameters)),
                Optional[ImmExternalPointer[Oid]](None),
                arrays.values.unsafe_ptr(),
                arrays.lengths.unsafe_ptr(),
                arrays.formats.unsafe_ptr(),
                _TEXT_FORMAT,
            )
        if sent != 1:
            raise PostgresError.from_connection(self._ptr)

    def pipeline_sync(mut self) raises PostgresError:
        """Ends the segment and sends what has not been sent yet. `pipeline_result()` then reads the results.

        Raises:
            PostgresError: If the connection is lost.
        """
        if PQpipelineSync(self._ptr) != 1:
            raise PostgresError.from_connection(self._ptr)

    def pipeline_result(mut self) raises PostgresError -> Optional[RawResult]:
        """Waits for the result of the next statement of a segment that has ended.

        Returns:
            The result, or None if the statement was skipped because an earlier one failed.

        Raises:
            PostgresError: If the statement failed, or the connection is lost. Go on reading in the first case.
        """
        var maybe = PQgetResult(self._ptr)
        guard case .some(ptr) = maybe else:
            raise PostgresError.from_connection(self._ptr)
        # Each statement's result is followed by a NULL.
        while case .some(extra) = PQgetResult(self._ptr):
            PQclear(extra)
        if PQresultStatus(ptr) == PGRES_PIPELINE_ABORTED:
            PQclear(ptr)
            return None
        return self._result(maybe)

    def end_segment(mut self) raises PostgresError -> Optional[PostgresError]:
        """Reads up to the end of a segment, discarding the results that have not been read.

        Returns:
            The error among them, if there is one. If every statement's result has been read, it is that of the commit,
            for example because of a deferred constraint.

        Raises:
            PostgresError: If the connection is lost.
        """
        var error = Optional[PostgresError](None)
        var nulls = 0
        while nulls < 2:
            if case .some(ptr) = PQgetResult(self._ptr):
                var status = PQresultStatus(ptr)
                if status == PGRES_FATAL_ERROR and not error:
                    error = PostgresError.from_result(ptr)
                PQclear(ptr)
                if status == PGRES_PIPELINE_SYNC:
                    return error^
                nulls = 0
            else:
                nulls += 1
        # There is nothing left to read, but the end never came.
        raise PostgresError.from_connection(self._ptr)

    def end_pipeline(mut self) raises PostgresError:
        """Leaves pipeline mode. Every segment must have been read to its end.

        Raises:
            PostgresError: If there are unread results.
        """
        if PQexitPipelineMode(self._ptr) != 1:
            raise PostgresError.from_connection(self._ptr)
        self._close_pending()

    def abandon_pipeline(mut self, *, undo: Bool = True):
        """Leaves pipeline mode, ignoring errors.

        Args:
            undo: Whether to undo the statements of the segment that has not ended. Inside a transaction, that is
                left to the transaction.
        """
        try:
            if undo:
                # Ending the segment commits it, unless something in it fails.
                self.pipeline_execute("", "the pipeline was abandoned by the client", [])
            self.pipeline_sync()
            _ = self.end_segment()
            self.end_pipeline()
        except:
            pass  # The connection is gone.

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
        self._send_params(sql^, parameters)
        self._start_chunks(1, chunk_size)

    def _send_params(self, var sql: String, parameters: List[Parameter]) raises PostgresError:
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
        if sent == 0:
            raise PostgresError.from_connection(self._ptr)

    def send_prepared(
        mut self, var name: String, parameters: List[Parameter], chunk_size: Int, *, binary: Bool = False
    ) raises PostgresError:
        """Runs a prepared statement without waiting for its result. Read its results with `next_result()`.

        Args:
            name: The statement's name.
            parameters: The parameters.
            chunk_size: The maximum number of rows per result.
            binary: Whether to return the rows in the binary format.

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
            _BINARY_FORMAT if binary else _TEXT_FORMAT,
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
        """Like `end_results()`, but ignores errors. A COPY to the server is aborted, one from it read to its end.
        A pipeline is ended.
        """
        if self.in_pipeline():
            self.abandon_pipeline()
            return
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
        """Makes a busy connection usable for ending its transaction, at the expense of the stream, COPY or pipeline
        on it.

        It raises an error when it is used further.
        """
        if self.is_busy():
            self.discard_results()
            self.interruptions += 1

    def _close_pending(mut self):
        """Tidies up when the connection is idle again: closes the statements that were dropped while it was busy."""
        self._set_nonblocking(False)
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


def _deadline(timeout: Optional[Float64]) -> Int64:
    """Returns when a wait that starts now ends, for `PQsocketPoll`."""
    guard case .some(seconds) = timeout else:
        return -1  # Never.
    # A century is as good as forever, and doesn't overflow.
    return PQgetCurrentTimeUSec() + Int64(min(max(seconds, 0.0), 3.2e9) * 1e6)


def _connect(var conninfo: String, *, wait: Bool) raises PostgresError -> MutExternalPointer[PGconn]:
    """Opens a connection.

    Args:
        conninfo: A connection string or URI.
        wait: Whether to wait until it is open. Otherwise, `PQconnectPoll` has to carry on.

    Returns:
        The connection.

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
    var maybe: Optional[MutExternalPointer[PGconn]]
    if wait:
        maybe = PQconnectdbParams(keys.unsafe_ptr(), values.unsafe_ptr(), 1)
    else:
        maybe = PQconnectStartParams(keys.unsafe_ptr(), values.unsafe_ptr(), 1)
    # The arrays hold untracked pointers, so keep the strings alive until here.
    _ = (dbname_key^, encoding_key^, encoding^, name_key^, name^, conninfo^)
    guard case .some(ptr) = maybe else:
        raise PostgresError("out of memory")
    var status = PQstatus(ptr)
    if status == CONNECTION_BAD or (wait and status != CONNECTION_OK):
        var error = PostgresError.from_connection(ptr)
        PQfinish(ptr)
        raise error^
    return ptr


def _check_no_nul(sql: String) raises PostgresError:
    # C would see the SQL end at the NUL and run only the part before it.
    if Byte(0) in sql.as_bytes():
        raise PostgresError("the SQL contains a NUL byte", SqlState.SYNTAX_ERROR)


def _ptr(mut s: String) -> _CStringOrNull:
    return s.as_c_string_span().ptr().unsafe_origin_cast[ImmUntrackedOrigin]()
