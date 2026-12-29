"""Result rows."""
from std.builtin.rebind import downcast
from std.memory import ArcPointer, MaybeUninit
from zou.error import ColumnConversionError, ColumnError, ZouError
from zou.result import RawResult
from zou.types.from_sql import FromSQL, FromSQLError
from zou.types.value_ref import ValueRef
from zou.util import MoveDestructible


@fieldwise_init
struct InvalidColumnIndexError(Copyable, Writable):
    """An error type for a column index that is out of range for the result set."""

    var index: Int
    """The column index that was requested."""
    var column_count: Int
    """The number of columns in the result set."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message to the provided writer.

        Args:
            writer: A mutable reference to a Writer where the error message will be written.
        """
        writer.write(t"column index {self.index} is out of range for a result with {self.column_count} column(s)")


@fieldwise_init
struct InvalidColumnNameError(Copyable, Writable):
    """An error type for invalid column name indexing."""

    var column: String
    """The name of the column that was attempted to be accessed."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the error message to the provided writer.

        Args:
            writer: A mutable reference to a Writer where the error message will be written.
        """
        writer.write(t"the result has no column named '{self.column}'")


def _eq_ignore_ascii_case(a: ImmSpan[Byte, _], b: ImmSpan[Byte, _]) -> Bool:
    """Compares two byte spans, ignoring the case of ASCII letters."""
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        var x = a[i]
        var y = b[i]
        if x != y and not (x ^ y == 0x20 and 97 <= (x | 0x20) <= 122):
            return False
    return True


trait RowIndex:
    """A trait for types that can be used to index columns in a Row."""

    def idx(self, row: Row) raises ColumnError -> UInt:
        """Convert this index type to a UInt column index.

        Args:
            row: The row to index into.

        Returns:
            A UInt representing the column index (0-based).

        Raises:
            ZouError: If the index cannot be converted to a valid column index.
        """
        ...


__extension SIMD(RowIndex):
    def idx(self, row: Row) raises ColumnError -> UInt:
        """Convert this index type to a UInt column index.

        Args:
            self: Temporary docstring due to extension bug.
            row: The row to index into.

        Returns:
            A UInt representing the column index (0-based).

        Raises:
            InvalidColumnIndexError: If the index cannot be converted to a valid column index.
        """
        comptime assert Self.length == 1, "RowIndex must be a scalar SIMD value (length == 1)."
        if self < 0 or UInt(self) >= row.column_count():
            raise InvalidColumnIndexError(Int(self), Int(row.column_count()))

        return UInt(self)


__extension String(RowIndex):
    def idx(self, row: Row) raises ColumnError -> UInt:
        """Convert this index type to a UInt column index.

        Args:
            self: Temporary docstring due to extension bug.
            row: The row to index into.

        Returns:
            A UInt representing the column index (0-based).

        Raises:
            InvalidColumnNameError: If no column with the specified name exists.
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        return row.column_index(self)


__extension StringSpan(RowIndex):
    def idx(self, row: Row) raises ColumnError -> UInt:
        """Convert this index type to a UInt column index.

        Args:
            self: Temporary docstring due to extension bug.
            row: The row to index into.

        Returns:
            A UInt representing the column index (0-based).

        Raises:
            InvalidColumnNameError: If no column with the specified name exists.
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        return row.column_index(self)


@fieldwise_init
struct RowTransformError(Copyable, Writable):
    """An error that occurs during the transformation of a Row into a value of type T."""

    var error: Error
    """The underlying error that caused the transformation to fail."""

    def write_to(self, mut writer: Some[Writer]):
        """Writes the message of the error that the function raised.

        Args:
            writer: The writer to write to.
        """
        writer.write(self.error)


comptime RowTransformFn[T: Movable] = def(Row) raises -> T
"""A function signature trait for a function that transforms a Row into a value of type T.

It has no `thin`, so it is a trait rather than a function pointer type: plain functions and
capturing closures both conform, e.g. `def f(row: Row) raises -> T` or a nested
`def f(row: Row) raises {var x} -> T`. Pass one as an argument, `stmt.query(f)`.
Any error it raises is wrapped in a `RowTransformError`.

Parameters:
    T: The target type to transform the Row into.
"""


