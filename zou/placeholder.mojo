"""Scans SQL for placeholders and rewrites them to the `$N` form Postgres understands.

| Written | Sent |
|---|---|
| `$1` | `$1` |
| `?1` | `$1` |
| `:name` | `$N`, where N is one more than the highest number used so far (the same rule SQLite uses) |

Everything else reaches the server byte for byte. In particular a bare `?` is left alone, because it is
a jsonb operator. Text inside string literals, quoted identifiers, dollar quotes and comments is never
rewritten, and neither are `::` casts, `:=`, nor array slices such as `a[1:n]`.

The scanner assumes `standard_conforming_strings` is on, which has been the default since Postgres 9.1.
"""


comptime MAX_PARAMETERS = 65535
"""The most parameters one statement can have: the protocol sends their count as a 16-bit integer."""


@fieldwise_init
struct _Edit(Copyable):
    """One placeholder that was replaced, as byte ranges in the original and rewritten SQL."""

    var original_start: Int
    var original_end: Int
    var rewritten_start: Int
    var rewritten_end: Int


struct ParsedSql(Copyable):
    """SQL with its placeholders rewritten, and what the scan found out about it."""

    var original: String
    """The SQL as the user wrote it."""
    var sql: String
    """The SQL to send to the server."""
    var parameter_count: Int
    """The highest parameter number used."""
    var names: List[Optional[String]]
    """The name of each parameter including its colon, or None for one that is only used by number."""
    var has_statement: Bool
    """Whether there is anything besides whitespace, comments and semicolons."""
    var has_text_after_semicolon: Bool
    """Whether a statement continues after a semicolon.

    This does not prove that there are several statements: a `BEGIN ATOMIC ... END` function body
    contains semicolons too.
    """
    var _edits: List[_Edit]
    """The replaced placeholders, in order."""

    def __init__(out self, var sql: String):
        """Scans `sql` and rewrites its placeholders.

        Args:
            sql: The SQL to scan.
        """
        self.parameter_count = 0
        self.names = List[Optional[String]]()
        self.has_statement = False
        self.has_text_after_semicolon = False
        self._edits = List[_Edit]()
        self.sql = String()
        self.original = String()

        var out = List[Byte]()
        var copied = 0  # Everything in the original before this offset has been written to `out`.
        var brackets = 0
        var seen_semicolon = False
        var i = 0
        var s = sql.as_bytes()
        var n = len(s)
        while i < n:
            var c = s[i]
            if _is_space(c):
                i += 1
                continue
            if c == _b["-"]() and _at(s, i + 1) == _b["-"]():
                i = _skip_line(s, i)
                continue
            if c == _b["/"]() and _at(s, i + 1) == _b["*"]():
                i = _skip_block_comment(s, i)
                continue
            if c == _b[";"]():
                seen_semicolon = self.has_statement
                i += 1
                continue

            self.has_statement = True
            if seen_semicolon:
                self.has_text_after_semicolon = True

            var number = 0  # Set when a placeholder that has to be rewritten ends at `end`.
            var end = i + 1
            if c == _b["'"]() or c == _b['"']():
                end = _skip_quoted(s, i, backslash_escapes=False)
            elif c == _b["$"]():
                if _is_digit(_at(s, i + 1)):
                    end = _skip_digits(s, i + 1)
                    self._use_number(_parse_number(s, i + 1, end))
                else:
                    end = _skip_dollar_quoted(s, i)
            elif c == _b["?"]() and _is_digit(_at(s, i + 1)):
                end = _skip_digits(s, i + 1)
                number = _parse_number(s, i + 1, end)
                self._use_number(number)
            elif c == _b[":"]():
                var next = _at(s, i + 1)
                if next == _b[":"]() or next == _b["="]():
                    end = i + 2
                elif _is_ident_start(next) and not (brackets > 0 and i > 0 and _ends_operand(s[i - 1])):
                    end = _skip_ident(s, i + 1)
                    number = self._use_name(String(unsafe_from_utf8=s[i:end]))
            elif _is_ident_start(c):
                end = _skip_ident(s, i)
                # E'...' is the only literal in which a backslash can escape the closing quote.
                if end == i + 1 and (c == _b["e"]() or c == _b["E"]()) and _at(s, end) == _b["'"]():
                    end = _skip_quoted(s, end, backslash_escapes=True)
            elif _is_digit(c):
                end = _skip_ident(s, i)
            elif c == _b["["]():
                brackets += 1
            elif c == _b["]"]():
                brackets -= 1

            if number > 0:
                out.extend(s[copied:i])
                var start = len(out)
                out.extend(String("$", number).as_bytes())
                self._edits.append(_Edit(i, end, start, len(out)))
                copied = end
            i = end

        if len(self._edits) == 0:
            self.sql = sql.copy()
        else:
            out.extend(s[copied:n])
            self.sql = String(unsafe_from_utf8=out)
        self.original = sql^

    def starts_with(self, keyword: StringSpan) -> Bool:
        """Returns whether the first word of the SQL is a certain one, ignoring case and comments before it.

        Args:
            keyword: The word, in lower case.

        Returns:
            True if it is.
        """
        var s = self.original.as_bytes()
        var i = 0
        while i < len(s):
            if _is_space(s[i]) or s[i] == _b[";"]():
                i += 1
            elif s[i] == _b["-"]() and _at(s, i + 1) == _b["-"]():
                i = _skip_line(s, i)
            elif s[i] == _b["/"]() and _at(s, i + 1) == _b["*"]():
                i = _skip_block_comment(s, i)
            else:
                break
        return StringSpan(unsafe_from_utf8=s[i : _skip_ident(s, i)]).lower() == keyword

    def parameter_index(self, name: StringSpan) -> Optional[UInt]:
        """Returns the number of the parameter with the given name.

        Args:
            name: The name, including its colon.

        Returns:
            The 1-based parameter number, or None if the SQL does not use the name.
        """
        for i in range(len(self.names)):
            if self.names[i] and self.names[i].value() == name:
                return UInt(i + 1)
        return None

    def original_offset(self, position: Int) -> Int:
        """Converts an error position reported by the server to a place in the original SQL.

        Args:
            position: The server's position: a 1-based count of characters into the rewritten SQL.

        Returns:
            The 0-based byte offset into the original SQL.
        """
        # Find the byte offset in the rewritten SQL by counting the bytes that start a character.
        var bytes = self.sql.as_bytes()
        var offset = 0
        var characters = 0
        while offset < len(bytes):
            if bytes[offset] & 0xC0 != 0x80:
                characters += 1
                if characters == position:
                    break
            offset += 1

        var shift = 0  # Original minus rewritten offset, after the last edit before `offset`.
        for edit in self._edits:
            if offset < edit.rewritten_start:
                break
            if offset < edit.rewritten_end:
                return edit.original_start
            shift = edit.original_end - edit.rewritten_end
        return offset + shift

    def _use_number(mut self, number: Int):
        # Larger numbers are left for the server to reject.
        if number <= MAX_PARAMETERS:
            self.parameter_count = max(self.parameter_count, number)
        while len(self.names) < self.parameter_count:
            self.names.append(None)

    def _use_name(mut self, var name: String) -> Int:
        if case .some(existing) = self.parameter_index(name):
            return Int(existing)
        self.parameter_count += 1
        self.names.append(name^)
        return self.parameter_count


