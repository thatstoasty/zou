"""`FromSQL` trait: Postgres → Mojo type conversion for reading columns."""
from std.builtin.rebind import downcast
from std.sys import size_of
from zou.enums import DataType
from zou.types.array import _ArrayReader
from zou.types.value_ref import ValueRef, _numeric_to_integer


@fieldwise_init
struct InvalidTypeError(Copyable, Writable):
    """A Postgres value's type cannot be converted to the requested Mojo type."""

    var actual: DataType
    """The type of the value that was read."""
    var expected: StaticString
    """The types the conversion accepts, e.g. `"INTEGER"` or `"REAL, NUMERIC or INTEGER"`."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes a description of the mismatch, e.g. `value is TEXT, expected INTEGER`.

        Args:
            writer: The writer to write to.
        """
        writer.write("value is ", self.actual.name(), ", expected ", self.expected)


union FromSQLError(Copyable, Writable):
    """Why a Postgres value could not be converted to the requested Mojo type.

    Raised by `FromSQL` initializers and the `ValueRef.as_*` accessors. It carries
    no column information: `Row.get` wraps it in a `ColumnConversionError` that does.
    """

    case invalid_type(InvalidTypeError)
    """Error when a value is requested, but its type
    cannot be converted to the requested Mojo type."""

    case out_of_range(String)
    """Error when an integer does not fit in the requested type. Holds the number."""

    case other(Error)
    """An error case available for implementors of the [`FromSql`] trait."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .invalid_type(e):
                e.write_to(writer)
            case .out_of_range(number):
                writer.write(number, " is out of range for the requested type")
            case .other(e):
                e.write_to(writer)


trait FromSQL(Movable):
    """A trait for types that can be constructed from a SQL value."""

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError: If the value cannot be converted to the type.
        """
        ...


__extension Optional(FromSQL):
    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError.invalid_type: If the value cannot be converted to the type.
        """
        # Assert T conforms to FromSQL at compile time.
        # Then that enables us to safely downcast the value to T and call its FromSQL initializer.
        # We rely on the that initializer to properly construct itself from the value.
        comptime assert conforms_to(Self.T, FromSQL), String(
            "Optional can only be used with types that implement `FromSQL`. ",
            reflect[Self.T].name(),
            " does not implement `FromSQL`.",
        )
        match value:
            case .null():
                self = None
            case _:
                self = downcast[Self.T, FromSQL](value)


__extension String(FromSQL):
    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError.invalid_type: If the value cannot be converted to the type.
        """
        self = Self(value.as_string_span())


__extension Bool(FromSQL):
    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError.invalid_type: If the value cannot be converted to the type.
        """
        # An INTEGER is accepted because schemas ported from Postgres often store booleans that way.
        match value:
            case .integer(v):
                self = v != 0
            case _:
                self = value.as_bool()


__extension NoneType(FromSQL):
    def __init__(out self, value: ValueRef):
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.
        """
        self = None


__extension SIMD(FromSQL):
    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError.invalid_type: If the value cannot be converted to the type.
            FromSQLError.out_of_range: If the value cannot be stored in the provided type.
            FromSQLError.other: If an integer is requested and a NUMERIC is not a whole number.
        """
        comptime assert Self.length == 1, "Only SIMD vectors of size 1 can be constructed from SQL parameters"
        comptime float_types = [DType.float16, DType.float32, DType.float64]
        comptime int_types = [
            DType.int,
            DType.int8,
            DType.int16,
            DType.int32,
            DType.int64,
            DType.int128,
            DType.uint,
            DType.uint8,
            DType.uint16,
            DType.uint32,
            DType.uint64,
            DType.uint128,
        ]
        comptime assert Self.dtype in int_types or Self.dtype in float_types, (
            t"To construct a SIMD type from a ValueRef, it must be one of the int or float dtypes. Received:"
            t" {Self.dtype}"
        )

        comptime if Self.dtype in float_types:
            self = Scalar[Self.dtype](value.as_float64())
        elif Self.dtype in int_types:
            match value:
                case .numeric(text):
                    self = _numeric_to_integer[Self.dtype](text)
                    return
                case _:
                    pass
            var v = value.as_int64()
            # Reject values that don't fit instead of silently wrapping (e.g. 300 as UInt8 -> 44).
            comptime if Self.dtype.is_unsigned():
                var fits = v >= 0
                comptime if size_of[Self]() < size_of[Int64]():
                    fits = fits and v <= Int64(Scalar[Self.dtype].max)
                if not fits:
                    raise FromSQLError.out_of_range(String(v))
            else:
                comptime if size_of[Self]() < size_of[Int64]():
                    if v < Int64(Scalar[Self.dtype].min) or v > Int64(Scalar[Self.dtype].max):
                        raise FromSQLError.out_of_range(String(v))
            self = Scalar[Self.dtype](v)
        else:
            raise FromSQLError.invalid_type(InvalidTypeError(value.data_type(), "INTEGER or REAL"))


__extension List(FromSQL):
    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Initializes the type from a SQL value: a `List[Byte]` from a `bytea`, any other list from an array.

        Args:
            value: The SQL value to construct the type from.

        Raises:
            FromSQLError.invalid_type: If the value cannot be converted to the type, or an element of an array can't.
                A NULL element needs a `List[Optional[...]]`.
        """
        comptime if Self.T == Byte:
            self = rebind_var[List[Self.T]](List[Byte](value.as_blob()))
        else:
            # Being destructible is needed for the elements read so far when a later one can't be converted.
            comptime assert conforms_to(Self.T, FromSQL & Deinitable), String(
                "List can only be used with types that implement `FromSQL`. ",
                reflect[Self.T].name(),
                " does not implement `FromSQL`.",
            )
            match value:
                case .array(array):
                    comptime Element = downcast[Self.T, FromSQL & Deinitable]
                    var elements = List[Element]()
                    var reader = _ArrayReader(array)
                    while reader.next():
                        elements.append(Element(reader.value()))
                    self = rebind_var[List[Self.T]](elements^)
                case _:
                    raise FromSQLError.invalid_type(InvalidTypeError(value.data_type(), "ARRAY"))