struct Row(ImplicitlyCopyable, Writable):
    """Represents a single row in the result set of a SQL query.

    Use `get[T]()` to read a column: `get[String]()`, `get[List[Byte]]()`, `get[Int64]()`, or
    `get[Optional[Int64]]()` for a nullable column. `get_ref()` reads one without copying text or bytes.

    The whole result is in memory, and every `Row` shares ownership of it. A `Row` therefore stays valid
    for as long as you keep it, even after the statement has run again or the connection is closed. It
    also keeps the memory of the entire result in use, so copy out what you need to hold on to.
    """

    var _result: ArcPointer[RawResult]
    """The result the row belongs to."""
    var _index: Int
    """The 0-based position of the row in the result."""

    def __init__(out self, result: ArcPointer[RawResult], index: Int):
        """Creates a row.

        Args:
            result: The result the row belongs to.
            index: The 0-based position of the row. Must be in range.
        """
        self._result = result
        self._index = index

    def column_count(self) -> UInt:
        """Returns the number of columns.

        Returns:
            The number of columns.
        """
        return UInt(len(self._result[].columns))

    def column_name(self, idx: UInt) raises InvalidColumnIndexError -> String:
        """Returns the name of a column.

        Args:
            idx: The column index (0-based).

        Returns:
            The name.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
        """
        self._check_index(idx)
        return self._result[].columns[Int(idx)].name.copy()

    def column_index(self, name: StringSpan) raises InvalidColumnNameError -> UInt:
        """Returns the index of the first column with the given name, ignoring ASCII case.

        Args:
            name: The name of the column.

        Returns:
            The column index (0-based).

        Raises:
            InvalidColumnNameError: If no column with the specified name exists.
        """
        for i in range(len(self._result[].columns)):
            if _eq_ignore_ascii_case(name.as_bytes(), self._result[].columns[i].name.as_bytes()):
                return UInt(i)
        raise InvalidColumnNameError(String(name))

    def _check_index(self, idx: UInt) raises InvalidColumnIndexError:
        if idx >= self.column_count():
            raise InvalidColumnIndexError(Int(idx), Int(self.column_count()))

    def _value(self, idx: UInt) raises FromSQLError -> ValueRef[origin_of(self)]:
        # The `ArcPointer` in `self` keeps the result alive for as long as `self` is.
        return self._result[].value_ref(self._index, Int(idx)).unsafe_origin_cast[origin_of(self)]()

    def write_to(self, mut writer: Some[Writer]):
        """Writes a string representation of the row to the provided writer.

        Args:
            writer: A mutable reference to a Writer where the row representation will be written.
        """
        writer.write_string("(")
        for i in range(self.column_count()):
            if i > 0:
                writer.write_string(", ")
            # `Writable` can't raise, so a column that can't be read is written as an error.
            try:
                writer.write(self._value(UInt(i)))
            except e:
                writer.write("<error: ", e, ">")
        writer.write_string(")")

    def _conversion_error(self, idx: UInt, var error: FromSQLError) -> ColumnConversionError:
        return ColumnConversionError(idx, self._result[].columns[Int(idx)].name.copy(), error^)

    def get_ref(self, idx: Some[RowIndex]) raises ColumnError -> ValueRef[origin_of(self)]:
        """Gets a borrowed `ValueRef` view of the specified column.

        Text and bytes are not copied: the `ValueRef` points into the result, and keeps this `Row` alive.

        Args:
            idx: The column index (0-based) or name.

        Returns:
            A `ValueRef` borrowing the column's value.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
            InvalidColumnNameError: If no column has the name.
        """
        var i = idx.idx(self)
        self._check_index(i)
        try:
            return self._value(i)
        except e:
            raise self._conversion_error(i, e^)

    def get[S: Movable, I: AnyType](self, idx: I) raises ColumnError -> S:
        """Gets a value of type S from the specified column.

        Parameters:
            S: The type to convert the column value to. Must conform to `FromSQL`: the integer and
               floating point types, String, Bool, List[Byte], NoneType, and Optional of any of them.
            I: The type used to specify the column. Can be an integer (0-based), String, or StringSpan.

        Args:
            idx: The column index (0-based) or name.

        Returns:
            An object of type `S`.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
            InvalidColumnNameError: If no column has the name.
            ColumnConversionError: If the column value cannot be converted to type `S`.
        """
        comptime assert conforms_to(
            S, FromSQL
        ), t"S must implement `FromSQL`. {reflect[S].name()} does not implement `FromSQL`."
        comptime assert conforms_to(
            I, RowIndex
        ), t"I must implement `RowIndex`. {reflect[I].name()} does not implement `RowIndex`."

        var i = idx.idx(self)
        self._check_index(i)
        try:
            return downcast[S, FromSQL](self._value(i))
        except e:
            raise self._conversion_error(i, e^)


