"""Functions that cancel a running command. All are new in libpq 17."""
from std.ffi import c_char, c_int, external_call
from zou.libpq.api import libpq
from zou.libpq.types import LIBPQ_LINK_STATIC, ImmExternalPointer, MutExternalPointer, PGcancelConn, PGconn


def PQcancelCreate(conn: MutPointer[PGconn, _]) -> Optional[MutExternalPointer[PGcancelConn]]:
    """Prepares to cancel what a connection is running. Uses the same encryption as the connection.

    Args:
        conn: The connection.

    Returns:
        What to cancel with. It must be passed to `PQcancelFinish`, even if its status is `CONNECTION_BAD`. NULL if out of memory.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcancelCreate", Optional[MutExternalPointer[PGcancelConn]]](conn)
    else:
        return libpq()._PQcancelCreate(conn)


def PQcancelBlocking(cancelConn: MutPointer[PGcancelConn, _]) -> c_int:
    """Asks the server to cancel, and waits until it has received the request.

    Args:
        cancelConn: What to cancel with.

    Returns:
        1 if the request was sent, 0 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcancelBlocking", c_int](cancelConn)
    else:
        return libpq()._PQcancelBlocking(cancelConn)


def PQcancelStatus(cancelConn: MutPointer[PGcancelConn, _]) -> c_int:
    """Returns the status of the connection that carries the request.

    Args:
        cancelConn: What to cancel with.

    Returns:
        A `CONNECTION_*` code.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcancelStatus", c_int](cancelConn)
    else:
        return libpq()._PQcancelStatus(cancelConn)


def PQcancelErrorMessage(cancelConn: MutPointer[PGcancelConn, _]) -> ImmExternalPointer[c_char]:
    """Returns the error message of the most recent operation.

    Args:
        cancelConn: What to cancel with.

    Returns:
        The message, empty if there was no error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcancelErrorMessage", ImmExternalPointer[c_char]](cancelConn)
    else:
        return libpq()._PQcancelErrorMessage(cancelConn)


def PQcancelReset(cancelConn: MutPointer[PGcancelConn, _]):
    """Makes it possible to send another request.

    Args:
        cancelConn: What to cancel with.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQcancelReset", NoneType](cancelConn)
    else:
        _ = libpq()._PQcancelReset(cancelConn)


def PQcancelFinish(cancelConn: MutPointer[PGcancelConn, _]):
    """Frees the resources.

    Args:
        cancelConn: What to cancel with.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQcancelFinish", NoneType](cancelConn)
    else:
        _ = libpq()._PQcancelFinish(cancelConn)
