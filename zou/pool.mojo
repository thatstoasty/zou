"""Sharing connections between threads."""
from std.ffi import c_int, external_call
from std.memory import ArcPointer
from std.memory.alloc import unsafe_alloc
from zou.config import Config
from zou.connection import Connection
from zou.error import PostgresError, ZouError
from zou.libpq.connection import PQgetCurrentTimeUSec
from zou.libpq.types import PQTRANS_IDLE, MutExternalPointer
from zou.sqlstate import SqlState


struct _Monitor(Movable):
    """A pthreads mutex and condition variable. They must not move, so they are on the heap."""

    # The methods take a `self` that they can't write to. With a `mut self`, the compiler stores these pointers again after
    # a call, while other threads read them to lock the mutex.

    comptime _Words = 16
    """More than either takes on any platform: at most 64 bytes on macOS and 48 on Linux."""

    var _mutex: MutExternalPointer[UInt64]
    var _condition: MutExternalPointer[UInt64]

    def __init__(out self):
        self._mutex = unsafe_alloc[UInt64](count=Self._Words)
        self._condition = unsafe_alloc[UInt64](count=Self._Words)
        comptime Attributes = Optional[MutExternalPointer[NoneType]]
        _ = external_call["pthread_mutex_init", c_int](self._mutex, Attributes(None))
        _ = external_call["pthread_cond_init", c_int](self._condition, Attributes(None))

    def __deinit__(deinit self):
        _ = external_call["pthread_cond_destroy", c_int](self._condition)
        _ = external_call["pthread_mutex_destroy", c_int](self._mutex)
        self._condition.unsafe_free()
        self._mutex.unsafe_free()

    def lock(self):
        _ = external_call["pthread_mutex_lock", c_int](self._mutex)

    def unlock(self):
        _ = external_call["pthread_mutex_unlock", c_int](self._mutex)

    def signal(self):
        """Wakes up one thread that is waiting. Call it with the mutex locked."""
        _ = external_call["pthread_cond_signal", c_int](self._condition)

    def wait(self, deadline: Optional[Int64]):
        """Unlocks the mutex until there is a signal, or for no reason, or the time has come. Then locks it again.

        Args:
            deadline: When to stop, in microseconds since 1970, or None for never.
        """
        if not deadline:
            _ = external_call["pthread_cond_wait", c_int](self._condition, self._mutex)
            return
        # C's `struct timespec`.
        var time: List[Int64] = [deadline.value() // 1_000_000, deadline.value() % 1_000_000 * 1000]
        _ = external_call["pthread_cond_timedwait", c_int](self._condition, self._mutex, time.unsafe_ptr())


struct _PoolState(Movable):
    """What the copies of a `ConnectionPool` and the connections that are in use share."""

    var conninfo: String
    """How to connect."""
    var size: Int
    """The maximum number of connections."""
    var discard_all: Bool
    """Whether to reset the session of a connection that is returned."""
    var monitor: _Monitor
    """Guards the fields below. It is not held while talking to a server."""
    var idle: List[Connection]
    """The connections that are not in use, the most recently used one last."""
    var open_count: Int
    """How many connections there are, including those being opened or in use."""

    def __init__(out self, var conninfo: String, size: Int, discard_all: Bool):
        self.conninfo = conninfo^
        self.size = size
        self.discard_all = discard_all
        self.monitor = _Monitor()
        self.idle = List[Connection]()
        self.open_count = 0


# These are functions rather than methods with a `mut self`, which would tell the compiler that nothing else changes
# the state in the meantime. It could then read a field before the mutex is locked.


def _take(pool: ArcPointer[_PoolState], timeout: Optional[Float64]) raises ZouError -> Connection:
    """See `ConnectionPool.connection()`."""
    var deadline = Optional[Int64](None)
    if timeout:
        # A century is as good as forever, and doesn't overflow.
        deadline = PQgetCurrentTimeUSec() + Int64(min(max(timeout.value(), 0.0), 3.2e9) * 1e6)
    pool[].monitor.lock()
    while True:
        if len(pool[].idle) > 0:
            var connection = pool[].idle.pop()
            pool[].monitor.unlock()
            if connection.db.check_alive():
                return connection^
            connection^.close()
            pool[].monitor.lock()
            pool[].open_count -= 1
        elif pool[].open_count < pool[].size:
            pool[].open_count += 1
            pool[].monitor.unlock()
            try:
                return Connection.open(pool[].conninfo.copy())
            except e:
                _forget_one(pool)
                raise e^
        elif deadline and PQgetCurrentTimeUSec() >= deadline.value():
            pool[].monitor.unlock()
            raise PostgresError(
                String(t"all {pool[].size} connections of the pool are in use"), SqlState.TOO_MANY_CONNECTIONS
            )
        else:
            pool[].monitor.wait(deadline)


def _give_back(pool: ArcPointer[_PoolState], var connection: Connection):
    """Takes back a connection that is no longer used, or closes it if it can't be used again.

    Args:
        pool: The pool.
        connection: The connection, whose `_pool` must be None.
    """
    if not _clean(connection, discard_all=pool[].discard_all):
        connection^.close()
        _forget_one(pool)
        return
    pool[].monitor.lock()
    pool[].idle.append(connection^)
    pool[].monitor.signal()
    pool[].monitor.unlock()


def _clean(mut connection: Connection, *, discard_all: Bool) -> Bool:
    """Ends what the user of a connection has left open.

    Args:
        connection: The connection.
        discard_all: Whether to reset its session.

    Returns:
        Whether it can be used again.
    """
    connection.db.interrupt()
    connection._changes = 0
    try:
        if not connection.is_autocommit():
            connection.execute_batch("ROLLBACK")
        if discard_all:
            # This closes the prepared statements too.
            connection.cache.clear()
            connection.execute_batch("DISCARD ALL")
    except:
        return False
    return connection.db.transaction_status() == PQTRANS_IDLE


def _forget_one(pool: ArcPointer[_PoolState]):
    """Makes room for a new connection after one was closed.

    Args:
        pool: The pool.
    """
    pool[].monitor.lock()
    pool[].open_count -= 1
    pool[].monitor.signal()
    pool[].monitor.unlock()


struct ConnectionPool(ImplicitlyCopyable):
    """Connections that are opened once and used many times, by one thread after the other.

    ```mojo
    from zou import ConnectionPool

    def main() raises:
        var pool = ConnectionPool.open("postgresql://localhost/postgres", size=5)
        with pool.connection() as db:
            print(db.one_column[Int]("SELECT 1"))
    ```

    A connection goes back to the pool when it is dropped, at the end of the `with` block. A transaction that is still
    open is rolled back. Everything else stays as it is: settings made with `SET`, temporary tables, `LISTEN`, cached
    statements, and what was set on the `Connection`, such as a notice handler.

    Copies of a pool are the same pool. Give each thread its own copy. A connection itself must only be used by one
    thread at a time.
    """

    var _state: ArcPointer[_PoolState]
    """The connections."""

    def __init__(out self, var state: ArcPointer[_PoolState]):
        """Wraps the shared state.

        Args:
            state: The state.
        """
        self._state = state^

    @staticmethod
    def open(var conninfo: String = "", *, size: Int = 10, discard_all: Bool = False) raises ZouError -> Self:
        """Creates a pool and opens its first connection. The others are opened when they are needed.

        Args:
            conninfo: The connection string or URI, as for `Connection.open()`.
            size: The maximum number of connections.
            discard_all: Whether to run `DISCARD ALL` on a connection that comes back, so that nothing its user did to
                the session is left. That takes a round trip, and cached statements are lost.

        Returns:
            The pool.

        Raises:
            PostgresError: If connecting fails, or `size` is less than 1.
        """
        if size < 1:
            raise PostgresError("the size of a pool must be at least 1", SqlState.INVALID_PARAMETER_VALUE)
        var pool = Self(ArcPointer(_PoolState(conninfo^, size, discard_all)))
        _ = pool.connection()
        return pool^

    @staticmethod
    def open(config: Config, *, size: Int = 10, discard_all: Bool = False) raises ZouError -> Self:
        """Creates a pool and opens its first connection. The others are opened when they are needed.

        Args:
            config: The settings of the connections.
            size: The maximum number of connections.
            discard_all: Whether to run `DISCARD ALL` on a connection that comes back.

        Returns:
            The pool.

        Raises:
            PostgresError: If connecting fails, or `size` is less than 1.
        """
        return Self.open(config.conninfo(), size=size, discard_all=discard_all)

    def connection(self, timeout: Optional[Float64] = 30.0) raises ZouError -> Connection:
        """Takes a connection out of the pool, opening one if none is idle.

        One that the server has closed in the meantime is replaced, as far as that can be told without asking it.

        Args:
            timeout: How many seconds to wait if all are in use, or None for as long as it takes.

        Returns:
            The connection. It goes back to the pool when it is dropped.

        Raises:
            PostgresError: If connecting fails, or, with the code `SqlState.TOO_MANY_CONNECTIONS`, the time ran out.
        """
        var connection = _take(self._state, timeout)
        connection._pool = self._state
        return connection^

    def idle_count(self) -> Int:
        """Returns the number of connections that are open but not in use.

        Returns:
            The number of connections. Other threads can change it at any time.
        """
        self._state[].monitor.lock()
        var count = len(self._state[].idle)
        self._state[].monitor.unlock()
        return count

    def open_count(self) -> Int:
        """Returns the number of connections that are open or being opened, in use or not.

        Returns:
            The number of connections. Other threads can change it at any time.
        """
        self._state[].monitor.lock()
        var count = self._state[].open_count
        self._state[].monitor.unlock()
        return count