trait FallibleIterator(Deinitable, Movable):
    """An iterator whose `next()` raises the errors it encounters.

    Mojo `for` loops treat any error raised from `__next__` as the end of
    iteration, so a `for` loop cannot surface a
    failed row conversion. Types implementing this trait expose a raising
    `next()`, and their `for`-loop iterators store the error that ended
    iteration so it can be re-raised afterwards with `raise_if_error()`.
    """

    comptime Element: Movable
    """The type of elements produced by this iterator."""

    def _advance(mut self) raises ZouError -> Bool:
        """Moves to the next element.

        Split from `_current()` so callers never hold an empty
        `Optional[Element]`, which cannot be dropped when `Element` is a
        linear type.

        Returns:
            True if there is a next element, False when iteration is complete.

        Raises:
            ZouError: If advancing fails.
        """
        ...

    def _current(mut self) raises ZouError -> Self.Element:
        """Produces the element that `_advance()` just moved to.

        Returns:
            The current element.

        Raises:
            ZouError: If producing the element fails.
        """
        ...

    def _set_error(mut self, var error: ZouError):
        """Stores the error that ended a `for` loop over this iterator.

        Args:
            error: The error raised by `next()`.
        """
        ...


trait RowSource(Deinitable, Movable):
    """Where mapped rows come from: `Rows`, which are in memory, or a `RowStream`, which is still being read."""

    def _next_row(mut self) raises ZouError -> Optional[Row]:
        """Moves to the next row.

        Returns:
            The next row, or `None` once every row has been returned.

        Raises:
            ZouError: If reading the row fails.
        """
        ...

    def _finish(mut self) raises ZouError:
        """Discards the rows that have not been read, so that the connection can be used again.

        Raises:
            ZouError: If the query fails before its end.
        """
        ...


trait _ResettableSource(RowSource):
    """A `RowSource` that can start again from its first row."""

    def reset(mut self):
        """Starts again from the first row."""
        ...


def _finish_quietly(mut rows: Some[RowSource]):
    """Ends a `with` block that raised: its error matters more than another one from the query."""
    try:
        rows._finish()
    except:
        pass


def _finish_block(mut rows: Some[RowSource], error: Optional[ZouError]) raises ZouError:
    """Ends a `with` block that did not raise.

    Args:
        rows: The rows the block was reading.
        error: The error that ended a `for` loop in the block, if any.
    """
    if error:
        _finish_quietly(rows)
        raise error.value().copy()
    rows._finish()


