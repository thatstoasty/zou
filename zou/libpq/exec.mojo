"""Command execution functions."""
from std.ffi import c_char, c_int, external_call
from zou.libpq.api import libpq
from zou.libpq.types import LIBPQ_LINK_STATIC, ImmExternalPointer, MutExternalPointer, Oid, PGconn, PGresult


def PQexec(
    conn: MutPointer[PGconn, _],
    query: ImmPointer[c_char, _],
) -> Optional[MutExternalPointer[PGresult]]:
    """Runs SQL with the simple query protocol, which allows several commands at once.

    Args:
        conn: The connection.
        query: One or more SQL commands.

    Returns:
        The result of the last command run, or NULL if out of memory or the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQexec", Optional[MutExternalPointer[PGresult]]](conn, query)
    else:
        return libpq()._PQexec(conn, query)


def PQexecParams(
    conn: MutPointer[PGconn, _],
    command: ImmPointer[c_char, _],
    nParams: c_int,
    paramTypes: Optional[ImmExternalPointer[Oid]],
    paramValues: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    paramLengths: ImmPointer[c_int, _],
    paramFormats: ImmPointer[c_int, _],
    resultFormat: c_int,
) -> Optional[MutExternalPointer[PGresult]]:
    """Runs a single SQL command with separately passed parameters.

    Args:
        conn: The connection.
        command: A single SQL command.
        nParams: The number of parameters.
        paramTypes: Parameter type OIDs, or NULL to let the server infer them.
        paramValues: Parameter values; NULL entries are SQL NULLs.
        paramLengths: Lengths of the binary-format values.
        paramFormats: 0 for text and 1 for binary, per parameter.
        resultFormat: 0 for text results and 1 for binary.

    Returns:
        The result, or NULL if out of memory or the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQexecParams", Optional[MutExternalPointer[PGresult]]](
            conn, command, nParams, paramTypes, paramValues, paramLengths, paramFormats, resultFormat
        )
    else:
        return libpq()._PQexecParams(
            conn, command, nParams, paramTypes, paramValues, paramLengths, paramFormats, resultFormat
        )


def PQprepare(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
    query: ImmPointer[c_char, _],
    nParams: c_int,
    paramTypes: Optional[ImmExternalPointer[Oid]],
) -> Optional[MutExternalPointer[PGresult]]:
    """Creates a named prepared statement.

    Args:
        conn: The connection.
        stmtName: The name to give the statement.
        query: A single SQL command.
        nParams: The number of entries in `paramTypes`.
        paramTypes: Parameter type OIDs, or NULL to let the server infer them.

    Returns:
        A result saying whether it worked, or NULL if out of memory or the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQprepare", Optional[MutExternalPointer[PGresult]]](
            conn, stmtName, query, nParams, paramTypes
        )
    else:
        return libpq()._PQprepare(conn, stmtName, query, nParams, paramTypes)


def PQexecPrepared(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
    nParams: c_int,
    paramValues: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    paramLengths: ImmPointer[c_int, _],
    paramFormats: ImmPointer[c_int, _],
    resultFormat: c_int,
) -> Optional[MutExternalPointer[PGresult]]:
    """Runs a prepared statement.

    Args:
        conn: The connection.
        stmtName: The name of the statement.
        nParams: The number of parameters.
        paramValues: Parameter values; NULL entries are SQL NULLs.
        paramLengths: Lengths of the binary-format values.
        paramFormats: 0 for text and 1 for binary, per parameter.
        resultFormat: 0 for text results and 1 for binary.

    Returns:
        The result, or NULL if out of memory or the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQexecPrepared", Optional[MutExternalPointer[PGresult]]](
            conn, stmtName, nParams, paramValues, paramLengths, paramFormats, resultFormat
        )
    else:
        return libpq()._PQexecPrepared(conn, stmtName, nParams, paramValues, paramLengths, paramFormats, resultFormat)


