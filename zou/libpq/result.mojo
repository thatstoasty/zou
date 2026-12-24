"""Query result functions."""
from std.ffi import c_char, c_int, c_size_t
from zou.libpq.api import libpq
from zou.libpq.types import ImmExternalPointer, MutExternalPointer, Oid, PGresult


def PQclear(
    res: MutPointer[PGresult, _],
):
    """Frees a result.

    Args:
        res: The result.
    """
    _ = libpq()._PQclear(res)


def PQresultStatus(
    res: ImmPointer[PGresult, _],
) -> c_int:
    """Returns the status of a result.

    Args:
        res: The result.

    Returns:
        A `PGRES_*` code.
    """
    return libpq()._PQresultStatus(res)


def PQresultErrorMessage(
    res: ImmPointer[PGresult, _],
) -> ImmExternalPointer[c_char]:
    """Returns the error message of a failed command.

    Args:
        res: The result.

    Returns:
        The message, empty if there was no error. Owned by the result.
    """
    return libpq()._PQresultErrorMessage(res)


def PQresultErrorField(
    res: ImmPointer[PGresult, _],
    fieldcode: c_int,
) -> Optional[ImmExternalPointer[c_char]]:
    """Returns one field of the error report of a failed command.

    Args:
        res: The result.
        fieldcode: A `PG_DIAG_*` code.

    Returns:
        The field, or NULL if the report does not have it. Owned by the result.
    """
    return libpq()._PQresultErrorField(res, fieldcode)


def PQntuples(
    res: ImmPointer[PGresult, _],
) -> c_int:
    """Returns the number of rows.

    Args:
        res: The result.

    Returns:
        The number of rows.
    """
    return libpq()._PQntuples(res)


def PQnfields(
    res: ImmPointer[PGresult, _],
) -> c_int:
    """Returns the number of columns.

    Args:
        res: The result.

    Returns:
        The number of columns.
    """
    return libpq()._PQnfields(res)


def PQfname(
    res: ImmPointer[PGresult, _],
    field_num: c_int,
) -> Optional[ImmExternalPointer[c_char]]:
    """Returns a column's name.

    Args:
        res: The result.
        field_num: The 0-based column.

    Returns:
        The name, or NULL if the column is out of range. Owned by the result.
    """
    return libpq()._PQfname(res, field_num)


def PQftype(
    res: ImmPointer[PGresult, _],
    field_num: c_int,
) -> Oid:
    """Returns the OID of a column's type.

    Args:
        res: The result.
        field_num: The 0-based column.

    Returns:
        The OID.
    """
    return libpq()._PQftype(res, field_num)


def PQgetvalue(
    res: ImmPointer[PGresult, _],
    tup_num: c_int,
    field_num: c_int,
) -> ImmExternalPointer[c_char]:
    """Returns a value. It is NUL-terminated, but binary values can contain NULs too.

    Args:
        res: The result.
        tup_num: The 0-based row.
        field_num: The 0-based column.

    Returns:
        The value, empty for a SQL NULL. Owned by the result.
    """
    return libpq()._PQgetvalue(res, tup_num, field_num)


def PQgetisnull(
    res: ImmPointer[PGresult, _],
    tup_num: c_int,
    field_num: c_int,
) -> c_int:
    """Tests whether a value is a SQL NULL.

    Args:
        res: The result.
        tup_num: The 0-based row.
        field_num: The 0-based column.

    Returns:
        1 if it is NULL, otherwise 0.
    """
    return libpq()._PQgetisnull(res, tup_num, field_num)


def PQgetlength(
    res: ImmPointer[PGresult, _],
    tup_num: c_int,
    field_num: c_int,
) -> c_int:
    """Returns the length of a value.

    Args:
        res: The result.
        tup_num: The 0-based row.
        field_num: The 0-based column.

    Returns:
        The length in bytes, without the terminating NUL.
    """
    return libpq()._PQgetlength(res, tup_num, field_num)


def PQcmdStatus(
    res: MutPointer[PGresult, _],
) -> ImmExternalPointer[c_char]:
    """Returns the command tag, e.g. `INSERT 0 1`.

    Args:
        res: The result.

    Returns:
        The tag. Owned by the result.
    """
    return libpq()._PQcmdStatus(res)


def PQcmdTuples(
    res: MutPointer[PGresult, _],
) -> ImmExternalPointer[c_char]:
    """Returns the number of rows affected by the command.

    Args:
        res: The result.

    Returns:
        The number as text, empty for commands that do not have one. Owned by the result.
    """
    return libpq()._PQcmdTuples(res)


def PQunescapeBytea(
    strtext: ImmPointer[c_char, _],
    retbuflen: MutPointer[c_size_t, _],
) -> Optional[MutExternalPointer[Byte]]:
    """Decodes the text form of a bytea value.

    Args:
        strtext: The text form of a bytea value.
        retbuflen: Receives the number of bytes.

    Returns:
        The bytes, which must be freed with `PQfreemem`, or NULL on failure.
    """
    return libpq()._PQunescapeBytea(strtext, retbuflen)


def PQfreemem(
    ptr: MutPointer[Byte, _],
):
    """Frees memory allocated by libpq.

    Args:
        ptr: The memory.
    """
    _ = libpq()._PQfreemem(ptr)


def PQbinaryTuples(res: ImmPointer[PGresult, _]) -> c_int:
    """Returns whether a COPY that has started uses the binary format.

    Args:
        res: The result with a COPY status.

    Returns:
        1 for binary, 0 for any text format.
    """
    return libpq()._PQbinaryTuples(res)
