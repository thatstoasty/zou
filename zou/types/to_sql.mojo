"""`ToSQL` trait: Mojo → Postgres type conversion for binding parameters."""
from zou.types.array import _ArrayWriter
from zou.types.value import Value
from zou.types.value_ref import ValueRef


union ToSQLError(Copyable, Writable):
    """Error available for the implementors of the `ToSql` trait."""

    case nul_byte()
    """Error when a text value contains a NUL byte, which Postgres text can't. Bind it as `List[Byte]` instead."""
    case error(Error)
    """The underlying error explaining why the value could not be converted."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message of the case, without naming it; `repr()` does.

        Args:
            writer: The writer to write to.
        """
        match self:
            case .nul_byte():
                writer.write("text can't contain a NUL byte: use a `List[Byte]` and `bytea`")
            case .error(e):
                e.write_to(writer)


union ToSQLOutput[ref_origin: ImmOrigin](Movable):
    """What a `ToSQL` implementation returns: either a borrow or an owned value.

    Return a `ValueRef` when the SQL representation already exists in memory —
    the bytes of a `String`, the elements of a `List[Byte]`, or a scalar — so no
    allocation is needed.

    Return a `Value` when the representation must be *computed* and therefore
    has nowhere to be borrowed from: a date formatted as ISO text, a UUID, an
    enum rendered as a string. Returning a `ValueRef` view of a local temporary
    in those cases would dangle, and the compiler rejects it.

    Both convert implicitly, so `to_sql` can return either one directly. To read
    an output, `match` on it: `case .borrowed(value_ref):` or `case .owned(value):`.

    Parameters:
        ref_origin: The origin of the borrowed value, when borrowing.
    """

    case borrowed(ValueRef[Self.ref_origin])
    """A value borrowed from memory that outlives the output."""
    case owned(Value)
    """A value computed by `to_sql`, which owns its buffers."""

    @implicit
    def __init__(out self, value: ValueRef[Self.ref_origin]):
        """Initialize from a borrowed value.

        Args:
            value: The borrowed value.
        """
        self = Self.borrowed(value)

    @implicit
    def __init__(out self, var value: Value):
        """Initialize from an owned value.

        Args:
            value: The owned value.
        """
        self = Self.owned(value^)


trait ToSQL(Movable):
    """A trait for types that can be converted into Postgres values.

    Types implementing this trait can be used as parameters in SQL queries.
    The conversion may fail, raising an error if the type cannot be properly
    represented as a Postgres value.
    """

    # TODO: How can I enforce an immutable origin here? If I don't use ref, then
    # it complains that self might be a register_passable type.
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) raises ToSQLError -> ToSQLOutput[ref_origin]:
        """Convert this value into something bindable to SQL.

        Return a `ValueRef` when the SQL representation already exists in
        memory, or a `Value` when it has to be computed and therefore has no
        buffer to borrow from.

        Returns:
            A `ToSQLOutput` containing the Postgres-compatible value.

        Raises:
            ToSQLError: If the value cannot be converted to a Postgres-compatible value.
        """
        ...


# TODO: Probably need to handle the interior origin of the Optional correctly here.
__extension Optional(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) raises ToSQLError -> ToSQLOutput[ref_origin]:
        """Convert an Optional value to a SQL parameter, handling None as NULL.

        Returns:
            A ValueRef containing the Postgres-compatible value.
        """
        comptime assert conforms_to(Self.T, ToSQL), String(
            "Optional can only be used with types that implement `ToSQL`. ",
            reflect[Self.T].name(),
            " does not implement `ToSQL`.",
        )
        if not self:
            return ValueRef[ref_origin].null()

        # Delegate to the wrapped value. A borrowed result is re-origined onto
        # `self` (the payload lives inside it), while an owned inner value
        # passes straight through instead of being dropped.
        var inner = self.value().to_sql()
        match inner:
            case .owned(value):
                return value.copy()
            case .borrowed(value_ref):
                return value_ref.unsafe_origin_cast[ref_origin]()


