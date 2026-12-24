"""Reading and writing the text form of arrays, such as `{1,2,NULL,"a b"}`."""
from std.ffi import c_char
from zou.enums import DataType
from zou.types.encode import _append_hex, _append_value
from zou.types.from_sql import FromSQLError
from zou.types.to_sql import ToSQL, ToSQLError
from zou.types.value_ref import ArrayRef, ValueRef, _parse_value
from zou.util import _decode_bytea


comptime _OPEN = Byte(ord("{"))
comptime _CLOSE = Byte(ord("}"))
comptime _COMMA = Byte(ord(","))
comptime _QUOTE = Byte(ord('"'))
comptime _BACKSLASH = Byte(ord("\\"))


struct _ArrayWriter(Movable):
    """Builds the text form of an array."""

    var _out: List[Byte]

    def __init__(out self):
        self._out = [_OPEN]

    def add[T: AnyType](mut self, element: T) raises ToSQLError:
        """Appends an element."""
        comptime assert conforms_to(
            T, ToSQL
        ), t"The elements of an array must conform to `ToSQL`. {reflect[T].name()} does not implement `ToSQL`."
        var output = element.to_sql()
        match output:
            case .owned(value):
                self._add(value.as_ref())
            case .borrowed(value):
                self._add(value)

    def _add(mut self, value: ValueRef) raises ToSQLError:
        if len(self._out) > 1:
            self._out.append(_COMMA)
        match value:
            case .null():
                self._out.extend("NULL".as_bytes())
            case .blob(bytes):
                # The hex form of a `bytea` starts with a backslash, which an array needs escaped.
                self._out.extend('"\\\\x'.as_bytes())
                _append_hex(bytes, self._out)
                self._out.append(_QUOTE)
            case .text(text):
                self._add_quoted(text)
            case .numeric(text):
                self._add_quoted(text)
            case _:
                _append_value(value, self._out)

    def _add_quoted(mut self, text: StringSpan) raises ToSQLError:
        # Always quoting is simpler than finding out whether the text needs it.
        self._out.append(_QUOTE)
        for byte in text.as_bytes():
            if byte == 0:
                raise ToSQLError.nul_byte()
            if byte == _QUOTE or byte == _BACKSLASH:
                self._out.append(_BACKSLASH)
            self._out.append(byte)
        self._out.append(_QUOTE)

    def finish(deinit self) -> String:
        """Returns the array."""
        self._out.append(_CLOSE)
        return String(unsafe_from_utf8=self._out)


struct _ArrayReader[origin: ImmOrigin]:
    """Reads the elements of an array the server has printed, which is always well-formed."""

    var _text: Span[Byte, Self.origin]
    var _type: DataType
    var _position: Int
    """Where the next element, or the closing brace, starts."""
    var _element: List[Byte]
    """The current element without quotes and escapes, or decoded if it is a `bytea`."""
    var _is_null: Bool
    var _is_array: Bool

    def __init__(out self, array: ArrayRef[Self.origin]):
        self._text = array.text.as_bytes()
        self._type = array.element_type
        self._position = 0
        self._element = List[Byte]()
        self._is_null = False
        self._is_array = False
        # Lower bounds other than 1 are printed in front: `[0:2]={1,2,3}`.
        while self._text[self._position] != _OPEN:
            self._position += 1
        self._position += 1

    def next(mut self) -> Bool:
        """Moves to the next element. Returns False at the end."""
        if self._text[self._position] == _COMMA:
            self._position += 1
        if self._text[self._position] == _CLOSE:
            return False
        self._element.clear()
        self._is_null = False
        self._is_array = self._text[self._position] == _OPEN
        if self._is_array:
            self._read_array()
            return True
        if self._text[self._position] == _QUOTE:
            self._position += 1
            while self._text[self._position] != _QUOTE:
                if self._text[self._position] == _BACKSLASH:
                    self._position += 1
                self._element.append(self._text[self._position])
                self._position += 1
            self._position += 1
        else:
            while self._text[self._position] != _COMMA and self._text[self._position] != _CLOSE:
                self._element.append(self._text[self._position])
                self._position += 1
            # The text "NULL" would be in quotes.
            self._is_null = StringSpan(unsafe_from_utf8=Span(self._element)) == "NULL"
        if self._type == DataType.blob and not self._is_null:
            self._element.append(0)
            var ptr = self._element.unsafe_ptr().unsafe_bitcast[c_char]()
            var bytes = _decode_bytea(ptr.unsafe_mut_cast[False]().unsafe_origin_cast[ImmUntrackedOrigin]())
            # Not `self._element = bytes^`: Mojo would free the old value, which `ptr` points into, before decoding it.
            self._element.clear()
            self._element.extend(Span(bytes))
        return True

    def _read_array(mut self):
        """Copies a nested array, up to the brace that closes it."""
        var depth = 0
        var in_quotes = False
        while True:
            var byte = self._text[self._position]
            self._element.append(byte)
            self._position += 1
            if byte == _BACKSLASH:
                self._element.append(self._text[self._position])
                self._position += 1
            elif byte == _QUOTE:
                in_quotes = not in_quotes
            elif not in_quotes and byte == _OPEN:
                depth += 1
            elif not in_quotes and byte == _CLOSE:
                depth -= 1
                if depth == 0:
                    return

    def value(self) raises FromSQLError -> ValueRef[origin_of(self)]:
        """Returns the current element."""
        if self._is_null:
            return ValueRef[origin_of(self)].null()
        if self._type == DataType.blob and not self._is_array:
            return ValueRef.blob(Span(self._element)).unsafe_origin_cast[origin_of(self)]()
        var text = StringSpan(unsafe_from_utf8=Span(self._element))
        if self._is_array:
            return ValueRef.array(ArrayRef(text, self._type)).unsafe_origin_cast[origin_of(self)]()
        return _parse_value(text, self._type).unsafe_origin_cast[origin_of(self)]()