def PQdescribePrepared(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
) -> Optional[MutExternalPointer[PGresult]]:
    """Asks the server for a prepared statement's parameter types and result columns.

    Args:
        conn: The connection.
        stmtName: The name of the statement.

    Returns:
        A result with column metadata but no rows, or NULL if the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQdescribePrepared", Optional[MutExternalPointer[PGresult]]](conn, stmtName)
    else:
        return libpq()._PQdescribePrepared(conn, stmtName)


def PQclosePrepared(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
) -> Optional[MutExternalPointer[PGresult]]:
    """Closes a prepared statement. Unlike `DEALLOCATE`, this works in an aborted transaction. New in libpq 17.

    Args:
        conn: The connection.
        stmtName: The name of the statement.

    Returns:
        A result saying whether it worked, or NULL if the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQclosePrepared", Optional[MutExternalPointer[PGresult]]](conn, stmtName)
    else:
        return libpq()._PQclosePrepared(conn, stmtName)


def PQsendQueryParams(
    conn: MutPointer[PGconn, _],
    command: ImmPointer[c_char, _],
    nParams: c_int,
    paramTypes: Optional[ImmExternalPointer[Oid]],
    paramValues: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    paramLengths: ImmPointer[c_int, _],
    paramFormats: ImmPointer[c_int, _],
    resultFormat: c_int,
) -> c_int:
    """Sends a single SQL command with separately passed parameters, without waiting for its result.

    Args:
        conn: The connection.
        command: A single SQL command.
        nParams: The number of parameters.
        paramTypes: Parameter type OIDs, or NULL to let the server infer them.
        paramValues: Parameter values; NULL entries are SQL NULLs.
        paramLengths: Lengths of the binary-format values.
        paramFormats: 0 for text and 1 for binary, per parameter.
        resultFormat: 0 for text results and 1 for binary.

    Returns:
        1 if the command was sent, 0 if not. Read its results with `PQgetResult`.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsendQueryParams", c_int](
            conn, command, nParams, paramTypes, paramValues, paramLengths, paramFormats, resultFormat
        )
    else:
        return libpq()._PQsendQueryParams(
            conn, command, nParams, paramTypes, paramValues, paramLengths, paramFormats, resultFormat
        )


def PQsendQueryPrepared(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
    nParams: c_int,
    paramValues: ImmPointer[Optional[ImmPointer[c_char, ImmUntrackedOrigin]], _],
    paramLengths: ImmPointer[c_int, _],
    paramFormats: ImmPointer[c_int, _],
    resultFormat: c_int,
) -> c_int:
    """Runs a prepared statement without waiting for its result.

    Args:
        conn: The connection.
        stmtName: The name of the statement.
        nParams: The number of parameters.
        paramValues: Parameter values; NULL entries are SQL NULLs.
        paramLengths: Lengths of the binary-format values.
        paramFormats: 0 for text and 1 for binary, per parameter.
        resultFormat: 0 for text results and 1 for binary.

    Returns:
        1 if the command was sent, 0 if not. Read its results with `PQgetResult`.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsendQueryPrepared", c_int](
            conn, stmtName, nParams, paramValues, paramLengths, paramFormats, resultFormat
        )
    else:
        return libpq()._PQsendQueryPrepared(
            conn, stmtName, nParams, paramValues, paramLengths, paramFormats, resultFormat
        )


def PQsetChunkedRowsMode(conn: MutPointer[PGconn, _], chunkSize: c_int) -> c_int:
    """Makes `PQgetResult` return the rows of the command just sent in chunks. New in libpq 17.

    Args:
        conn: The connection.
        chunkSize: The maximum number of rows per result.

    Returns:
        1 if the mode was set, 0 if this was not called right after sending a command.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsetChunkedRowsMode", c_int](conn, chunkSize)
    else:
        return libpq()._PQsetChunkedRowsMode(conn, chunkSize)


def PQgetResult(conn: MutPointer[PGconn, _]) -> Optional[MutExternalPointer[PGresult]]:
    """Waits for the next result of a command that was sent.

    Args:
        conn: The connection.

    Returns:
        The next result, or NULL once the command is done and the connection is ready for another one.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetResult", Optional[MutExternalPointer[PGresult]]](conn)
    else:
        return libpq()._PQgetResult(conn)


