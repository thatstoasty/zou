"""Bulk loading and exporting with `COPY`."""
from std.memory import ArcPointer
from zou.connection import Connection
from zou.enums import DataType
from zou.error import BindError, PostgresError, ZouError, _statement_error
from zou.inner_connection import CopyFormat
from zou.params import InvalidParameterCountError
from zou.placeholder import ParsedSql
from zou.sqlstate import SqlState
from zou.types.encode import _append_value
from zou.types.to_sql import ToSQL
from zou.types.value_ref import ValueRef


comptime _TAB = Byte(ord("\t"))
comptime _NEWLINE = Byte(ord("\n"))
comptime _RETURN = Byte(ord("\r"))
comptime _BACKSLASH = Byte(ord("\\"))


struct CopyRowEncoder(Movable):
    """Collects the values of a row, in the text format of `COPY`."""

    var _row: List[Byte]
    """The row so far, escaped."""
    var _value: List[Byte]
    """The value being added, not escaped. A field only so that its memory is reused."""
    var count: Int
    """The number of values added."""

    def __init__(out self):
        """Creates an encoder without values."""
        self._row = List[Byte]()
        self._value = List[Byte]()
        self.count = 0

    def add[T: AnyType](mut self, value: T) raises BindError:
        """Adds a value to the row.

        Parameters:
            T: The type of the value. Must conform to `ToSQL`.

        Args:
            value: The value.

        Raises:
            ToSQLError: If converting the value fails.
        """
        comptime assert conforms_to(
            T, ToSQL
        ), t"`value` must conform to the `ToSQL` trait. {reflect[T].name()} does not implement `ToSQL`."
        var output = value.to_sql()
        match output:
            case .owned(owned):
                self._add(owned.as_ref())
            case .borrowed(borrowed):
                self._add(borrowed)

    def _add(mut self, value: ValueRef) raises BindError:
        if self.count > 0:
            self._row.append(_TAB)
        self.count += 1

        var type = value.data_type()
        if type == DataType.null:
            self._row.extend("\\N".as_bytes())
            return
        self._value.clear()
        _append_value(value, self._value)
        if type == DataType.blob:
            comptime HEX = "0123456789abcdef".as_bytes()
            # `\x` starts the hex form of a `bytea`, and COPY needs the backslash escaped.
            self._row.extend("\\\\x".as_bytes())
            for byte in self._value:
                self._row.append(HEX[Int(byte >> 4)])
                self._row.append(HEX[Int(byte & 15)])
            return
        for byte in self._value:
            if byte == _TAB:
                self._row.extend("\\t".as_bytes())
            elif byte == _NEWLINE:
                self._row.extend("\\n".as_bytes())
            elif byte == _RETURN:
                self._row.extend("\\r".as_bytes())
            elif byte == _BACKSLASH:
                self._row.extend("\\\\".as_bytes())
            else:
                self._row.append(byte)


trait CopyRow:
    """A trait for types that can be written as a row with `CopyIn.write_row()`."""

    def write_values(self, mut row: CopyRowEncoder) raises BindError:
        """Adds the row's values, one per column.

        Args:
            row: What to add them to.

        Raises:
            BindError: If a value can't be converted.
        """
        ...


__extension Tuple(CopyRow):
    def write_values(self, mut row: CopyRowEncoder) raises BindError:
        """Adds the elements, one per column.

        Args:
            self: Temporary docstring due to extension bug.
            row: What to add them to.

        Raises:
            BindError: If a value can't be converted.
        """
        comptime for i in range(len(Self.Ts)):
            # The type of a literal `None`, which is not `NoneType`.
            comptime if Self.Ts[i] == type_of(None):
                row.add(NoneType())
            else:
                row.add(self[i])


__extension List(CopyRow):
    def write_values(self, mut row: CopyRowEncoder) raises BindError:
        """Adds the elements, one per column.

        Args:
            self: Temporary docstring due to extension bug.
            row: What to add them to.

        Raises:
            BindError: If a value can't be converted.
        """
        for i in range(len(self)):
            row.add(self[i])


__extension Array(CopyRow):
    def write_values(self, mut row: CopyRowEncoder) raises BindError:
        """Adds the elements, one per column.

        Args:
            self: Temporary docstring due to extension bug.
            row: What to add them to.

        Raises:
            BindError: If a value can't be converted.
        """
        comptime if Self.length > 0:
            for i in range(len(self)):
                row.add(self[i])