__extension Bool(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Convert a Bool to a SQL parameter.

        Returns:
            A ValueRef containing the Postgres-compatible value.
        """
        return ValueRef[ref_origin].boolean(self)


# TODO: Once where clauses supported on extension, use where to assert SIMD is scalar for conformance
__extension SIMD(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Convert a SIMD scalar to a SQL parameter.

        Floating point dtypes, including `bfloat16` and the 8-bit formats, are widened losslessly to
        `Float64`. `float4_e2m1fn`, `float6_e2m3fn`, `float6_e3m2fn` and `float8_e3m4` are rejected at
        compile time because Mojo can't convert them to `Float64` on CPU yet. Integers are sent in
        decimal, so one of any size can be stored in a `numeric` column.

        Returns:
            A ValueRef containing the value, or an owned `numeric` for integer types wider than an Int64.
        """
        comptime assert Self.length == 1, "Only SIMD vectors of size 1 can be converted to SQL parameters"

        var v = self._refine[self.dtype, 1]()
        comptime match Self.dtype:
            case .float16 | .bfloat16 | .float32 | .float64 | .float8_e4m3fn | .float8_e4m3fnuz | .float8_e5m2 | .float8_e5m2fnuz | .float8_e8m0fnu:
                return ValueRef[ref_origin].real(Float64(v))
            case .bool:
                return ValueRef[ref_origin].boolean(Bool(v))
            case .int8 | .int16 | .int32 | .int64 | .int | .uint8 | .uint16 | .uint32:
                return ValueRef[ref_origin].integer(Int64(v))
            case .uint | .uint64 | .int128 | .uint128 | .int256 | .uint256:
                return Value.numeric(String(v))
            case _:
                comptime assert False, String("Unsupported SIMD dtype for ToSQL: ", Self.dtype)


__extension String(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Convert a String to a SQL parameter.

        Returns:
            A ValueRef containing the Postgres-compatible value.
        """
        var s = StringSpan(self)
        # TODO: Rebinding origin is probably unsafe here.
        return ValueRef[ref_origin].text(rebind[StringSpan[ref_origin]](s))


__extension NoneType(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Convert None to a SQL NULL parameter.

        Returns:
            A ValueRef containing the Postgres-compatible value.
        """
        return ValueRef[ref_origin].null()


__extension List(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) raises ToSQLError -> ToSQLOutput[ref_origin]:
        """Convert bytes to a `bytea` parameter, and other elements to an array.

        As the list of parameters itself, `[1, 2]` is two of them; `([1, 2],)` is one array.

        Returns:
            The Postgres-compatible value.

        Raises:
            ToSQLError: If an element cannot be converted.
        """
        comptime if Self.T == Byte:
            var bytes = Span(rebind[List[Byte]](self))
            # TODO: Rebinding origin is probably unsafe here.
            return ValueRef[ref_origin].blob(rebind[Span[Byte, ref_origin]](bytes))
        else:
            var array = _ArrayWriter()
            for i in range(len(self)):
                array.add(self[i])
            return Value.array(array^.finish())


__extension Array(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) raises ToSQLError -> ToSQLOutput[ref_origin]:
        """Convert bytes to a `bytea` parameter, and other elements to an array.

        The type of a list literal without an annotation, as in `([1, 2],)`.

        Returns:
            The Postgres-compatible value.

        Raises:
            ToSQLError: If an element cannot be converted.
        """
        comptime if Self.T == Byte:
            var bytes = List[Byte]()
            comptime if Self.length > 0:
                for i in range(Self.length):
                    bytes.append(rebind[Byte](self[i]))
            return Value.blob(bytes^)
        else:
            var array = _ArrayWriter()
            comptime if Self.length > 0:
                for i in range(Self.length):
                    array.add(self[i])
            return Value.array(array^.finish())


__extension Span(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) raises ToSQLError -> ToSQLOutput[ref_origin]:
        """Convert bytes to a `bytea` parameter, and other elements to an array.

        The elements are copied, but bytes are not.

        Returns:
            The Postgres-compatible value.

        Raises:
            ToSQLError: If an element cannot be converted.
        """
        comptime if Self.T == Byte:
            # TODO: Rebinding origin is probably unsafe here.
            var bytes = rebind[Span[Byte, ref_origin]](self)
            return ValueRef[ref_origin].blob(Span(unsafe_ptr=bytes.unsafe_ptr(), length=len(bytes)))
        else:
            var array = _ArrayWriter()
            var elements = rebind[Span[Self.T, ref_origin]](self)
            for i in range(len(elements)):
                array.add(elements[i])
            return Value.array(array^.finish())
