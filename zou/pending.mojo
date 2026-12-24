"""Queries and connections that don't block the thread while the server is busy."""
from std.ffi import CompilationTarget, ErrNo, c_int, external_call, get_errno
from std.time import perf_counter_ns
from zou.connection import Connection
from zou.error import PostgresError, ZouError, _statement_error
from zou.inner_connection import InnerConnection, _connect
from zou.libpq.connection import PQconnectPoll, PQfinish, PQsocket, PQstatus
from zou.libpq.types import (
    CONNECTION_OK,
    PGRES_POLLING_FAILED,
    PGRES_POLLING_OK,
    PGRES_POLLING_READING,
    PGRES_POLLING_WRITING,
    MutExternalPointer,
    PGconn,
)
from zou.placeholder import ParsedSql
from zou.raw_statement import RawStatement
from zou.result import RawResult
from zou.row import StatementResult
from zou.sqlstate import SqlState
from zou.statement import Statement


comptime _POLLIN: Int16 = 1
comptime _POLLOUT: Int16 = 4


@fieldwise_init
struct _PollFd(ImplicitlyCopyable):
    """C's `struct pollfd`."""

    var fd: c_int
    var events: Int16
    var revents: Int16


def _poll(mut sockets: List[_PollFd], timeout: Optional[Float64]) raises PostgresError -> Bool:
    """Waits until one of the sockets is ready, or has an error.

    Args:
        sockets: What to wait for. `revents` is set.
        timeout: How many seconds to wait, or None for as long as it takes.

    Returns:
        False if the time ran out.

    Raises:
        PostgresError: If waiting fails.
    """
    var start = perf_counter_ns()
    while True:
        var milliseconds = c_int(-1)
        if timeout:
            var left = max(timeout.value() - Float64(perf_counter_ns() - start) / 1e9, 0.0)
            # Round up, or the last millisecond would be spent in a busy loop. 24 days fit in a C int.
            milliseconds = c_int(min(left * 1000 + 0.999, 2e9))
        var ready: c_int
        comptime if CompilationTarget.is_macos():
            ready = external_call["poll", c_int](sockets.unsafe_ptr(), UInt32(len(sockets)), milliseconds)
        else:
            ready = external_call["poll", c_int](sockets.unsafe_ptr(), UInt64(len(sockets)), milliseconds)
        if ready > 0:
            return True
        if ready == 0:
            return False
        var errno = get_errno()
        # A signal doesn't concern this.
        if errno != ErrNo.EINTR:
            raise PostgresError(String("waiting for the server failed: ", errno))


