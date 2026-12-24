"""Reading and writing parts of large objects."""
from std.memory import ArcPointer
from zou.connection import Connection
from zou.error import PostgresError, ZouError
from zou.inner_connection import Parameter
from zou.libpq.types import Oid
from zou.sqlstate import SqlState
from zou.types.value_ref import ValueRef


comptime _INV_WRITE = 0x20000
comptime _INV_READ = 0x40000
comptime _MAX_PIECE = 16 << 20
"""How many bytes to transfer at once. The server holds each piece in memory, and has a limit of 1 GB."""


enum SeekFrom(Equatable, ImplicitlyCopyable, Writable):
    """What `LargeObject.seek()` counts from."""

    case start
    """The start of the object."""
    case current
    """The current position."""
    case end
    """The end of the object."""


struct LargeObject[origin: MutOrigin](ImplicitlyCopyable):
    """An open large object: up to 4 TB that can be read and written in parts. Made by `Transaction.open_large_object()`.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        with db.transaction() as tx:
            var oid = tx.create_large_object()
            with tx.open_large_object(oid) as file:
                file.write("hello world".as_bytes())
                _ = file.seek(6)
                print(String(from_utf8=file.read(5)))  # world
            tx.commit()
    ```

    Up to a few hundred megabytes, a `bytea` column is simpler: it needs no transaction and is deleted with its row.

    An object is open until the block or the transaction ends, or a savepoint made before it was opened is rolled
    back. Every method takes at least one round trip. Copies of a `LargeObject` are the same open object.

    Parameters:
        origin: The origin of the transaction and connection.
    """

    # This calls the server's functions with SQL. libpq's own `lo_*` functions use an interface that its manual calls
    # obsolete, and lose the error code.

    var _conn: Pointer[Connection, Self.origin]
    """The connection."""
    var _descriptor: Int
    """What the server knows the open object by."""
    var _transaction: Int
    """The connection's count of transactions when the object was opened. Later ones reuse the descriptors."""
    var _is_open: ArcPointer[Bool]
    """Whether `close()` has not been called."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], oid: Oid, *, read_only: Bool) raises ZouError:
        """Opens a large object.

        Args:
            conn: The connection, on which a transaction must be open.
            oid: The OID of the object.
            read_only: Whether to refuse writing.

        Raises:
            PostgresError: If there is no such object, or it may not be opened.
        """
        self._conn = conn
        self._transaction = conn[].transactions
        self._is_open = ArcPointer(True)
        self._descriptor = conn[].one_column[Int](
            "SELECT pg_catalog.lo_open($1::pg_catalog.oid, $2::pg_catalog.int4)",
            (oid, _INV_READ if read_only else _INV_READ | _INV_WRITE),
        )

    # There is no destructor that closes the object. That would abort the transaction if rolling back to a savepoint
    # had closed the object already, and the end of the transaction closes it anyway.

    def _in_transaction(self) -> Bool:
        return self._transaction == self._conn[].transactions and not self._conn[].is_autocommit()

    def _check_open(self) raises PostgresError:
        if not self._is_open[]:
            raise PostgresError("the large object has been closed", SqlState("55000"))
        if not self._in_transaction():
            raise PostgresError(
                "the transaction in which the large object was opened has ended", SqlState.NO_ACTIVE_SQL_TRANSACTION
            )

    def read(mut self, count: Int) raises ZouError -> List[Byte]:
        """Reads from the current position on, and moves it to the end of what was read.

        Args:
            count: The maximum number of bytes.

        Returns:
            The bytes, fewer than `count` only at the end of the object.

        Raises:
            PostgresError: If the server reports an error.
        """
        self._check_open()
        if count < 0:
            raise PostgresError("can't read a negative number of bytes", SqlState.INVALID_PARAMETER_VALUE)
        var bytes = List[Byte]()
        while len(bytes) < count:
            var size = min(count - len(bytes), _MAX_PIECE)
            var parameters = List[Parameter]()
            parameters.append(Parameter(ValueRef[ImmStaticOrigin].integer(Int64(self._descriptor))))
            parameters.append(Parameter(ValueRef[ImmStaticOrigin].integer(Int64(size))))
            var result = self._conn[].db.exec_params(
                "SELECT pg_catalog.loread($1::pg_catalog.int4, $2::pg_catalog.int4)", parameters, binary=True
            )
            var piece = result.value_ref(0, 0).as_blob()
            bytes.extend(piece)
            if len(piece) < size:
                break
        return bytes^

    def write(mut self, bytes: ImmSpan[Byte, _]) raises ZouError:
        """Writes at the current position, replacing what is there, and moves it to the end of what was written.

        Args:
            bytes: The bytes. The object grows if necessary; a gap before the position is filled with zeros.

        Raises:
            PostgresError: If the server reports an error, or the object was opened with `read_only`.
        """
        self._check_open()
        for start in range(0, len(bytes), _MAX_PIECE):
            var piece = bytes[start : min(start + _MAX_PIECE, len(bytes))]
            var parameters = List[Parameter]()
            parameters.append(Parameter(ValueRef[ImmStaticOrigin].integer(Int64(self._descriptor))))
            parameters.append(Parameter(ValueRef.blob(piece)))
            _ = self._conn[].db.exec_params(
                "SELECT pg_catalog.lowrite($1::pg_catalog.int4, $2::pg_catalog.bytea)", parameters
            )

    def seek(mut self, offset: Int, whence: SeekFrom = SeekFrom.start) raises ZouError -> Int:
        """Moves the current position.

        Args:
            offset: How many bytes to move, negative to go back.
            whence: What to count from.

        Returns:
            The new position, counted from the start.

        Raises:
            PostgresError: If the position would be negative.
        """
        self._check_open()
        var code: Int
        match whence:
            case .start:
                code = 0
            case .current:
                code = 1
            case .end:
                code = 2
        return self._conn[].one_column[Int](
            "SELECT pg_catalog.lo_lseek64($1::pg_catalog.int4, $2::pg_catalog.int8, $3::pg_catalog.int4)",
            (self._descriptor, offset, code),
        )

    def tell(self) raises ZouError -> Int:
        """Returns the current position.

        Returns:
            The position, counted from the start.

        Raises:
            PostgresError: If the server reports an error.
        """
        self._check_open()
        return self._conn[].one_column[Int]("SELECT pg_catalog.lo_tell64($1::pg_catalog.int4)", (self._descriptor,))

    def size(mut self) raises ZouError -> Int:
        """Returns the size of the object, leaving the position where it is. This takes three round trips.

        Returns:
            The number of bytes.

        Raises:
            PostgresError: If the server reports an error.
        """
        var position = self.tell()
        var size = self.seek(0, SeekFrom.end)
        _ = self.seek(position)
        return size

    def truncate(mut self, size: Int) raises ZouError:
        """Cuts the object off, or extends it with zeros. The position stays where it is.

        Args:
            size: The new size.

        Raises:
            PostgresError: If the server reports an error, or the object was opened with `read_only`.
        """
        self._check_open()
        _ = self._conn[].one_column[Int](
            "SELECT pg_catalog.lo_truncate64($1::pg_catalog.int4, $2::pg_catalog.int8)", (self._descriptor, size)
        )

    def close(mut self) raises ZouError:
        """Closes the object before the transaction ends. The end of a `with` block does this too.

        Raises:
            PostgresError: If the server reports an error.
        """
        self._check_open()
        self._is_open[] = False
        _ = self._conn[].one_column[Int]("SELECT pg_catalog.lo_close($1::pg_catalog.int4)", (self._descriptor,))

    def __enter__(self) -> Self:
        """Enters a `with` block that closes the object at its end.

        Returns:
            The object.
        """
        return self

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, closing the object unless that, or the end of the transaction, has happened.

        Raises:
            PostgresError: If the server reports an error.
        """
        if self._is_open[] and self._in_transaction():
            self.close()

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error. The object is closed when the transaction ends.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        return False