@always_inline
def _b[char: StringSpan]() -> Byte:
    comptime assert char.byte_length() == 1, "expected a single ASCII character"
    return char.as_bytes()[0]


@always_inline
def _at(s: ImmSpan[Byte, _], i: Int) -> Byte:
    """Returns byte `i`, or 0 past the end."""
    return s[i] if i < len(s) else 0


@always_inline
def _is_space(c: Byte) -> Bool:
    return c == 32 or (9 <= c <= 13)


@always_inline
def _is_digit(c: Byte) -> Bool:
    return 48 <= c <= 57


@always_inline
def _is_ident_start(c: Byte) -> Bool:
    # Postgres allows every non-ASCII character in identifiers.
    return (97 <= (c | 0x20) <= 122) or c == _b["_"]() or c >= 0x80


@always_inline
def _ends_operand(c: Byte) -> Bool:
    """Whether a `:` right after `c` inside brackets is an array slice rather than a placeholder."""
    return _is_ident_start(c) or _is_digit(c) or c == _b[")"]() or c == _b["]"]() or c == _b["'"]() or c == _b['"']()


def _skip_ident(s: ImmSpan[Byte, _], start: Int) -> Int:
    var i = start
    while i < len(s) and (_is_ident_start(s[i]) or _is_digit(s[i]) or s[i] == _b["$"]()):
        i += 1
    return i


def _skip_digits(s: ImmSpan[Byte, _], start: Int) -> Int:
    var i = start
    while i < len(s) and _is_digit(s[i]):
        i += 1
    return i


def _parse_number(s: ImmSpan[Byte, _], start: Int, end: Int) -> Int:
    var number = 0
    for i in range(start, end):
        # Stop well before overflowing; anything over MAX_PARAMETERS is rejected by the server.
        if number > MAX_PARAMETERS:
            break
        number = number * 10 + Int(s[i] - 48)
    return number


def _skip_line(s: ImmSpan[Byte, _], start: Int) -> Int:
    var i = start
    while i < len(s) and s[i] != 10 and s[i] != 13:
        i += 1
    return i


def _skip_block_comment(s: ImmSpan[Byte, _], start: Int) -> Int:
    # Unlike in C, block comments nest.
    var depth = 0
    var i = start
    while i < len(s):
        if s[i] == _b["/"]() and _at(s, i + 1) == _b["*"]():
            depth += 1
            i += 2
        elif s[i] == _b["*"]() and _at(s, i + 1) == _b["/"]():
            depth -= 1
            i += 2
            if depth == 0:
                return i
        else:
            i += 1
    return len(s)


def _skip_quoted(s: ImmSpan[Byte, _], start: Int, *, backslash_escapes: Bool) -> Int:
    var i = start + 1
    while i < len(s):
        if s[i] == s[start]:
            if _at(s, i + 1) != s[start]:
                return i + 1
            i += 2
        elif backslash_escapes and s[i] == _b["\\"]():
            i += 2
        else:
            i += 1
    return len(s)


def _skip_dollar_quoted(s: ImmSpan[Byte, _], start: Int) -> Int:
    """Skips `$tag$...$tag$`, or just the `$` if that is not what starts here."""
    var tag_end = start + 1
    while tag_end < len(s) and (_is_ident_start(s[tag_end]) or _is_digit(s[tag_end])):
        tag_end += 1
    if _at(s, tag_end) != _b["$"]():
        return start + 1
    var delimiter = StringSpan(unsafe_from_utf8=s[start : tag_end + 1])
    var i = tag_end + 1
    while i + delimiter.byte_length() <= len(s):
        if s[i] == _b["$"]() and StringSpan(unsafe_from_utf8=s[i : i + delimiter.byte_length()]) == delimiter:
            return i + delimiter.byte_length()
        i += 1
    return len(s)