def PQputCopyData(conn: MutPointer[PGconn, _], buffer: ImmPointer[Byte, _], nbytes: c_int) -> c_int:
    """Sends data to the server during a COPY to it.

    Args:
        conn: The connection.
        buffer: The data. It need not end at the end of a row.
        nbytes: The length of the data.

    Returns:
        1 if the data was sent or queued, -1 on error. An error in the data itself is only reported at the end.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQputCopyData", c_int](conn, buffer, nbytes)
    else:
        return libpq()._PQputCopyData(conn, buffer, nbytes)


def PQputCopyEnd(conn: MutPointer[PGconn, _], errormsg: Optional[ImmExternalPointer[c_char]]) -> c_int:
    """Ends a COPY to the server. Read its result with `PQgetResult` afterwards.

    Args:
        conn: The connection.
        errormsg: NULL to finish the COPY, or a message to make it fail with.

    Returns:
        1 if the end was sent or queued, -1 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQputCopyEnd", c_int](conn, errormsg)
    else:
        return libpq()._PQputCopyEnd(conn, errormsg)


def PQgetCopyData(
    conn: MutPointer[PGconn, _], buffer: MutPointer[Optional[MutExternalPointer[Byte]], _], is_async: c_int
) -> c_int:
    """Receives data during a COPY from the server.

    Args:
        conn: The connection.
        buffer: Set to the data, which must be freed with `PQfreemem`, or to NULL if there is none.
        is_async: Nonzero to return 0 instead of waiting for data.

    Returns:
        The length of the data, -1 once the COPY is done (its result then follows), or -2 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetCopyData", c_int](conn, buffer, is_async)
    else:
        return libpq()._PQgetCopyData(conn, buffer, is_async)


def PQclosePortal(conn: MutPointer[PGconn, _], portal: ImmPointer[c_char, _]) -> Optional[MutExternalPointer[PGresult]]:
    """Closes a cursor. Unlike `CLOSE`, this works in a failed transaction, and it is no error if there is no such cursor. New in libpq 17.

    Args:
        conn: The connection.
        portal: The name of the cursor.

    Returns:
        The result, or NULL if the command could not be sent.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQclosePortal", Optional[MutExternalPointer[PGresult]]](conn, portal)
    else:
        return libpq()._PQclosePortal(conn, portal)


def PQsendPrepare(
    conn: MutPointer[PGconn, _],
    stmtName: ImmPointer[c_char, _],
    query: ImmPointer[c_char, _],
    nParams: c_int,
    paramTypes: Optional[ImmExternalPointer[Oid]],
) -> c_int:
    """Creates a prepared statement without waiting for the result.

    Args:
        conn: The connection.
        stmtName: The name for the statement.
        query: The SQL.
        nParams: The number of types in `paramTypes`.
        paramTypes: The OIDs of the parameter types, or NULL to let the server infer them.

    Returns:
        1 if the command was sent, 0 if not.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQsendPrepare", c_int](conn, stmtName, query, nParams, paramTypes)
    else:
        return libpq()._PQsendPrepare(conn, stmtName, query, nParams, paramTypes)


def PQenterPipelineMode(conn: MutPointer[PGconn, _]) -> c_int:
    """Makes it possible to send commands without reading the results of those before them.

    Args:
        conn: The connection.

    Returns:
        1 on success, 0 if the connection is not idle.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQenterPipelineMode", c_int](conn)
    else:
        return libpq()._PQenterPipelineMode(conn)


def PQexitPipelineMode(conn: MutPointer[PGconn, _]) -> c_int:
    """Leaves pipeline mode.

    Args:
        conn: The connection.

    Returns:
        1 on success, 0 if there are still results to read.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQexitPipelineMode", c_int](conn)
    else:
        return libpq()._PQexitPipelineMode(conn)


def PQpipelineSync(conn: MutPointer[PGconn, _]) -> c_int:
    """Ends a pipeline's segment and sends everything that is still in the buffer.

    Args:
        conn: The connection.

    Returns:
        1 on success, 0 on error.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQpipelineSync", c_int](conn)
    else:
        return libpq()._PQpipelineSync(conn)


def PQpipelineStatus(conn: MutPointer[PGconn, _]) -> c_int:
    """Returns whether the connection is in pipeline mode.

    Args:
        conn: The connection.

    Returns:
        `PQ_PIPELINE_OFF` if not, and another number if it is.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQpipelineStatus", c_int](conn)
    else:
        return libpq()._PQpipelineStatus(conn)
