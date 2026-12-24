"""Connection control and status functions."""
from std.ffi import c_char, c_int
from zou.libpq.api import libpq
from zou.libpq.types import ImmExternalPointer, MutExternalPointer, PGconn, PGnotify


def PQconnectdbParams(
    keywords: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    values: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    expand_dbname: c_int,
) -> Optional[MutExternalPointer[PGconn]]:
    """Opens a connection, blocking until it succeeds or fails.

    Args:
        keywords: NULL-terminated array of option names.
        values: NULL-terminated array of option values.
        expand_dbname: Nonzero to expand a `dbname` value that is a connection string.

    Returns:
        The connection, which must be passed to `PQfinish` even if it failed, or NULL if out of memory.
    """
    return libpq()._PQconnectdbParams(keywords, values, expand_dbname)


def PQfinish(
    conn: MutPointer[PGconn, _],
):
    """Closes a connection and frees it.

    Args:
        conn: The connection.
    """
    _ = libpq()._PQfinish(conn)


def PQstatus(
    conn: MutPointer[PGconn, _],
) -> c_int:
    """Returns the status of a connection.

    Args:
        conn: The connection.

    Returns:
        A `CONNECTION_*` code.
    """
    return libpq()._PQstatus(conn)


def PQtransactionStatus(
    conn: MutPointer[PGconn, _],
) -> c_int:
    """Returns the in-transaction status of the server.

    Args:
        conn: The connection.

    Returns:
        A `PQTRANS_*` code.
    """
    return libpq()._PQtransactionStatus(conn)


def PQerrorMessage(
    conn: MutPointer[PGconn, _],
) -> ImmExternalPointer[c_char]:
    """Returns the error message of the most recent operation on a connection.

    Args:
        conn: The connection.

    Returns:
        The message, empty if there was no error. Owned by the connection.
    """
    return libpq()._PQerrorMessage(conn)


def PQserverVersion(
    conn: MutPointer[PGconn, _],
) -> c_int:
    """Returns the server version, e.g. `180004` for 18.4.

    Args:
        conn: The connection.

    Returns:
        The version number, or 0 if the connection is bad.
    """
    return libpq()._PQserverVersion(conn)


def PQlibVersion() -> c_int:
    """Returns the version of the loaded libpq, e.g. `180004` for 18.4.

    Returns:
        The version number.
    """
    return libpq()._PQlibVersion()


def PQdb(
    conn: MutPointer[PGconn, _],
) -> Optional[ImmExternalPointer[c_char]]:
    """Returns the name of the connected database.

    Args:
        conn: The connection.

    Returns:
        The name, owned by the connection.
    """
    return libpq()._PQdb(conn)


def PQsetNoticeReceiver(
    conn: MutPointer[PGconn, _],
    proc: Optional[MutExternalPointer[NoneType]],
    arg: Optional[MutExternalPointer[NoneType]],
) -> Optional[MutExternalPointer[NoneType]]:
    """Sets the function that libpq calls with notices and warnings. The default one prints them to stderr.

    Args:
        conn: The connection.
        proc: The address of a C function `void (void *arg, const PGresult *res)`, or NULL to change nothing.
        arg: What to pass to it as its first argument.

    Returns:
        The address of the previous function.
    """
    return libpq()._PQsetNoticeReceiver(conn, proc, arg)


def PQreset(conn: MutPointer[PGconn, _]):
    """Closes the connection to the server and opens a new one with the same options, blocking until done.

    Args:
        conn: The connection.
    """
    _ = libpq()._PQreset(conn)


def PQpingParams(
    keywords: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    values: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    expand_dbname: c_int,
) -> c_int:
    """Asks whether a server accepts connections, without logging in.

    Args:
        keywords: NULL-terminated array of option names.
        values: NULL-terminated array of option values.
        expand_dbname: Nonzero to expand a `dbname` value that is a connection string.

    Returns:
        A `PQPING_*` code.
    """
    return libpq()._PQpingParams(keywords, values, expand_dbname)


def PQsocket(conn: MutPointer[PGconn, _]) -> c_int:
    """Returns the file descriptor of the connection's socket.

    Args:
        conn: The connection.

    Returns:
        The descriptor, or -1 if there is none.
    """
    return libpq()._PQsocket(conn)


def PQconsumeInput(conn: MutPointer[PGconn, _]) -> c_int:
    """Reads what the server has sent, without waiting for more.

    Args:
        conn: The connection.

    Returns:
        1 on success, even if there was nothing to read, 0 on error.
    """
    return libpq()._PQconsumeInput(conn)


def PQnotifies(conn: MutPointer[PGconn, _]) -> Optional[MutExternalPointer[PGnotify]]:
    """Removes the oldest notification from those received.

    Args:
        conn: The connection.

    Returns:
        The notification, which must be freed with `PQfreemem`, or NULL if there are none.
    """
    return libpq()._PQnotifies(conn)


def PQsocketPoll(sock: c_int, forRead: c_int, forWrite: c_int, end_time: Int64) -> c_int:
    """Waits until a socket is ready. New in libpq 17.

    Args:
        sock: The socket.
        forRead: Nonzero to wait until it can be read.
        forWrite: Nonzero to wait until it can be written.
        end_time: When to give up, on the clock of `PQgetCurrentTimeUSec`; -1 for never, 0 to not wait at all.

    Returns:
        Greater than 0 if it is ready, 0 after a timeout, -1 on error, with the reason in `errno`.
    """
    return libpq()._PQsocketPoll(sock, forRead, forWrite, end_time)


def PQgetCurrentTimeUSec() -> Int64:
    """Returns the time on the clock `PQsocketPoll` uses. New in libpq 17.

    Returns:
        Microseconds since the Unix epoch.
    """
    return libpq()._PQgetCurrentTimeUSec()
