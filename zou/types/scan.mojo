"""What reading the text form of uuids, dates, times and intervals has in common."""
from zou.types.from_sql import FromSQLError, InvalidTypeError
from zou.types.value_ref import ValueRef


struct _Scanner[origin: ImmOrigin]:
    """Reads a text from start to end."""

    var _bytes: Span[Byte, Self.origin]
    var _position: Int

    def __init__(out self, text: StringSpan[Self.origin]):
        self._bytes = text.as_bytes()
        self._position = 0

    def at_end(self) -> Bool:
        """Returns whether everything has been read."""
        return self._position == len(self._bytes)

    def take(mut self, expected: StaticString) -> Bool:
        """Skips a text if it comes next. Returns whether it did."""
        var bytes = expected.as_bytes()
        if self._position + len(bytes) > len(self._bytes):
            return False
        for i in range(len(bytes)):
            if self._bytes[self._position + i] != bytes[i]:
                return False
        self._position += len(bytes)
        return True

    def digits(mut self, at_least: Int, at_most: Int) -> Optional[Int]:
        """Reads all digits that come next, or returns None if their number is not in range. `at_most` is up to 18."""
        var start = self._position
        var value = 0
        while not self.at_end():
            var digit = self._bytes[self._position] - Byte(ord("0"))
            if digit > 9:
                break
            if self._position - start == at_most:
                return None
            value = value * 10 + Int(digit)
            self._position += 1
        if self._position - start < at_least:
            return None
        return value

    def fraction(mut self) -> Optional[Int]:
        """Reads the decimals of a second, if there are any, as microseconds. Returns None if they are malformed."""
        if not self.take("."):
            return 0
        var start = self._position
        guard case .some(value) = self.digits(1, 6) else:
            return None
        var microseconds = value
        for _ in range(6 - (self._position - start)):
            microseconds *= 10
        return microseconds


def _text_of[
    origin: ImmOrigin, //
](value: ValueRef[origin], expected: StaticString) raises FromSQLError -> StringSpan[origin]:
    """Returns a value that zou reads as text.

    Parameters:
        origin: The origin of the value.

    Args:
        value: The value.
        expected: The name of the Postgres type to mention in the error.

    Returns:
        The text.

    Raises:
        FromSQLError.invalid_type: If the value is NULL or has a type that isn't read as text.
    """
    match value:
        case .text(text):
            return text
        case _:
            raise FromSQLError.invalid_type(InvalidTypeError(value.data_type(), expected))


def _write_padded(mut writer: Some[Writer], value: Int, width: Int):
    """Writes a number that isn't negative with at least `width` digits."""
    var limit = 10
    for _ in range(width - 1):
        if value < limit:
            writer.write("0")
        limit *= 10
    writer.write(value)


def _write_time(mut writer: Some[Writer], microseconds: UInt64):
    """Writes a time of day or a duration the way Postgres does, such as `04:05:06.7`."""
    var seconds = Int(microseconds // 1_000_000)
    _write_padded(writer, seconds // 3600, 2)
    writer.write(":")
    _write_padded(writer, seconds // 60 % 60, 2)
    writer.write(":")
    _write_padded(writer, seconds % 60, 2)
    var fraction = Int(microseconds % 1_000_000)
    if fraction == 0:
        return
    var width = 6
    while fraction % 10 == 0:
        fraction //= 10
        width -= 1
    writer.write(".")
    _write_padded(writer, fraction, width)