trait Pending(Movable):
    """Something that is waiting for the server: a `PendingQuery` or `PendingConnection`."""

    def is_ready(mut self) -> Bool:
        """Gets on with it as far as is possible without waiting.

        Returns:
            True once `result()` doesn't have to wait.
        """
        ...

    def socket(self) -> Int:
        """Returns the socket to watch, for use with your own event loop.

        Returns:
            The file descriptor. While connecting, it can change with every call of `is_ready()`.
        """
        ...

    def wants_read(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket has data.

        Returns:
            True if so.
        """
        ...

    def wants_write(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket can be written to.

        Returns:
            True if so.
        """
        ...


def _poll_fd[T: Pending](pending: T) -> _PollFd:
    var events = Int16(0)
    if pending.wants_read():
        events |= _POLLIN
    if pending.wants_write():
        events |= _POLLOUT
    return _PollFd(c_int(pending.socket()), events, 0)


def _wait[T: Pending](mut pending: T, timeout: Optional[Float64]) raises PostgresError -> Bool:
    var start = perf_counter_ns()
    while not pending.is_ready():
        var left = timeout
        if timeout:
            left = timeout.value() - Float64(perf_counter_ns() - start) / 1e9
            if left.value() <= 0:
                return False
        var sockets: List[_PollFd] = [_poll_fd(pending)]
        _ = _poll(sockets, left)
    return True


def wait_any[
    T: Pending, //
](mut pending: List[T], timeout: Optional[Float64] = None) raises PostgresError -> Optional[Int]:
    """Waits until one of several queries or connections is ready.

    Take that one out of the list before waiting again, or it is returned again.

    Parameters:
        T: `PendingQuery` or `PendingConnection`.

    Args:
        pending: What to wait for.
        timeout: How many seconds to wait, or None for as long as it takes.

    Returns:
        The position of one whose `result()` doesn't have to wait, or None if the time ran out or the list is empty.

    Raises:
        PostgresError: If waiting fails. If a query failed, it is ready, and its `result()` raises the error.
    """
    for i in range(len(pending)):
        if pending[i].is_ready():
            return i
    if len(pending) == 0:
        return None
    var start = perf_counter_ns()
    while True:
        var left = timeout
        if timeout:
            left = max(timeout.value() - Float64(perf_counter_ns() - start) / 1e9, 0.0)
        var sockets = List[_PollFd](capacity=len(pending))
        for i in range(len(pending)):
            sockets.append(_poll_fd(pending[i]))
        if not _poll(sockets, left):
            return None
        for i in range(len(pending)):
            if sockets[i].revents != 0 and pending[i].is_ready():
                return i


struct PendingQuery[origin: MutOrigin](Pending):
    """A statement that the server is running. Made by `Connection.start_query()`.

    This way, one thread can run queries on several connections at once:

    ```mojo
    from zou import Connection, PendingQuery, wait_any

    def main() raises:
        var connections: List[Connection] = [Connection.open(), Connection.open()]
        var queries = List[PendingQuery[origin_of(connections[0])]]()
        for i in range(len(connections)):
            queries.append(connections[i].start_query("SELECT pg_sleep(0.1)"))
        while case .some(i) = wait_any(queries):
            print(queries.pop(i).result().changes)
    ```

    The connection is busy until then. Dropping a query waits for it to end, ignoring its result and errors; it still
    takes effect. To stop it, use a `CancelHandle`.

    Parameters:
        origin: The origin of the connection or transaction.
    """

    var _conn: Pointer[Connection, Self.origin]
    """The connection."""
    var _parsed: ParsedSql
    """The SQL, to say where in it an error is."""
    var _interruptions: Int
    """The connection's count of interruptions when the query started."""
    var _result: Optional[RawResult]
    """The result, once it has arrived."""
    var _error: Optional[ZouError]
    """Why the query failed, if it did."""
    var _done: Bool
    """Whether the query has ended, so that the connection no longer belongs to it."""

    def __init__[
        P: AnyType, //
    ](out self, conn: Pointer[Connection, Self.origin], var sql: String, params: P) raises ZouError:
        """Sends a statement.

        Parameters:
            P: The type of the parameters to bind.

        Args:
            conn: The connection.
            sql: The SQL statement.
            params: The parameters to bind.

        Raises:
            ZouError: See `Connection.start_query()`.
        """
        var parsed = conn[]._parse(sql^)
        if parsed.starts_with("copy"):
            raise PostgresError("use copy_in() or copy_out() to run COPY", SqlState.FEATURE_NOT_SUPPORTED)
        # Binding needs a statement. It is not prepared, so dropping it does nothing.
        var stmt = Statement(conn, RawStatement(parsed.copy()))
        stmt._bind(params)
        conn[].db.start_params(parsed.sql.copy(), stmt.stmt.parameters)
        self._conn = conn
        self._parsed = parsed^
        self._interruptions = conn[].db.interruptions
        self._result = None
        self._error = None
        self._done = False

    def __deinit__(deinit self):
        """Waits for the query to end, unless it has, and ignores its result."""
        # After an interruption, the connection may be busy with something else.
        if not self._done and self._interruptions == self._conn[].db.interruptions:
            self._conn[].db.discard_results()

    def is_ready(mut self) -> Bool:
        """Receives what has arrived, without waiting for more.

        Returns:
            True once `result()` doesn't have to wait, be it because the query failed.
        """
        if self._done:
            return True
        if self._interruptions != self._conn[].db.interruptions:
            self._error = ZouError(
                PostgresError("the transaction ended before the query did", SqlState.NO_ACTIVE_SQL_TRANSACTION)
            )
            self._done = True
            return True
        try:
            self._done = self._conn[].db.try_finish(self._result)
        except e:
            self._error = _statement_error(e^, self._parsed)
            self._done = True
        return self._done

    def wait(mut self, timeout: Optional[Float64] = None) raises PostgresError -> Bool:
        """Waits until the query is done.

        Args:
            timeout: How many seconds to wait, or None for as long as it takes.

        Returns:
            False if the time ran out. The query goes on.

        Raises:
            PostgresError: If waiting fails. If the query fails, only `result()` raises an error.
        """
        return _wait(self, timeout)

    def result(deinit self) raises ZouError -> StatementResult:
        """Returns the result, waiting for it if necessary. The connection can be used again afterwards.

        Returns:
            The rows, or the number of rows changed.

        Raises:
            PostgresError: If the query failed.
        """
        try:
            _ = self.wait()
        except e:
            self._conn[].db.discard_results()
            raise e^
        if self._error:
            raise self._error.take()
        # A statement always has a result.
        var result = self._result.take()
        if len(result.columns) == 0:
            self._conn[]._changes = result.affected_rows()
        return StatementResult(result^)

    def socket(self) -> Int:
        """Returns the connection's socket, for use with your own event loop.

        Returns:
            The file descriptor.
        """
        return Int(PQsocket(self._conn[].db._ptr))

    def wants_read(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket has data.

        Returns:
            True until the query is done.
        """
        return not self._done

    def wants_write(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket can be written to.

        Returns:
            True while part of a large statement has not been sent.
        """
        return not self._done and self._conn[].db.has_unsent()


struct PendingConnection(Pending):
    """A connection that is being opened. Made by `Connection.start_open()`.

    ```mojo
    from zou import Connection

    def main() raises:
        var pending = Connection.start_open()
        if not pending.wait(timeout=5.0):
            raise Error("the server doesn't answer")
        var db = pending^.result()
        print(db.one_column[Int]("SELECT 1"))
    ```

    `connect_timeout` in the connection string has no effect here. Dropping it gives up.
    """

    var _ptr: MutExternalPointer[PGconn]
    """The libpq connection."""
    var _status: c_int
    """What `PQconnectPoll` said last."""

    def __init__(out self, var conninfo: String) raises PostgresError:
        """Starts to open a connection.

        Args:
            conninfo: The connection string or URI.

        Raises:
            PostgresError: If the connection string is invalid.
        """
        self._ptr = _connect(conninfo^, wait=False)
        # As libpq's manual says to assume at the start.
        self._status = PGRES_POLLING_WRITING

    def __deinit__(deinit self):
        """Gives up."""
        PQfinish(self._ptr)

    def is_ready(mut self) -> Bool:
        """Takes the next steps that are possible without waiting.

        Returns:
            True once `result()` doesn't have to wait, be it because connecting failed.
        """
        while self._status != PGRES_POLLING_OK and self._status != PGRES_POLLING_FAILED:
            var sockets: List[_PollFd] = [_poll_fd(self)]
            try:
                if not _poll(sockets, 0.0):
                    return False
            except:
                return False  # The next wait fails too, and says why.
            self._status = PQconnectPoll(self._ptr)
        return True

    def wait(mut self, timeout: Optional[Float64] = None) raises PostgresError -> Bool:
        """Waits until the connection is open, or opening it has failed.

        Args:
            timeout: How many seconds to wait, or None for as long as it takes.

        Returns:
            False if the time ran out.

        Raises:
            PostgresError: If waiting fails. If connecting fails, only `result()` raises an error.
        """
        return _wait(self, timeout)

    def result(deinit self) raises PostgresError -> Connection:
        """Returns the connection, waiting for it if necessary.

        Returns:
            The connection.

        Raises:
            PostgresError: If connecting failed.
        """
        try:
            _ = self.wait()
        except e:
            PQfinish(self._ptr)
            raise e^
        if PQstatus(self._ptr) != CONNECTION_OK:
            var error = PostgresError.from_connection(self._ptr)
            PQfinish(self._ptr)
            raise error^
        return Connection(InnerConnection(self._ptr))

    def socket(self) -> Int:
        """Returns the connection's socket, for use with your own event loop.

        Returns:
            The file descriptor. It can change with every call of `is_ready()`.
        """
        return Int(PQsocket(self._ptr))

    def wants_read(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket has data.

        Returns:
            True if so.
        """
        return self._status == PGRES_POLLING_READING

    def wants_write(self) -> Bool:
        """Returns whether to call `is_ready()` again when the socket can be written to.

        Returns:
            True if so.
        """
        return self._status == PGRES_POLLING_WRITING
