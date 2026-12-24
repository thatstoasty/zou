"""Owning counterpart to `ValueRef`.

`ValueRef` borrows memory owned by a query result (or by the Mojo value being bound),
so it can only ever describe data that already exists somewhere. `Value` owns
its payload instead, which is what makes it possible to bind a type whose SQL
representation has to be *computed* — a date formatted as ISO text, a UUID, an
enum rendered as a string — where there is no existing buffer to point at.

See `zou.types.to_sql.ToSQLOutput`, which is the enum a `ToSQL`
implementation returns to choose between borrowing and owning.
"""
from zou.enums import DataType
from zou.types.value_ref import ArrayRef, ValueRef


union Value(Copyable, Defaultable, Writable):
    """An owning dynamic SQL value.

    This mirrors `ValueRef`, but every payload is owned rather than borrowed,
    so a `Value` stays valid independently of any result or source buffer.

    Use `Value()` for NULL at runtime. `Value.null` is a comptime value, and
    since `Value` is not `ImplicitlyCopyable` it cannot be used as a runtime
    value directly; `match` arms such as `case .null:` are unaffected.
    """

    case null()
    """An owned SQL NULL value."""
    case boolean(Bool)
    """An owned `boolean` value."""
    case integer(Int64)
    """An owned integer value."""
    case real(Float64)
    """An owned floating point value."""
    case numeric(String)
    """An owned `numeric` value in decimal notation."""
    case text(String)
    """An owned text value. Works for any Postgres type, written the way the server expects it."""
    case blob(List[Byte])
    """An owned `bytea` value."""
    case array(String)
    """An owned array in the text form Postgres reads, such as `{1,2,NULL}`."""

    def __init__(out self):
        """Creates a SQL NULL value.

        `Defaultable` can't be derived for a `union`, so it is defined explicitly.
        """
        self = Self.null()

    def as_ref(self) -> ValueRef[origin_of(self)]:
        """Borrows this value.

        Returns:
            The same value, without copying text or bytes.
        """
        match self:
            case .null():
                return ValueRef[origin_of(self)].null()
            case .boolean(value):
                return ValueRef[origin_of(self)].boolean(value)
            case .integer(value):
                return ValueRef[origin_of(self)].integer(value)
            case .real(value):
                return ValueRef[origin_of(self)].real(value)
            case .numeric(value):
                return ValueRef.numeric(StringSpan(value)).unsafe_origin_cast[origin_of(self)]()
            case .text(value):
                return ValueRef.text(StringSpan(value)).unsafe_origin_cast[origin_of(self)]()
            case .blob(value):
                return ValueRef.blob(Span(value)).unsafe_origin_cast[origin_of(self)]()
            case .array(value):
                return ValueRef.array(ArrayRef(StringSpan(value), DataType.text)).unsafe_origin_cast[origin_of(self)]()

    def write_to(self, mut writer: Some[Writer]):
        """Write the string representation of the SQL value to the given writer.

        This method provides a way to serialize the SQL value into a human-readable
        format, suitable for logging or debugging purposes.

        Args:
            writer: The writer to which the string representation will be written.
        """
        match self:
            case .null():
                writer.write("NULL")
            case .boolean(value):
                writer.write(value)
            case .numeric(value):
                writer.write(value)
            case .integer(value):
                writer.write(value)
            case .real(value):
                writer.write(value)
            case .text(value):
                writer.write(value)
            case .blob(value):
                writer.write("BYTEA(", len(value), " bytes)")
            case .array(value):
                writer.write(value)
