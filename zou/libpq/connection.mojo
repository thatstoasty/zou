"""Connection control and status functions."""
from std.ffi import c_char, c_int, external_call
from zou.libpq.api import libpq
from zou.libpq.types import LIBPQ_LINK_STATIC, ImmExternalPointer, MutExternalPointer, PGconn, PGnotify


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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQconnectdbParams", Optional[MutExternalPointer[PGconn]]](keywords, values, expand_dbname)
    else:
        return libpq()._PQconnectdbParams(keywords, values, expand_dbname)


def PQfinish(
    conn: MutPointer[PGconn, _],
):
    """Closes a connection and frees it.

    Args:
        conn: The connection.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQfinish", NoneType](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQstatus", c_int](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQtransactionStatus", c_int](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQerrorMessage", ImmExternalPointer[c_char]](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQserverVersion", c_int](conn)
    else:
        return libpq()._PQserverVersion(conn)


def PQlibVersion() -> c_int:
    """Returns the version of the loaded libpq, e.g. `180004` for 18.4.

    Returns:
        The version number.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQlibVersion", c_int]()
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQdb", Optional[ImmExternalPointer[c_char]]](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsetNoticeReceiver", Optional[MutExternalPointer[NoneType]]](conn, proc, arg)
    else:
        return libpq()._PQsetNoticeReceiver(conn, proc, arg)


def PQreset(conn: MutPointer[PGconn, _]):
    """Closes the connection to the server and opens a new one with the same options, blocking until done.

    Args:
        conn: The connection.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQreset", NoneType](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQpingParams", c_int](keywords, values, expand_dbname)
    else:
        return libpq()._PQpingParams(keywords, values, expand_dbname)


def PQsocket(conn: MutPointer[PGconn, _]) -> c_int:
    """Returns the file descriptor of the connection's socket.

    Args:
        conn: The connection.

    Returns:
        The descriptor, or -1 if there is none.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsocket", c_int](conn)
    else:
        return libpq()._PQsocket(conn)


def PQconsumeInput(conn: MutPointer[PGconn, _]) -> c_int:
    """Reads what the server has sent, without waiting for more.

    Args:
        conn: The connection.

    Returns:
        1 on success, even if there was nothing to read, 0 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQconsumeInput", c_int](conn)
    else:
        return libpq()._PQconsumeInput(conn)


def PQnotifies(conn: MutPointer[PGconn, _]) -> Optional[MutExternalPointer[PGnotify]]:
    """Removes the oldest notification from those received.

    Args:
        conn: The connection.

    Returns:
        The notification, which must be freed with `PQfreemem`, or NULL if there are none.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQnotifies", Optional[MutExternalPointer[PGnotify]]](conn)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsocketPoll", c_int](sock, forRead, forWrite, end_time)
    else:
        return libpq()._PQsocketPoll(sock, forRead, forWrite, end_time)


def PQgetCurrentTimeUSec() -> Int64:
    """Returns the time on the clock `PQsocketPoll` uses. New in libpq 17.

    Returns:
        Microseconds since the Unix epoch.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetCurrentTimeUSec", Int64]()
    else:
        return libpq()._PQgetCurrentTimeUSec()


def PQconnectStartParams(
    keywords: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    values: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    expand_dbname: c_int,
) -> Optional[MutExternalPointer[PGconn]]:
    """Starts to open a connection. `PQconnectPoll` carries on.

    Args:
        keywords: NULL-terminated array of option names.
        values: NULL-terminated array of option values.
        expand_dbname: Nonzero to expand a `dbname` value that is a connection string.

    Returns:
        The connection, which must be passed to `PQfinish` even if it failed, or NULL if out of memory.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQconnectStartParams", Optional[MutExternalPointer[PGconn]]](
            keywords, values, expand_dbname
        )
    else:
        return libpq()._PQconnectStartParams(keywords, values, expand_dbname)


def PQconnectPoll(conn: MutPointer[PGconn, _]) -> c_int:
    """Does the next step of opening a connection. Only call it when the socket is ready for what it asked for last.

    Args:
        conn: The connection.

    Returns:
        A `PGRES_POLLING_*` code. The socket can have changed.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQconnectPoll", c_int](conn)
    else:
        return libpq()._PQconnectPoll(conn)


def PQisBusy(conn: MutPointer[PGconn, _]) -> c_int:
    """Returns whether `PQgetResult` would wait. Call `PQconsumeInput` first.

    Args:
        conn: The connection.

    Returns:
        1 if it would wait, otherwise 0.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQisBusy", c_int](conn)
    else:
        return libpq()._PQisBusy(conn)


def PQflush(conn: MutPointer[PGconn, _]) -> c_int:
    """Sends what is still in the buffer, in nonblocking mode only as much as the socket takes.

    Args:
        conn: The connection.

    Returns:
        0 if everything has been sent, 1 if not, -1 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQflush", c_int](conn)
    else:
        return libpq()._PQflush(conn)


def PQsetnonblocking(conn: MutPointer[PGconn, _], arg: c_int) -> c_int:
    """Sets whether sending waits until the socket takes everything.

    Args:
        conn: The connection.
        arg: 1 for nonblocking mode, 0 for blocking mode.

    Returns:
        0 on success, -1 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsetnonblocking", c_int](conn, arg)
    else:
        return libpq()._PQsetnonblocking(conn, arg)