struct BorrowedIterator[I: FallibleIterator, origin: MutOrigin](ImplicitlyCopyable, Iterator):
    """An iterator over a `FallibleIterator` that is borrowed, not consumed.

    Returned by `__iter__` when looping over a named variable, so the variable
    is still available after the loop for `raise_if_error()`. Also what a `with` block
    is given, which reports the error itself when it ends.

    Parameters:
        I: The underlying fallible iterator type.
        origin: The origin of the borrowed iterator.
    """

    comptime Element = Self.I.Element
    """The type of elements produced by this iterator."""

    var inner: Pointer[Self.I, Self.origin]
    """The borrowed fallible iterator."""

    def __init__(out self, inner: Pointer[Self.I, Self.origin]):
        """Initializes the iterator.

        Args:
            inner: The fallible iterator to borrow.
        """
        self.inner = inner

    def __iter__(self) -> Self:
        """Returns the iterator itself.

        Returns:
            The iterator.
        """
        return self

    def next(mut self) raises ZouError -> Optional[Self.Element]:
        """Returns the next element, or raises the error a `for` loop would stop at.

        Returns:
            The next element, or `None` when there are no more.

        Raises:
            ZouError: If producing the element fails.
        """
        if not self.inner[]._advance():
            return None
        return self.inner[]._current()

    def collect(mut self) raises ZouError -> List[Self.Element] where conforms_to(Self.Element, Deinitable):
        """Collects the remaining elements into a `List`.

        Returns:
            A `List` containing every remaining element.

        Raises:
            ZouError: If producing an element fails.
        """
        var result = List[Self.Element]()
        while self.inner[]._advance():
            result.append(self.inner[]._current())
        return result^

    def __next__(mut self) raises StopIteration -> Self.Element:
        """Returns the next element.

        If the underlying `next()` raises, the error is stored on the borrowed
        iterator and iteration stops.

        Returns:
            The next element.

        Raises:
            StopIteration: When there are no more elements, or an error occurred.
        """
        try:
            if self.inner[]._advance():
                return self.inner[]._current()
        except e:
            self.inner[]._set_error(e^)
        raise StopIteration()


struct OwnedIterator[I: FallibleIterator](Iterator, Movable):
    """A `for`-loop iterator that takes ownership of a `FallibleIterator`.

    Returned by `__iter__` when looping over a temporary (for example
    `for x in stmt.query[T]():`). An error that ends such a loop cannot be
    observed afterwards; loop over a named variable, or call `next()` or
    `collect()`, when errors matter.

    Parameters:
        I: The underlying fallible iterator type.
    """

    comptime Element = Self.I.Element
    """The type of elements produced by this iterator."""

    var inner: Self.I
    """The owned fallible iterator."""

    def __init__(out self, var inner: Self.I):
        """Initializes the iterator.

        Args:
            inner: The fallible iterator to take ownership of.
        """
        self.inner = inner^

    def __next__(mut self) raises StopIteration -> Self.Element:
        """Returns the next element.

        Returns:
            The next element.

        Raises:
            StopIteration: When there are no more elements, or an error occurred.
        """
        try:
            if self.inner._advance():
                return self.inner._current()
        except e:
            self.inner._set_error(e^)
        raise StopIteration()


