"""Owning wrapper around a libpq result."""
from std.ffi import c_char, c_int, c_size_t
from zou.enums import DataType
from zou.libpq.result import (
    PQclear,
    PQcmdTuples,
    PQfname,
    PQfreemem,
    PQftype,
    PQgetisnull,
    PQgetlength,
    PQgetvalue,
    PQnfields,
    PQntuples,
    PQresultStatus,
    PQunescapeBytea,
)
from zou.libpq.types import MutExternalPointer, Oid, PGresult
from zou.types.from_sql import FromSQLError
from zou.types.value_ref import ValueRef, _parse_float
from zou.util import _c_string


@fieldwise_init
struct Column(Copyable, Writable):
    """A column of a query result."""

    var name: String
    """The column's name."""
    var oid: Oid
    """The OID of the column's type."""

    def data_type(self) -> DataType:
        """Returns how zou reads the column's values.

        Returns:
            The kind of value; never `null`.
        """
        return DataType.from_oid(self.oid)


struct RawResult(Movable):
    """A successful command's result, held in memory in full."""

    var _ptr: MutExternalPointer[PGresult]
    """The libpq result."""
    var row_count: Int
    """The number of rows."""
    var columns: List[Column]
    """The columns, empty for a command that does not return rows."""
    var _blobs: List[List[Byte]]
    """The decoded values of the `bytea` columns, one column after the other. libpq holds them as hex."""
    var _blob_starts: List[Int]
    """For each column, where its values start in `_blobs`, or -1 if it is not a `bytea` column."""

    def __init__(out self, ptr: MutExternalPointer[PGresult]):
        """Takes ownership of a result.

        Args:
            ptr: The result. It must have a success status.
        """
        self._ptr = ptr
        self.row_count = Int(PQntuples(ptr))
        self.columns = List[Column]()
        self._blobs = List[List[Byte]]()
        self._blob_starts = List[Int]()
        for i in range(Int(PQnfields(ptr))):
            var name = PQfname(ptr, c_int(i)).value()
            var column = Column(String(_c_string(name)), PQftype(ptr, c_int(i)))
            var is_blob = column.data_type() == DataType.blob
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

        var text = StringSpan(
            unsafe_from_utf8=Span(
                unsafe_ptr=PQgetvalue(self._ptr, r, c).unsafe_bitcast[Byte](),
                length=Int(PQgetlength(self._ptr, r, c)),
            )
        )
        match self.columns[column].data_type():
            case .boolean:
                return ValueRef[origin_of(self)].boolean(text == "t")
            case .integer:
                return ValueRef[origin_of(self)].integer(_parse_int64(text))
            case .float:
                return ValueRef[origin_of(self)].real(_parse_float(text))
            case .numeric:
                return Ref.numeric(text).unsafe_origin_cast[origin_of(self)]()
            case .blob:
                ref blob = self._blobs[self._blob_starts[column] + row]
                return ValueRef[origin_of(self)].blob(rebind[Span[Byte, origin_of(self)]](Span(blob)))
            case _:
                return Ref.text(text).unsafe_origin_cast[origin_of(self)]()


def _parse_int64(text: StringSpan) -> Int64:
    """Parses an integer printed by the server, which is always well-formed and in range."""
    var bytes = text.as_bytes()
    var negative = bytes[0] == Byte(ord("-"))
    # Accumulate downwards, because Int64.MIN has no positive counterpart.
    var value = Int64(0)
    for i in range(1 if negative else 0, len(bytes)):
        value = value * 10 - Int64(bytes[i] - Byte(ord("0")))
    return value if negative else -value


def _decode_bytea(text: Pointer[c_char, ImmUntrackedOrigin]) -> List[Byte]:
    var length = c_size_t(0)
    guard case .some(ptr) = PQunescapeBytea(text, Pointer(to=length)) else:
        return List[Byte]()  # Only happens when out of memory.
    var bytes = List[Byte](Span(unsafe_ptr=ptr, length=Int(length)))
    PQfreemem(ptr)
    return bytes^
