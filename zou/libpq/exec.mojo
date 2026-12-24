"""Command execution functions."""
from std.ffi import c_char, c_int
from zou.libpq.api import libpq
from zou.libpq.types import ImmExternalPointer, MutExternalPointer, Oid, PGconn, PGresult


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
    return libpq()._PQclosePrepared(conn, stmtName)
