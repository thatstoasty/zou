"""`ValueRef`: a borrowed SQL value."""
from zou.enums import DataType
from zou.types.from_sql import FromSQLError, InvalidTypeError


@fieldwise_init
struct ArrayRef[origin: ImmOrigin](ImplicitlyCopyable):
    """An array in the text form Postgres uses, such as `{1,2,NULL}`.

    Parameters:
        origin: The origin of the borrowed text.
    """

    var text: StringSpan[Self.origin]
    """The array."""
    var element_type: DataType
    """How zou reads its elements."""


union ValueRef[origin: ImmOrigin](ImplicitlyCopyable, Writable):
    """A non-owning dynamic SQL value, borrowed from a query result or from a Mojo value being bound.

    Parameters:
        origin: The origin of the borrowed memory.
    """

    case null()
    """A SQL NULL value."""
    case boolean(Bool)
    """A `boolean` value."""
    case integer(Int64)
    """A `smallint`, `integer`, `bigint` or `oid` value."""
    case real(Float64)
    """A `real` or `double precision` value."""
    case numeric(StringSpan[Self.origin])
    """A `numeric` value in decimal notation, `NaN` or `[-]Infinity`."""
    case text(StringSpan[Self.origin])
    """A `text` value, or the text form of a type without a case of its own."""
    case blob(Span[Byte, Self.origin])
    """A `bytea` value."""
    case array(ArrayRef[Self.origin])
    """An array. `List` reads its elements."""

    def unsafe_origin_cast[target: ImmOrigin](self) -> ValueRef[target]:
        """Re-labels the origin of the borrowed memory.

        **Unsafe: the compiler cannot check this.** The caller must guarantee the
        memory stays valid for as long as `target` is live. Values that hold no borrowed memory are copied as-is.

        Parameters:
            target: The origin to attach to the borrowed memory.

        Returns:
            The same value, borrowing from `target`.
        """
        match self:
            case .null():
                return ValueRef[target].null()
            case .integer(value):
                return ValueRef[target].integer(value)
            case .real(value):
                return ValueRef[target].real(value)
            case .boolean(value):
                return ValueRef[target].boolean(value)
            case .numeric(value):
                return ValueRef[target].numeric(
                    StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=value.unsafe_ptr().unsafe_origin_cast[target](), length=value.byte_length()
                        )
                    )
                )
            case .text(value):
                return ValueRef[target].text(
                    StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=value.unsafe_ptr().unsafe_origin_cast[target](), length=value.byte_length()
                        )
                    )
                )
            case .blob(value):
                return ValueRef[target].blob(
                    Span(unsafe_ptr=value.unsafe_ptr().unsafe_origin_cast[target](), length=len(value))
                )
            case .array(value):
                return ValueRef[target].array(
                    ArrayRef(
                        StringSpan(
                            unsafe_from_utf8=Span(
                                unsafe_ptr=value.text.unsafe_ptr().unsafe_origin_cast[target](),
                                length=value.text.byte_length(),
                            )
                        ),
                        value.element_type,
                    )
                )

    def data_type(self) -> DataType:
        """Returns which kind of value this is.

        Returns:
            The value's `DataType`.
        """
        match self:
            case .null():
                return DataType.null
            case .boolean(_):
                return DataType.boolean
            case .numeric(_):
                return DataType.numeric
            case .integer(_):
                return DataType.integer
            case .real(_):
                return DataType.float
            case .text(_):
                return DataType.text
            case .blob(_):
                return DataType.blob
            case .array(_):
                return DataType.array

    def type_name(self) -> StaticString:
        """Returns the name of the kind of value this is.

        Returns:
            One of `NULL`, `BOOLEAN`, `INTEGER`, `REAL`, `NUMERIC`, `TEXT` or `BYTEA`.
        """
        return self.data_type().name()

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
                writer.write(value.text)

    def as_bool(self) raises FromSQLError -> Bool:
        """Returns the value as a Bool.

        Returns:
            The value.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .boolean(value):
                return value
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "BOOLEAN"))

    def as_bool_or_null(self) raises FromSQLError -> Optional[Bool]:
        """Returns the value as a Bool, or None if it is NULL.

        Returns:
            The value, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .boolean(value):
                return value
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "BOOLEAN or NULL"))

    def as_string_span(self) raises FromSQLError -> StringSpan[Self.origin]:
        """Borrows the value as text.

        Returns:
            A view of the text.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .text(value):
                return value
            case .numeric(value):
                return value
            case .array(value):
                return value.text
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "TEXT, NUMERIC or ARRAY"))

    def as_string_span_or_null(self) raises FromSQLError -> Optional[StringSpan[Self.origin]]:
        """Borrows the value as text, or None if it is NULL.

        Returns:
            A view of the text, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .text(value):
                return value
            case .numeric(value):
                return value
            case .array(value):
                return value.text
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "TEXT, NUMERIC, ARRAY or NULL"))

    def as_int64(self) raises FromSQLError -> Int64:
        """Returns the value as an Int64.

        A NUMERIC is accepted if it is a whole number, because `sum()` over `bigint` returns one.

        Returns:
            The value.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
            FromSQLError.out_of_range: If a NUMERIC does not fit in an Int64.
            FromSQLError.other: If a NUMERIC is not a whole number.
        """
        match self:
            case .integer(value):
                return value
            case .numeric(value):
                return _numeric_to_integer[DType.int64](value)
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "INTEGER or NUMERIC"))

    def as_int64_or_null(self) raises FromSQLError -> Optional[Int64]:
        """Returns the value as an Int64, or None if it is NULL.

        A NUMERIC is accepted if it is a whole number, because `sum()` over `bigint` returns one.

        Returns:
            The value, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
            FromSQLError.out_of_range: If a NUMERIC does not fit in an Int64.
            FromSQLError.other: If a NUMERIC is not a whole number.
        """
        match self:
            case .integer(value):
                return value
            case .numeric(value):
                return _numeric_to_integer[DType.int64](value)
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "INTEGER or NUMERIC or NULL"))

    def as_float64(self) raises FromSQLError -> Float64:
        """Returns the value as a Float64.

        A NUMERIC is rounded to the nearest Float64, and an INTEGER is converted.

        Returns:
            The value.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
            FromSQLError.other: If a NUMERIC cannot be parsed.
        """
        match self:
            case .real(value):
                return value
            case .numeric(value):
                return _parse_float(value)
            case .integer(value):
                return Float64(value)
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "REAL, NUMERIC or INTEGER"))

    def as_float64_or_null(self) raises FromSQLError -> Optional[Float64]:
        """Returns the value as a Float64, or None if it is NULL.

        A NUMERIC is rounded to the nearest Float64, and an INTEGER is converted.

        Returns:
            The value, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
            FromSQLError.other: If a NUMERIC cannot be parsed.
        """
        match self:
            case .real(value):
                return value
            case .numeric(value):
                return _parse_float(value)
            case .integer(value):
                return Float64(value)
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "REAL, NUMERIC or INTEGER or NULL"))

    def as_blob(self) raises FromSQLError -> Span[Byte, Self.origin]:
        """Borrows the value as bytes.

        Returns:
            A view of the bytes.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .blob(value):
                return value
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "BYTEA"))

    def as_blob_or_null(self) raises FromSQLError -> Optional[Span[Byte, Self.origin]]:
        """Borrows the value as bytes, or None if it is NULL.

        Returns:
            A view of the bytes, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .blob(value):
                return value
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "BYTEA or NULL"))

    def as_bytes(self) raises FromSQLError -> Span[Byte, Self.origin]:
        """Borrows a BYTEA value, or the UTF-8 bytes of a TEXT or NUMERIC value.

        Returns:
            A view of the bytes.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .blob(value):
                return value
            case .text(value):
                return value.as_bytes()
            case .numeric(value):
                return value.as_bytes()
            case .array(value):
                return value.text.as_bytes()
            case _:
                raise FromSQLError.invalid_type(InvalidTypeError(self.data_type(), "BYTEA, TEXT, NUMERIC or ARRAY"))

    def as_bytes_or_null(self) raises FromSQLError -> Optional[Span[Byte, Self.origin]]:
        """Borrows a BYTEA value, or the UTF-8 bytes of a TEXT or NUMERIC value, or None if it is NULL.

        Returns:
            A view of the bytes, or None.

        Raises:
            FromSQLError.invalid_type: If the value has another type.
        """
        match self:
            case .blob(value):
                return value
            case .text(value):
                return value.as_bytes()
            case .numeric(value):
                return value.as_bytes()
            case .array(value):
                return value.text.as_bytes()
            case .null():
                return None
            case _:
                raise FromSQLError.invalid_type(
                    InvalidTypeError(self.data_type(), "BYTEA, TEXT, NUMERIC, ARRAY or NULL")
                )


def _parse_value[
    origin: ImmOrigin, //
](text: StringSpan[origin], type: DataType) raises FromSQLError -> ValueRef[origin]:
    """Reads a value the server has printed.

    Parameters:
        origin: The origin of the text.

    Args:
        text: The value.
        type: How to read it. Not `blob`, which needs decoding, or `array`.

    Returns:
        The value, which borrows the text if it is one.

    Raises:
        FromSQLError: If a floating point value can't be parsed.
    """
    match type:
        case .boolean:
            return ValueRef[origin].boolean(text == "t")
        case .integer:
            return ValueRef[origin].integer(_parse_int64(text))
        case .float:
            return ValueRef[origin].real(_parse_float(text))
        case .numeric:
            return ValueRef[origin].numeric(text)
        case _:
            return ValueRef[origin].text(text)


def _parse_binary[origin: ImmOrigin, //](bytes: Span[Byte, origin], type: DataType) -> ValueRef[origin]:
    """Reads a value in the binary format. Only for the types in `_prefers_binary()`.

    Parameters:
        origin: The origin of the bytes.

    Args:
        bytes: The value.
        type: How to read it.

    Returns:
        The value, which borrows the bytes if it is text or a `bytea`.
    """
    match type:
        case .boolean:
            return ValueRef[origin].boolean(bytes[0] != 0)
        case .integer:
            # Big-endian, of 2, 4 or 8 bytes. Start with the sign.
            var value = Int64(-1) if bytes[0] >= 128 else Int64(0)
            for byte in bytes:
                value = value << 8 | Int64(byte)
            return ValueRef[origin].integer(value)
        case .float:
            var bits = UInt64(0)
            for byte in bytes:
                bits = bits << 8 | UInt64(byte)
            return ValueRef[origin].real(Float64(from_bits=bits))
        case .blob:
            return ValueRef[origin].blob(bytes)
        case _:
            return ValueRef[origin].text(StringSpan(unsafe_from_utf8=bytes))


def _parse_int64(text: StringSpan) -> Int64:
    """Parses an integer printed by the server, which is always well-formed and in range."""
    var bytes = text.as_bytes()
    var negative = bytes[0] == Byte(ord("-"))
    # Accumulate downwards, because Int64.MIN has no positive counterpart.
    var value = Int64(0)
    for i in range(1 if negative else 0, len(bytes)):
        value = value * 10 - Int64(bytes[i] - Byte(ord("0")))
    return value if negative else -value


def _parse_float(text: StringSpan) raises FromSQLError -> Float64:
    try:
        return Float64(text)
    except e:
        raise FromSQLError.other(e^)


def _numeric_to_integer[dtype: DType](text: StringSpan) raises FromSQLError -> Scalar[dtype]:
    """Converts a whole NUMERIC, possibly written with zero decimals such as `6.00`, to an integer.

    Parameters:
        dtype: The integer type.

    Args:
        text: The number.

    Returns:
        The integer.

    Raises:
        FromSQLError.out_of_range: If the number does not fit.
        FromSQLError.other: If it is not a whole number.
    """
    var bytes = text.as_bytes()
    var negative = len(bytes) > 0 and bytes[0] == Byte(ord("-"))
    var i = 1 if negative else 0
    var magnitude = UInt256(0)
    var too_large = False
    while i < len(bytes) and bytes[i] != Byte(ord(".")):
        var digit = bytes[i] - Byte(ord("0"))
        if digit > 9:  # `NaN` or `Infinity`
            raise FromSQLError.other(Error(t"NUMERIC value {text} is not a whole number"))
        # Every integer up to 128 bits is far below this, so nothing overflows.
        if magnitude > UInt256(1) << 200:
            too_large = True
        else:
            magnitude = magnitude * 10 + UInt256(digit)
        i += 1
    for j in range(i + 1, len(bytes)):
        if bytes[j] != Byte(ord("0")):
            raise FromSQLError.other(Error(t"NUMERIC value {text} is not a whole number"))

    var value = Int256(magnitude)
    if negative:
        value = -value
    if too_large or value > Int256(Scalar[dtype].max) or value < Int256(Scalar[dtype].min):
        raise FromSQLError.out_of_range(String(text))
    return value.cast[dtype]()
