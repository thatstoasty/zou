"""The `uuid` type."""
from zou.types.from_sql import FromSQL, FromSQLError
from zou.types.scan import _text_of
from zou.types.to_sql import ToSQL, ToSQLOutput
from zou.types.value import Value
from zou.types.value_ref import ValueRef


@fieldwise_init
struct Uuid(Comparable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """A `uuid`. Sorts the way Postgres does.

    To make a new one, use the server's `gen_random_uuid()`.
    """

    var value: UInt128
    """The 128 bits, with the first digit in the highest ones."""

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads a `uuid`.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be a `uuid`.
            FromSQLError.other: If the value is a text that isn't one.
        """
        var text = _text_of(value, "UUID")
        try:
            self = Self.parse(text)
        except e:
            raise FromSQLError.other(e^)

    @staticmethod
    def parse(text: StringSpan) raises -> Self:
        """Reads 32 hexadecimal digits in the form `a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11`.

        Args:
            text: The text. Upper case is fine.

        Returns:
            The UUID.

        Raises:
            If the text has another form.
        """
        var bytes = text.as_bytes()
        var valid = len(bytes) == 36
        var value = UInt128(0)
        if valid:
            for i in range(36):
                var byte = bytes[i]
                if i in (8, 13, 18, 23):
                    valid = valid and byte == Byte(ord("-"))
                    continue
                var digit = byte - Byte(ord("0"))
                if digit > 9:
                    # Setting this bit makes a letter lower case.
                    digit = (byte | 0x20) - Byte(ord("a"))
                    valid = valid and digit < 6
                    digit += 10
                value = value << 4 | UInt128(digit)
        if not valid:
            raise Error(t"'{text}' is not a UUID")
        return Self(value)

    def __lt__(self, other: Self) -> Bool:
        """Compares two UUIDs.

        Args:
            other: The other UUID.

        Returns:
            Whether this one sorts first.
        """
        return self.value < other.value

    def write_to(self, mut writer: Some[Writer]):
        """Writes the UUID in lower case, as Postgres does.

        Args:
            writer: The writer to write to.
        """
        comptime DIGITS: StaticString = "0123456789abcdef"
        for i in range(32):
            if i in (8, 12, 16, 20):
                writer.write("-")
            writer.write(DIGITS[byte=Int(self.value >> UInt128(4 * (31 - i)) & 15)])

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the UUID to a SQL parameter.

        Returns:
            Its text form.
        """
        return Value.text(String(self))
