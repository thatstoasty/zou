"""Rows that are read from the server while they are being used."""
from std.memory import ArcPointer
from zou.connection import Connection
from zou.error import PostgresError, ZouError, _statement_error
from zou.libpq.types import PGRES_COMMAND_OK, PGRES_TUPLES_CHUNK
from zou.placeholder import ParsedSql
from zou.result import RawResult
from zou.row import (
    BorrowedIterator,
    FallibleIterator,
    MappedRows,
    OwnedIterator,
    Row,
    RowSource,
    RowTransformFn,
    TypedRows,
    _finish_block,
    _finish_quietly,
)
from zou.sqlstate import SqlState
from zou.util import MoveDestructible


comptime DEFAULT_CHUNK_SIZE = 100
"""How many rows a stream holds in memory at a time, unless told otherwise."""


struct RowStream[origin: MutOrigin](FallibleIterator, RowSource):
    """The rows of a query, of which only one chunk is in memory at a time.

    Use it in a `with` block. A query can fail after it has returned some rows, and because a `for` loop
    can't raise, it is the end of the block that raises the error:

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        with db.stream("SELECT generate_series(1, $1::int)", [1000000]) as rows:
            for row in rows:
                print(row.get[Int](0))
    ```

    Until the last row has been read or the block has ended, the connection is busy: running anything else on
    it raises an error with the code `SqlState.OBJECT_IN_USE`. Leaving the block early reads and discards the
    remaining rows, so add a `LIMIT` to a query of which you only need the start.

    A `Row` stays valid for as long as you keep it, and keeps the chunk it came from in memory.

    Parameters:
        origin: The origin of the connection, statement or transaction the rows are read through.
    """

    comptime Element = Row
    """The type of elements produced by this iterator."""

    var _conn: Pointer[Connection, Self.origin]
    """The connection the rows come from."""
    var _parsed: ParsedSql
    """The SQL, to say where in it an error is."""
    var _interruptions: Int
    """The connection's count of interruptions when the stream started."""
    var _chunk: Optional[ArcPointer[RawResult]]
    """The rows received last, shared with every `Row` made from them."""
    var _next: Int
    """The position in the chunk of the next row to return."""
    var _done: Bool
    """Whether the server has sent everything, so that the connection no longer belongs to this stream."""
    var _current_row: Optional[Row]
    """The row `_advance()` moved to."""
    var error: Optional[ZouError]
    """The error that ended a `for` loop over these rows, if any."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], var parsed: ParsedSql):
        """Starts reading the results of a statement that was just sent.

        Args:
            conn: The connection it was sent on.
            parsed: The statement's SQL.
        """
        self._conn = conn
        self._parsed = parsed^
        self._interruptions = conn[].db.interruptions
        self._chunk = None
        self._next = 0
        self._done = False
        self._current_row = None
        self.error = None

    def __deinit__(deinit self):
        """Discards the rows that have not been read. Errors are ignored; a `with` block raises them."""
        _finish_quietly(self)

    def _rebind_origin[o: MutOrigin](deinit self) -> RowStream[o]:
        """Ties the stream to something else that keeps the connection alive.

        Parameters:
            o: The origin that must outlive the stream from now on.

        Returns:
            The same stream.
        """
        var stream = RowStream[o](self._conn.unsafe_origin_cast[o](), self._parsed^)
        stream._interruptions = self._interruptions
        stream._chunk = self._chunk^
        stream._next = self._next
        stream._done = self._done
        stream._current_row = self._current_row^
        stream.error = self.error^
        return stream^

    def _fetch(mut self) raises ZouError:
        """Waits for the next chunk.

        Raises:
            ZouError: If the query failed, or something else ended it.
        """
        ref conn = self._conn[]
        if self._interruptions != conn.db.interruptions:
            self._done = True
            raise PostgresError(
                "the transaction ended before all rows of the stream had been read", SqlState.NO_ACTIVE_SQL_TRANSACTION
            )
        try:
            var maybe = conn.db.next_result()
            if not maybe:
                self._done = True
                return
            var result = maybe.take()
            if result.status() != PGRES_TUPLES_CHUNK:
                # The rows are complete. Read on at once, to free the connection as soon as possible and
                # because committing a statement outside of a transaction can still fail.
                self._done = True
                conn.db.end_results()
                if result.status() == PGRES_COMMAND_OK:
                    conn._changes = result.affected_rows()
            self._chunk = ArcPointer(result^)
            self._next = 0
        except e:
            self._done = True
            raise _statement_error(e^, self._parsed)

    def _next_row(mut self) raises ZouError -> Optional[Row]:
        """Moves to the next row, waiting for the server if necessary. See `next()`.

        Returns:
            The next row, or `None` once every row has been returned.

        Raises:
            ZouError: If the query failed.
        """
        while True:
            if self._chunk and self._next < self._chunk.value()[].row_count:
                self._next += 1
                return Row(self._chunk.value(), self._next - 1)
            if self._done:
                return None
            self._fetch()

    def _finish(mut self) raises ZouError:
        """Reads and discards the remaining rows, so that the connection can be used again.

        Raises:
            ZouError: If the query failed.
        """
        self._chunk = None
        if self._done:
            return
        self._done = True
        # After an interruption, the connection may be busy with something else.
        if self._interruptions == self._conn[].db.interruptions:
            try:
                self._conn[].db.end_results()
            except e:
                raise _statement_error(e^, self._parsed)

    def next(mut self) raises ZouError -> Optional[Row]:
        """Returns the next row, waiting for the server if necessary.

        Returns:
            The next row, or `None` once every row has been returned.

        Raises:
            PostgresError: If the query failed. The rows before the failure that did not fill a chunk are lost.
        """
        return self._next_row()

    def _advance(mut self) raises ZouError -> Bool:
        """Moves to the next row.

        Returns:
            True if there is a next row, False when done.

        Raises:
            ZouError: If the query failed.
        """
        self._current_row = self._next_row()
        return Bool(self._current_row)

    def _current(mut self) raises ZouError -> Row:
        """Returns the row `_advance()` moved to.

        Returns:
            The row.
        """
        return self._current_row.value()

    def _set_error(mut self, var error: ZouError):
        """Stores the error that ended a `for` loop.

        Args:
            error: The error raised by `next()`.
        """
        self.error = error^

    def raise_if_error(self) raises ZouError:
        """Re-raises the error that ended a `for` loop, if there was one. The end of a `with` block does this too.

        Raises:
            ZouError: The error that stopped iteration.
        """
        if self.error:
            raise self.error.value().copy()

    def __enter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Enters a `with` block that raises the error a `for` loop inside it stopped at.

        Returns:
            An iterator over the rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, reading and discarding the remaining rows.

        Raises:
            ZouError: If the query failed.
        """
        _finish_block(self, self.error.copy())

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error, reading and discarding the remaining rows.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        _finish_quietly(self)
        return False

    def __iter__(mut self) -> BorrowedIterator[Self, origin_of(self)]:
        """Returns an iterator that borrows this stream, used when looping over a named variable.

        Returns:
            An iterator over the remaining rows.
        """
        return BorrowedIterator(Pointer(to=self))

    def __iter__(var self) -> OwnedIterator[Self]:
        """Returns an iterator that takes ownership of this stream, used when looping over a temporary.

        An error that ends such a loop is lost, so prefer a `with` block.

        Returns:
            An iterator over the rows.
        """
        return OwnedIterator(self^)

    def map[T: Movable, F: RowTransformFn[T], //](var self, var transform: F) -> MappedRows[T, F, Self]:
        """Returns an iterator that transforms each row using the provided function.

        Parameters:
            T: The target type to map each row to.
            F: The type of the transform function.

        Args:
            transform: A function (or capturing closure) that takes a `Row` and returns a `T`.

        Returns:
            An iterator that yields transformed rows.
        """
        return MappedRows[T, F, Self](self^, transform^)

    def as_type[T: MoveDestructible](var self) -> TypedRows[T, Self]:
        """Returns an iterator that converts each row into a `T`.

        Parameters:
            T: The type to convert each row into: a type that implements `FromSQL`, or a struct whose fields do, which
                are read from the columns with the same names.

        Returns:
            An iterator that yields converted rows.
        """
        return TypedRows[T, Self](self^)
