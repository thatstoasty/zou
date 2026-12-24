"""Owning wrapper around a libpq result."""
from std.ffi import c_int
from zou.enums import DataType
from zou.libpq.result import (
    PQbinaryTuples,
    PQclear,
    PQcmdTuples,
    PQfmod,
    PQfname,
    PQftable,
    PQftablecol,
    PQftype,
    PQgetisnull,
    PQgetlength,
    PQgetvalue,
    PQnfields,
    PQntuples,
    PQresultStatus,
)
from zou.libpq.types import MutExternalPointer, Oid, PGresult
from zou.oid import (
    BOOL_OID,
    BPCHAR_OID,
    BYTEA_OID,
    FLOAT8_OID,
    INT2_OID,
    INT4_OID,
    INT8_OID,
    JSON_OID,
    NAME_OID,
    TEXT_OID,
    VARCHAR_OID,
)
from zou.types.from_sql import FromSQLError
from zou.types.value_ref import ArrayRef, ValueRef, _parse_binary, _parse_value
from zou.util import _c_string, _decode_bytea


@fieldwise_init
struct Column(Copyable, Writable):
    """A column of a query result."""

    var name: String
    """The column's name."""
    var oid: Oid
    """The OID of the column's type."""
    var table_oid: Oid
    """The OID of the table or view the column is read from, or 0 for an expression."""
    var table_column: Int
    """The number of the column in that table, starting with 1, or 0 for an expression."""
    var type_modifier: Int32
    """What is in parentheses in the type, such as the length of a `varchar(20)`, encoded in a way that depends on the
    type, or -1."""

    def data_type(self) -> DataType:
        """Returns how zou reads the column's values.

        Returns:
            The kind of value; never `null`.
        """
        return DataType.from_oid(self.oid)


def _prefers_binary(columns: List[Column]) -> Bool:
    """Returns whether to ask for results in the binary format, which is faster to read for some types.

    The format applies to all columns, so it is only possible if zou can read each of them in binary, and only used if
    that gives the same value as the text does. That excludes `real`, whose text `0.1` is not the `Float64` nearest to
    its binary value, and `numeric`, dates and others, which are read as text.

    Args:
        columns: The columns of the result.

    Returns:
        True if binary is possible and helps.
    """
    var helps = False
    for column in columns:
        var oid = column.oid
        if oid in (INT2_OID, INT4_OID, INT8_OID, FLOAT8_OID, BOOL_OID, BYTEA_OID):
            helps = True
        elif oid not in (TEXT_OID, VARCHAR_OID, BPCHAR_OID, NAME_OID, JSON_OID):
            return False
    return helps


struct RawResult(Movable):
    """A successful command's result, held in memory in full."""

    var _ptr: MutExternalPointer[PGresult]
    """The libpq result."""
    var row_count: Int
    """The number of rows."""
    var columns: List[Column]
    """The columns, empty for a command that does not return rows."""
    var _is_binary: Bool
    """Whether the values are in the binary format. See `_prefers_binary()`."""
    var _blobs: List[List[Byte]]
    """The decoded values of the `bytea` columns in a text result, one column after the other. libpq holds them as hex."""
    var _blob_starts: List[Int]
    """For each column, where its values start in `_blobs`, or -1 if they are not there."""

    def __init__(out self, ptr: MutExternalPointer[PGresult]):
        """Takes ownership of a result.

        Args:
            ptr: The result. It must have a success status.
        """
        self._ptr = ptr
        self.row_count = Int(PQntuples(ptr))
        self.columns = List[Column]()
        self._is_binary = PQbinaryTuples(ptr) != 0
        self._blobs = List[List[Byte]]()
        self._blob_starts = List[Int]()
        for i in range(Int(PQnfields(ptr))):
            var name = PQfname(ptr, c_int(i)).value()
            var column = Column(
                String(_c_string(name)),
                PQftype(ptr, c_int(i)),
                PQftable(ptr, c_int(i)),
                Int(PQftablecol(ptr, c_int(i))),
                PQfmod(ptr, c_int(i)),
            )
            var is_blob = column.data_type() == DataType.blob and not self._is_binary
            self.columns.append(column^)
            self._blob_starts.append(len(self._blobs) if is_blob else -1)
            if is_blob:
                for row in range(self.row_count):
                    self._blobs.append(_decode_bytea(PQgetvalue(ptr, c_int(row), c_int(i))))

    def __deinit__(deinit self):
        """Frees the result."""
        PQclear(self._ptr)

    def status(self) -> c_int:
        """Returns the status of the result.

        Returns:
            A `PGRES_*` code.
        """
        return PQresultStatus(self._ptr)

    def affected_rows(self) -> Int64:
        """Returns the number of rows the command inserted, updated, deleted or returned.

        Returns:
            The number of rows, or 0 for commands that don't report one.
        """
        var count = Int64(0)
        for c in _c_string(PQcmdTuples(self._ptr)).as_bytes():
            count = count * 10 + Int64(c - Byte(ord("0")))
        return count

    def value_ref(self, row: Int, column: Int) raises FromSQLError -> ValueRef[origin_of(self)]:
        """Reads a value, without copying it if it is text or bytes.

        Args:
            row: The 0-based row. Must be in range.
            column: The 0-based column. Must be in range.

        Returns:
            The value, borrowed from this result.

        Raises:
            FromSQLError: If a floating point value cannot be parsed.
        """
        comptime Ref = ValueRef[ImmUntrackedOrigin]
        var r = c_int(row)
        var c = c_int(column)
        if PQgetisnull(self._ptr, r, c) != 0:
            return ValueRef[origin_of(self)].null()

        var bytes = Span(
            unsafe_ptr=PQgetvalue(self._ptr, r, c).unsafe_bitcast[Byte](),
            length=Int(PQgetlength(self._ptr, r, c)),
        )
        if self._is_binary:
            return _parse_binary(bytes, self.columns[column].data_type()).unsafe_origin_cast[origin_of(self)]()
        var text = StringSpan(unsafe_from_utf8=bytes)
        match self.columns[column].data_type():
            case .blob:
                ref blob = self._blobs[self._blob_starts[column] + row]
                return ValueRef[origin_of(self)].blob(rebind[Span[Byte, origin_of(self)]](Span(blob)))
            case .array:
                var element_type = DataType.of_elements(self.columns[column].oid).value()
                return Ref.array(ArrayRef(text, element_type)).unsafe_origin_cast[origin_of(self)]()
            case _:
                return _parse_value(text, self.columns[column].data_type()).unsafe_origin_cast[origin_of(self)]()