struct Rows(Iterator, _ResettableSource):
    """The rows produced by executing a query.

    Step through them with `next()` or a `for` loop. The query has already finished and the rows are all
    in memory, so iterating can't fail, stopping early costs nothing, and the statement and its
    connection can be used for something else in the meantime.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        var stmt = db.prepare("SELECT 1 UNION ALL SELECT 2")
        for row in stmt.query():
            print(row.get[Int](0))
    ```
    """

    comptime Element = Row
    """The type of elements produced by this iterator."""

    var _result: ArcPointer[RawResult]
    """The query's result, shared with every `Row`."""
    var _next: Int
    """The position of the next row to return."""

    def __init__(out self, var result: RawResult):
        """Initializes the rows.

        Args:
            result: The query's result.
        """
        self._result = ArcPointer(result^)
        self._next = 0

    def next(mut self) -> Optional[Row]:
        """Advances to the next row.

        Returns:
            The next row, or `None` once every row has been returned.
        """
        if self._next >= self._result[].row_count:
            return None
        self._next += 1
        return Row(self._result, self._next - 1)

    def __next__(mut self) raises StopIteration -> Row:
        """Returns the next row.

        Returns:
            The next row.

        Raises:
            StopIteration: When there are no more rows.
        """
        guard case .some(row) = self.next() else:
            raise StopIteration()
        return row

    def _next_row(mut self) raises ZouError -> Optional[Row]:
        """Advances to the next row. See `next()`.

        Returns:
            The next row, or `None` once every row has been returned.
        """
        return self.next()

    def _finish(mut self) raises ZouError:
        """Does nothing: the rows are in memory."""
        pass

    def raise_if_error(self):
        """Does nothing: iterating over rows can't fail. Kept so code written for slight still compiles."""
        pass

    def reset(mut self):
        """Starts again from the first row, without running the query again."""
        self._next = 0

    def __iter__(mut self) -> RowsIterator[origin_of(self)]:
        """Returns an iterator that borrows these rows, used when looping over a named variable.

        Returns:
            An iterator over the remaining rows.
        """
        return RowsIterator(Pointer(to=self))

    def __iter__(var self) -> Self:
        """Returns an iterator that takes ownership of these rows, used when looping over a temporary.

        Returns:
            The rows.
        """
        return self^

    def map[T: Movable, F: RowTransformFn[T], //](var self, var transform: F) -> MappedRows[T, F]:
        """Returns an iterator that transforms each row using the provided function.

        Parameters:
            T: The target type to map each row to.
            F: The type of the transform function.

        Args:
            transform: A function (or capturing closure) that takes a `Row` and returns a `T`.

        Returns:
            An iterator that yields transformed rows.
        """
        return MappedRows(self^, transform^)

    def as_type[T: MoveDestructible](var self) -> TypedRows[T]:
        """Returns an iterator that converts each row into a `T`.

        Parameters:
            T: The type to convert each row into: a type that implements `FromSQL`, or a struct whose fields do, which are read
                from the columns with the same names.

        Returns:
            An iterator that yields converted rows.
        """
        return TypedRows[T](self^)


struct RowsIterator[origin: MutOrigin](Iterator, Movable):
    """A `for`-loop iterator over a borrowed `Rows`.

    Parameters:
        origin: The origin of the borrowed `Rows`.
    """

    comptime Element = Row
    """The type of elements produced by this iterator."""

    var rows: Pointer[Rows, Self.origin]
    """The borrowed rows."""

    def __init__(out self, rows: Pointer[Rows, Self.origin]):
        """Initializes the iterator.

        Args:
            rows: The rows to borrow.
        """
        self.rows = rows

    def __next__(mut self) raises StopIteration -> Row:
        """Returns the next row.

        Returns:
            The next row.

        Raises:
            StopIteration: When there are no more rows.
        """
        return self.rows[].__next__()


struct MappedRows[T: Movable, F: RowTransformFn[T], R: RowSource = Rows](FallibleIterator):
    """An iterator that transforms rows using a mapping function.

    Errors from `transform` are raised by `next()` and `collect()`. Because a `for` loop cannot
    raise, it stops on the first error instead: use a `with` block, which raises the
    error at its end, or loop over a named variable and call `raise_if_error()` afterwards.

    Parameters:
        T: The target type to map each row to.
        F: The type of the function applied to each row.
        R: Where the rows come from.
    """

    comptime Element = Self.T
    """The type of elements produced by this iterator."""

    var rows: Self.R
    """The underlying rows."""
    var _current_row: Optional[Row]
    """The row `_advance()` moved to."""
    var error: Optional[ZouError]
    """The error that ended a `for` loop over these rows, if any."""
    var transform: Self.F
    """The function to apply to each row."""

    def __init__(out self, var rows: Self.R, var transform: Self.F):
        """Initializes a new MappedRows iterator.

        Args:
            rows: The underlying rows to transform.
            transform: The function to apply to each row.
        """
        self.rows = rows^
        self._current_row = None
        self.error = None
        self.transform = transform^

    def next(mut self) raises ZouError -> Optional[Self.T]:
        """Returns the next transformed row.

        Returns:
            The next row transformed by the mapping function, or `None` once
            every row has been returned.

        Raises:
            RowTransformError: If the transformation fails.
        """
        if not self._advance():
            return None
        return self._current()

    def _advance(mut self) raises ZouError -> Bool:
        """Moves to the next row.

        Returns:
            True if there is a next row, False when done.

        Raises:
            ZouError: If reading the row fails, which can only happen for streamed rows.
        """
        self._current_row = self.rows._next_row()
        return Bool(self._current_row)

    def _current(mut self) raises ZouError -> Self.T:
        """Transforms the row `_advance()` moved to.

        Returns:
            The transformed row.

        Raises:
            RowTransformError: If the transformation fails.
        """
        try:
            return self.transform(self._current_row.value())
        except e:
            raise ZouError(RowTransformError(e^))

    def _set_error(mut self, var error: ZouError):
        """Stores the error that ended a `for` loop.

        Args:
            error: The error raised by `next()`.
        """
        self.error = error^

    def raise_if_error(self) raises ZouError:
        """Re-raises the error that ended a `for` loop, if there was one.

        Raises:
            ZouError: The error that stopped iteration.
        """
        if self.error:
            raise self.error.value().copy()

    def __enter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Enters a `with` block that raises the error a `for` loop inside it stopped at.

        Returns:
            An iterator over these rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, discarding rows that have not been read.

        Raises:
            ZouError: The error that ended a `for` loop in the block, or that the query failed with.
        """
        _finish_block(self.rows, self.error)

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        _finish_quietly(self.rows)
        return False

    def reset(mut self) where conforms_to(Self.R, _ResettableSource):
        """Starts again from the first row, without running the query again. Not available for streamed rows."""
        self.rows.reset()
        self.error = None

    def __iter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Returns an iterator that borrows these rows.

        Returns:
            An iterator over the transformed rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __iter__(var self) -> OwnedIterator[Self]:
        """Returns an iterator that takes ownership of these rows.

        Returns:
            An iterator over the transformed rows.
        """
        return OwnedIterator(self^)

    def collect(mut self) raises ZouError -> List[Self.T] where conforms_to(Self.T, Deinitable):
        """Collects the remaining transformed rows into a `List`.

        Returns:
            A `List` containing every remaining transformed row.

        Raises:
            RowTransformError: If the transformation fails.
        """
        var result = List[Self.T]()
        while self._advance():
            result.append(self._current())
        return result^

    def collect(var self) raises ZouError -> List[Self.T] where conforms_to(Self.T, Deinitable):
        """Collects the remaining transformed rows into a `List`.

        Returns:
            A `List` containing every remaining transformed row.

        Raises:
            RowTransformError: If the transformation fails.
        """
        var result = List[Self.T]()
        while self._advance():
            result.append(self._current())
        return result^


def _deinit_leading_fields[T: AnyType](mut target: T, count: Int):
    """Destroys the first `count` fields of a partially initialized struct, leaving the rest alone.

    Parameters:
        T: The struct type. Its fields must be `Movable & Deinitable`.

    Args:
        target: The struct, whose own destructor must not run afterwards.
        count: How many fields, in declaration order, are initialized.
    """
    comptime field_types = reflect[T].field_types()
    comptime for i in range(reflect[T].field_count()):
        if i < count:
            ref field = __struct_field_ref(i, target)
            Pointer(to=field).unsafe_bitcast[downcast[field_types[i], MoveDestructible]]().unsafe_deinit_pointee()


struct TypedRows[T: MoveDestructible, R: RowSource = Rows](FallibleIterator):
    """An iterator that converts each row into a `T`.

    If `T` implements `FromSQL`, the query must return one column, which is converted to `T`. Otherwise `T` must be a
    struct, and each field is read from the column with the same name, ignoring ASCII case, in whatever order the
    query returns them. The query must then return exactly one column per field.

    Errors from converting a column are raised by `next()` and `collect()`. Because a `for` loop cannot
    raise, it stops on the first error instead: use a `with` block, which raises the
    error at its end, or loop over a named variable and call `raise_if_error()` afterwards.

    Parameters:
        T: The type to convert each row into: a type that implements `FromSQL`, or a struct whose fields do.
        R: Where the rows come from.
    """

    comptime Element = Self.T
    """The type of elements produced by this iterator."""

    var rows: Self.R
    """The underlying rows."""
    var _current_row: Optional[Row]
    """The row `_advance()` moved to."""
    var _columns: List[Int]
    """The column each field of `T` is read from, in field order, or the only column if `T` implements `FromSQL`.
    Empty until the first row is converted. Every row of a result has the same columns."""
    var error: Optional[ZouError]
    """The error that ended a `for` loop over these rows, if any."""

    def __init__(out self, var rows: Self.R):
        """Initializes a new TypedRows iterator.

        Args:
            rows: The underlying rows to convert.
        """
        self.rows = rows^
        self._current_row = None
        self._columns = []
        self.error = None

    @staticmethod
    def _match_columns(row: Row) raises ZouError -> List[Int]:
        """Finds the column each field of `T` is read from, by name, or the only column if `T` implements `FromSQL`.

        Args:
            row: A row of the result whose columns to match.

        Returns:
            The column indexes, in field order.

        Raises:
            RowTransformError: If the columns and the fields don't match one to one, or `T` implements `FromSQL` and
                there isn't exactly one column.
        """
        comptime r = reflect[Self.T]
        var column_count = Int(row.column_count())
        comptime if conforms_to(Self.T, FromSQL):
            if column_count != 1:
                raise RowTransformError(
                    t"Expected one column to convert to '{r.name()}', but the query returned {column_count}."
                )
            return [0]

        comptime assert r.is_struct(), "TypedRows can only transform to struct types."

        comptime field_count = r.field_count()
        comptime field_names = r.field_names()

        if field_count != column_count:
            raise RowTransformError(
                (
                    t"Field count mismatch: struct '{r.name()}' has {Int(field_count)} fields, but query"
                    t" returned {column_count} columns."
                ),
            )

        var columns = List[Int](capacity=field_count)
        comptime for i in range(field_count):
            comptime field_name = field_names[i]
            var column: Int
            try:
                column = Int(row.column_index(field_name))
            except:
                var names = List[String](capacity=column_count)
                for j in range(column_count):
                    names.append(row._result[].columns[j].name.copy())
                raise RowTransformError(
                    (
                        t"No column named '{field_name}' for that field of struct '{r.name()}'. The query returned:"
                        t" {', '.join(names)}. Rename a column with `AS`."
                    ),
                )
            # Only possible if two field names differ by case alone. As the counts are equal, every column is
            # used exactly once if none is used twice.
            if column in columns:
                raise RowTransformError(
                    t"Column '{field_name}' matches more than one field of struct '{r.name()}'.",
                )
            columns.append(column)
        return columns^

    @staticmethod
    def _transform(row: Row, columns: List[Int]) raises ZouError -> Self.T:
        """Transforms a Row into the target type T.

        Args:
            row: The Row to transform.
            columns: The column to read each field from, in field order.

        Returns:
            The transformed value of type T.

        Raises:
            InvalidColumnIndexError: If the column index is out of bounds.
            ColumnConversionError: If the column value cannot be converted to type `S`.
        """
        comptime if conforms_to(Self.T, FromSQL):
            return row.get[Self.T](columns[0])

        comptime r = reflect[Self.T]
        comptime field_count = r.field_count()
        comptime field_names = r.field_names()
        comptime field_types = r.field_types()

        # Write each field straight into uninitialized storage, so `T` needs no default constructor.
        # If a column fails, only the fields already written may be destroyed.
        var slot = MaybeUninit[Self.T]()
        var initialized = 0
        try:
            comptime for i in range(field_count):
                comptime field_name = field_names[i]
                comptime field_type = field_types[i]
                comptime assert conforms_to(
                    field_type, FromSQL
                ), t"Field '{field_name}' of struct '{r.name()}' does not implement FromSQL."
                comptime assert conforms_to(
                    field_type, MoveDestructible
                ), t"Field '{field_name}' of struct '{r.name()}' does not conform to `Movable & Deinitable`."

                comptime FieldType = downcast[field_type, MoveDestructible]
                ref field = __struct_field_ref(i, slot.unsafe_assume_init())
                Pointer(to=field).unsafe_bitcast[FieldType]().unsafe_write(row.get[FieldType](columns[i]))
                initialized = i + 1
        except e:
            _deinit_leading_fields(slot.unsafe_assume_init(), initialized)
            slot^.unsafe_forget()
            raise e^

        return slot^.unsafe_assume_init()

    def next(mut self) raises ZouError -> Optional[Self.T]:
        """Returns the next converted row.

        Returns:
            The next row converted to `T`, or `None` once every row has been
            returned.

        Raises:
            ZouError: If the row could not be converted to `T`.
        """
        if not self._advance():
            return None
        return self._current()

    def _advance(mut self) raises ZouError -> Bool:
        """Moves to the next row.

        Returns:
            True if there is a next row, False when done.

        Raises:
            ZouError: If reading the row fails, which can only happen for streamed rows.
        """
        self._current_row = self.rows._next_row()
        return Bool(self._current_row)

    def _current(mut self) raises ZouError -> Self.T:
        """Converts the row `_advance()` moved to.

        Returns:
            The converted row.

        Raises:
            RowTransformError: If the transformation fails.
            InvalidColumnIndexError: If the column index is out of bounds.
            ColumnConversionError: If the column value cannot be converted to type `S`.
        """
        ref row = self._current_row.value()
        if not self._columns:
            self._columns = Self._match_columns(row)
        return Self._transform(row, self._columns)

    def _set_error(mut self, var error: ZouError):
        """Stores the error that ended a `for` loop.

        Args:
            error: The error raised by `next()`.
        """
        self.error = error^

    def raise_if_error(self) raises ZouError:
        """Re-raises the error that ended a `for` loop, if there was one.

        Raises:
            ZouError: The error that stopped iteration.
        """
        if self.error:
            raise self.error.value().copy()

    def __enter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Enters a `with` block that raises the error a `for` loop inside it stopped at.

        Returns:
            An iterator over these rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, discarding rows that have not been read.

        Raises:
            ZouError: The error that ended a `for` loop in the block, or that the query failed with.
        """
        _finish_block(self.rows, self.error)

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        _finish_quietly(self.rows)
        return False

    def reset(mut self) where conforms_to(Self.R, _ResettableSource):
        """Starts again from the first row, without running the query again. Not available for streamed rows."""
        self.rows.reset()
        self.error = None

    def __iter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Returns an iterator that borrows these rows.

        Returns:
            An iterator over the converted rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __iter__(var self) -> OwnedIterator[Self]:
        """Returns an iterator that takes ownership of these rows.

        Returns:
            An iterator over the converted rows.
        """
        return OwnedIterator(self^)

    def collect(mut self) raises ZouError -> List[Self.T]:
        """Collects the remaining converted rows into a `List`.

        Returns:
            A `List` containing every remaining converted row.

        Raises:
            RowTransformError: If the transformation fails.
        """
        var result = List[Self.T]()
        while self._advance():
            result.append(self._current())
        return result^

    def collect(var self) raises ZouError -> List[Self.T]:
        """Collects the remaining converted rows into a `List`.

        Returns:
            A `List` containing every remaining converted row.

        Raises:
            RowTransformError: If the transformation fails.
        """
        var result = List[Self.T]()
        while self._advance():
            result.append(self._current())
        return result^


struct StatementResult(Movable):
    """What a statement returned, whether that is rows or not."""

    var changes: Int64
    """The number of rows the statement inserted, updated, deleted or returned."""
    var rows: Rows
    """The rows it returned, if it does that."""

    def __init__(out self, var result: RawResult):
        """Wraps a result.

        Args:
            result: The result.
        """
        self.changes = result.affected_rows()
        self.rows = Rows(result^)