struct _CopyState[origin: MutOrigin](Movable):
    """A COPY that has started. Shared by the copies of its `CopyIn` or `CopyOut`, and ended with the last one."""

    var conn: Pointer[Connection, Self.origin]
    """The connection."""
    var parsed: ParsedSql
    """The SQL, to say where in it an error is."""
    var interruptions: Int
    """The connection's count of interruptions when the COPY started."""
    var format: CopyFormat
    """The number of columns, and whether the data is binary."""
    var done: Bool
    """Whether the COPY has ended, so that the connection no longer belongs to it."""
    var rows: Int64
    """The number of rows copied, once it has ended successfully."""
    var error: Optional[ZouError]
    """The error that ended a `for` loop, if any."""
    var encoder: CopyRowEncoder
    """The row being written."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], var parsed: ParsedSql, format: CopyFormat):
        self.conn = conn
        self.parsed = parsed^
        self.interruptions = conn[].db.interruptions
        self.format = format
        self.done = False
        self.rows = 0
        self.error = None
        self.encoder = CopyRowEncoder()

    def __deinit__(deinit self):
        self.abandon()

    def check_open(mut self) raises PostgresError:
        """Raises an error if the COPY has ended, whether by itself or because its transaction did."""
        if not self.done and self.interruptions != self.conn[].db.interruptions:
            self.done = True
            raise PostgresError("the transaction ended before the COPY did", SqlState.NO_ACTIVE_SQL_TRANSACTION)
        if self.done:
            raise PostgresError("the COPY has already ended", SqlState("55000"))

    def abandon(mut self):
        """Ends the COPY if it has not ended yet, ignoring errors. Data written to the server is not loaded."""
        # After an interruption, the connection may be busy with something else.
        if not self.done and self.interruptions == self.conn[].db.interruptions:
            self.conn[].db.discard_results()
        self.done = True

    def set_rows(mut self, rows: Int64):
        """Stores the number of rows copied."""
        self.rows = rows
        self.conn[]._changes = rows


struct CopyIn[origin: MutOrigin](ImplicitlyCopyable):
    """A `COPY ... FROM STDIN`: the fastest way to insert many rows.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        db.execute_batch("CREATE TEMPORARY TABLE users (id INT, name TEXT)")
        with db.copy_in("COPY users (id, name) FROM STDIN") as copy:
            copy.write_row((1, "Alice"))
            copy.write_row((2, None))
        print(db.changes())
    ```

    All rows are loaded when the `with` block ends, or none if an error is raised in it. Leaving the block with
    `return` or `break` loads the rows written so far. Without a block, call `finish()`: a copy that is
    just dropped loads nothing.

    The server checks the data only while loading it, and errors in it are raised at the end. Their
    `PostgresError.context` says which line is at fault.

    Until the copy ends, the connection is busy: running anything else on it raises an error with the
    code `SqlState.OBJECT_IN_USE`. A copy that fails or is aborted inside a transaction makes the transaction
    fail, like any other error.

    Copies of this value refer to the same `COPY`.

    Parameters:
        origin: The origin of the connection or transaction the rows are written through.
    """

    var _state: ArcPointer[_CopyState[Self.origin]]
    """What the copies of this value share."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], var parsed: ParsedSql, format: CopyFormat):
        """Wraps a COPY that was just started.

        Args:
            conn: The connection.
            parsed: The statement.
            format: The format of the data.
        """
        self._state = ArcPointer(_CopyState(conn, parsed^, format))

    def write_row[R: AnyType](mut self, row: R) raises ZouError:
        """Writes a row, in the default text format of `COPY`.

        The statement must not choose another format, delimiter, null string or encoding. Only the binary
        format can be detected; the others give wrong data or an error at the end.

        Parameters:
            R: The type of the row. Must conform to `CopyRow`: a tuple, which can mix types, a `List` or an `Array`.

        Args:
            row: One value per column, in the order of the statement. `None` is NULL.

        Raises:
            InvalidParameterCountError: If the number of values doesn't match the columns. Nothing was written.
            ToSQLError: If a value can't be converted. Nothing was written.
            PostgresError: If the copy has ended, uses the binary format, or the connection is lost.
        """
        comptime assert conforms_to(R, CopyRow), (
            t"`row` must conform to the `CopyRow` trait. {reflect[R].name()} does not implement `CopyRow`. Try a tuple"
            t" or a list of values."
        )
        ref state = self._state[]
        state.check_open()
        if state.format.is_binary:
            raise PostgresError("write_row() can't write the binary format", SqlState.FEATURE_NOT_SUPPORTED)
        state.encoder._row.clear()
        state.encoder.count = 0
        row.write_values(state.encoder)
        if state.encoder.count != state.format.column_count:
            raise BindError(InvalidParameterCountError(state.encoder.count, state.format.column_count))
        state.encoder._row.append(_NEWLINE)
        state.conn[].db.put_copy_data(Span(state.encoder._row))

    def write(mut self, data: ImmSpan[Byte, _]) raises ZouError:
        """Writes data that is already in the format the statement chose, such as part of a CSV file.

        Args:
            data: The data. It can start and end anywhere, also in the middle of a row.

        Raises:
            PostgresError: If the copy has ended or the connection is lost.
        """
        self._state[].check_open()
        self._state[].conn[].db.put_copy_data(data)

    def finish(mut self) raises ZouError -> Int64:
        """Loads the rows. The end of a `with` block does this too. Does nothing if the copy has ended.

        Returns:
            The number of rows loaded; 0 if the copy failed or was aborted.

        Raises:
            PostgresError: If the server rejects a row. None are loaded then.
        """
        ref state = self._state[]
        if not state.done:
            state.check_open()
            state.done = True
            try:
                state.set_rows(state.conn[].db.end_copy_in())
            except e:
                raise _statement_error(e^, state.parsed)
        return state.rows

    def abort(mut self, reason: String = "aborted by the client") raises ZouError:
        """Ends the copy without loading anything. Does nothing if the copy has ended.

        Inside a transaction, the transaction must be rolled back afterwards, or the savepoint around the copy.

        Args:
            reason: Why, for the server's log.

        Raises:
            PostgresError: If something other than aborting goes wrong, e.g. the connection is lost.
        """
        ref state = self._state[]
        if state.done:
            return
        state.check_open()
        state.done = True
        try:
            _ = state.conn[].db.end_copy_in(reason.copy())
        except e:
            # This is how the server confirms it.
            if not e.code or e.code.value() != SqlState.QUERY_CANCELED:
                raise e^

    def __enter__(self) -> Self:
        """Enters a `with` block that loads the rows when it ends.

        Returns:
            The same copy.
        """
        return self

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, loading the rows.

        Raises:
            PostgresError: If the server rejects a row. None are loaded then.
        """
        _ = self.finish()

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error, loading nothing.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        self._state[].abandon()
        return False


struct CopyOut[origin: MutOrigin](ImplicitlyCopyable, Iterator):
    """A `COPY ... TO STDOUT`, for exporting data.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        with open("numbers.csv", "w") as file:
            with db.copy_out("COPY (SELECT generate_series(1, 1000)) TO STDOUT (FORMAT csv, HEADER)") as copy:
                for data in copy:
                    file.write_bytes(data)
    ```

    Use it in a `with` block. A copy can fail halfway, and because a `for` loop can't raise, it is the end of
    the block that raises the error. Leaving the block early reads and discards the remaining data.

    Until the copy ends, the connection is busy: running anything else on it raises an error with the
    code `SqlState.OBJECT_IN_USE`.

    Copies of this value refer to the same `COPY`.

    Parameters:
        origin: The origin of the connection or transaction the data is read through.
    """

    comptime Element = List[Byte]
    """The type of elements produced by this iterator."""

    var _state: ArcPointer[_CopyState[Self.origin]]
    """What the copies of this value share."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], var parsed: ParsedSql, format: CopyFormat):
        """Wraps a COPY that was just started.

        Args:
            conn: The connection.
            parsed: The statement.
            format: The format of the data.
        """
        self._state = ArcPointer(_CopyState(conn, parsed^, format))

    def read(mut self) raises ZouError -> Optional[List[Byte]]:
        """Waits for the next piece of data.

        Returns:
            The data, or `None` at the end. In the text and CSV formats, the server sends a row at a time, including
            its newline.

        Raises:
            PostgresError: If the copy fails.
        """
        ref state = self._state[]
        if state.done:
            return None
        state.check_open()
        try:
            var data = state.conn[].db.get_copy_data()
            if data:
                return data^
            state.done = True
            state.set_rows(state.conn[].db.end_copy_out(at_end=True))
            return None
        except e:
            state.done = True
            raise _statement_error(e^, state.parsed)

    def read_row(mut self) raises ZouError -> Optional[List[Optional[String]]]:
        """Waits for the next row and splits it into its values, in the default text format of `COPY`.

        The statement must not choose another format, delimiter, null string or encoding. Only the binary
        format can be detected. The server doesn't say what types the columns have; `Connection.stream()` is the
        better choice for typed rows.

        Returns:
            The text of each value, with `None` for NULL, or `None` after the last row.

        Raises:
            PostgresError: If the copy fails or uses the binary format.
        """
        if self._state[].format.is_binary:
            raise PostgresError("read_row() can't read the binary format", SqlState.FEATURE_NOT_SUPPORTED)
        guard case .some(line) = self.read() else:
            return None
        return _parse_row(Span(line), self._state[].format.column_count)

    def finish(mut self) raises ZouError -> Int64:
        """Reads and discards the remaining data. The end of a `with` block does this too.

        Returns:
            The number of rows the server copied, including those discarded; 0 if the copy failed.

        Raises:
            PostgresError: If the copy fails.
        """
        ref state = self._state[]
        if not state.done:
            state.check_open()
            state.done = True
            try:
                state.set_rows(state.conn[].db.end_copy_out(at_end=False))
            except e:
                raise _statement_error(e^, state.parsed)
        return state.rows

    def raise_if_error(self) raises ZouError:
        """Re-raises the error that ended a `for` loop, if there was one. The end of a `with` block does this too.

        Raises:
            ZouError: The error that stopped iteration.
        """
        if self._state[].error:
            raise self._state[].error.value().copy()

    def __iter__(self) -> Self:
        """Returns an iterator over the remaining data.

        Returns:
            The same copy.
        """
        return self

    def __next__(mut self) raises StopIteration -> List[Byte]:
        """Returns the next piece of data. An error is stored, for `raise_if_error()`.

        Returns:
            The data. See `read()`.

        Raises:
            StopIteration: At the end, or if the copy fails.
        """
        try:
            if case .some(data) = self.read():
                return data.copy()
        except e:
            self._state[].error = e^
        raise StopIteration()

    def __enter__(self) -> Self:
        """Enters a `with` block that raises the error a `for` loop inside it stopped at.

        Returns:
            The same copy.
        """
        return self

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, reading and discarding the remaining data.

        Raises:
            PostgresError: If the copy failed.
        """
        self.raise_if_error()
        _ = self.finish()

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error, reading and discarding the remaining data.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        self._state[].abandon()
        return False


def _parse_row(line: ImmSpan[Byte, _], column_count: Int) raises ZouError -> List[Optional[String]]:
    """Splits a line of COPY's text format into values.

    Args:
        line: The line, with or without its newline.
        column_count: The number of columns, to tell none from a single empty value.

    Returns:
        The values, with None for NULL.

    Raises:
        PostgresError: If the text is not UTF-8.
    """
    var values = List[Optional[String]](capacity=column_count)
    if column_count == 0:
        return values^
    var end = len(line)
    if end > 0 and line[end - 1] == _NEWLINE:
        end -= 1

    var start = 0
    while True:
        # Tabs inside values are escaped.
        var stop = start
        var has_escape = False
        while stop < end and line[stop] != _TAB:
            has_escape |= line[stop] == _BACKSLASH
            stop += 1
        var field = line[start:stop]
        if len(field) == 2 and field[0] == _BACKSLASH and field[1] == Byte(ord("N")):
            values.append(None)
        else:
            try:
                values.append(String(from_utf8=Span(_unescape(field))) if has_escape else String(from_utf8=field))
            except:
                raise PostgresError("the COPY data is not UTF-8", SqlState("22021"))
        if stop >= end:
            return values^
        start = stop + 1


def _unescape(field: ImmSpan[Byte, _]) -> List[Byte]:
    var out = List[Byte](capacity=len(field))
    var i = 0
    while i < len(field):
        var c = field[i]
        i += 1
        if c == _BACKSLASH and i < len(field):
            c = field[i]
            i += 1
            # The escapes the server writes. Any other character after a backslash stands for itself.
            if c == Byte(ord("b")):
                c = 8
            elif c == Byte(ord("f")):
                c = 12
            elif c == Byte(ord("n")):
                c = 10
            elif c == Byte(ord("r")):
                c = 13
            elif c == Byte(ord("t")):
                c = 9
            elif c == Byte(ord("v")):
                c = 11
        out.append(c)
    return out^
