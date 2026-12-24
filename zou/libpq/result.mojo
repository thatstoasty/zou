"""Query result functions."""
from std.ffi import c_char, c_int, c_size_t, external_call
from zou.libpq.api import libpq
from zou.libpq.types import LIBPQ_LINK_STATIC, ImmExternalPointer, MutExternalPointer, Oid, PGresult


def PQclear(
    res: MutPointer[PGresult, _],
):
    """Frees a result.

    Args:
        res: The result.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQclear", NoneType](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQresultStatus", c_int](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQresultErrorMessage", ImmExternalPointer[c_char]](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQresultErrorField", Optional[ImmExternalPointer[c_char]]](res, fieldcode)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQntuples", c_int](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQnfields", c_int](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQfname", Optional[ImmExternalPointer[c_char]]](res, field_num)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQftype", Oid](res, field_num)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetvalue", ImmExternalPointer[c_char]](res, tup_num, field_num)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetisnull", c_int](res, tup_num, field_num)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQgetlength", c_int](res, tup_num, field_num)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcmdStatus", ImmExternalPointer[c_char]](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQcmdTuples", ImmExternalPointer[c_char]](res)
    else:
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
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQunescapeBytea", Optional[MutExternalPointer[Byte]]](strtext, retbuflen)
    else:
        return libpq()._PQunescapeBytea(strtext, retbuflen)


def PQfreemem(
    ptr: MutPointer[Byte, _],
):
    """Frees memory allocated by libpq.

    Args:
        ptr: The memory.
    """
    comptime if LIBPQ_LINK_STATIC:
        _ = external_call["PQfreemem", NoneType](ptr)
    else:
        _ = libpq()._PQfreemem(ptr)


def PQbinaryTuples(res: ImmPointer[PGresult, _]) -> c_int:
    """Returns whether the values, or the data of a COPY that has started, are in the binary format.

    Args:
        res: The result with a COPY status.

    Returns:
        1 for binary, 0 for any text format.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQbinaryTuples", c_int](res)
    else:
        return libpq()._PQbinaryTuples(res)


def PQftable(res: ImmPointer[PGresult, _], field_num: c_int) -> Oid:
    """Returns the table a column was read from.

    Args:
        res: The result.
        field_num: The 0-based column number.

    Returns:
        The table's OID, or 0 if the column is not simply that of a table.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQftable", Oid](res, field_num)
    else:
        return libpq()._PQftable(res, field_num)


def PQftablecol(res: ImmPointer[PGresult, _], field_num: c_int) -> c_int:
    """Returns which column of its table a column was read from.

    Args:
        res: The result.
        field_num: The 0-based column number.

    Returns:
        The 1-based number of the table's column, or 0 if the column is not simply that of a table.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQftablecol", c_int](res, field_num)
    else:
        return libpq()._PQftablecol(res, field_num)


def PQfmod(res: ImmPointer[PGresult, _], field_num: c_int) -> c_int:
    """Returns the type modifier of a column, such as the length of a `varchar(20)`.

    Args:
        res: The result.
        field_num: The 0-based column number.

    Returns:
        The modifier, whose meaning depends on the type, or -1 if there is none.
    """
    comptime if LIBPQ_LINK_STATIC:
        return external_call["PQfmod", c_int](res, field_num)
    else:
        return libpq()._PQfmod(res, field_num)
