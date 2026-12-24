"""Cancelling a running statement."""
from zou.error import PostgresError
from zou.libpq.cancel import (
    PQcancelBlocking,
    PQcancelCreate,
    PQcancelErrorMessage,
    PQcancelFinish,
    PQcancelReset,
    PQcancelStatus,
)
from zou.libpq.types import CONNECTION_BAD, MutExternalPointer, PGcancelConn, PGconn
from zou.util import _c_string


struct CancelHandle(Movable):
    """Stops what a connection is running. Made by `Connection.cancel_handle()`.

    It doesn't borrow the connection, so that it can be used while that is running a statement. Give it to
    another thread, or share it through an `ArcPointer`. Two threads must not use one handle at the same time.
    """

    var _ptr: MutExternalPointer[PGcancelConn]
    """The libpq object. It has its own copy of what it needs from the connection."""

    def __init__(out self, conn: MutExternalPointer[PGconn]) raises PostgresError:
        """Creates a handle for a connection.

        Args:
            conn: The connection.

        Raises:
            PostgresError: If the connection is closed.
        """
        guard case .some(ptr) = PQcancelCreate(conn) else:
            raise PostgresError("out of memory")
        if PQcancelStatus(ptr) == CONNECTION_BAD:
            var error = _error(ptr)
            PQcancelFinish(ptr)
            raise error^
        self._ptr = ptr

    def __deinit__(deinit self):
        """Frees the handle. This cancels nothing."""
        PQcancelFinish(self._ptr)

    def cancel(mut self) raises PostgresError:
        """Asks the server to stop what the connection is running, and waits until it has received the request.

        The statement then fails with `SqlState.QUERY_CANCELED`, and the connection can be used again. If nothing
        is running, or it finishes first, the request does nothing. There is no telling which statement it hits
        if the connection goes on to run another one in the meantime.

        Raises:
            PostgresError: If the server can't be reached.
        """
        var sent = PQcancelBlocking(self._ptr) == 1
        var error = _error(self._ptr)
        PQcancelReset(self._ptr)
        if not sent:
            raise error^


def _error(ptr: MutExternalPointer[PGcancelConn]) -> PostgresError:
    return PostgresError(String(_c_string(PQcancelErrorMessage(ptr)).strip()))
