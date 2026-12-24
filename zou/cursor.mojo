"""Server-side cursors."""
from zou.connection import Connection
from zou.error import ZouError
from zou.row import Rows
from zou.util import quote_identifier


struct Cursor[origin: MutOrigin](Movable):
    """A query whose rows are fetched in batches. Made by `Transaction.cursor()`.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        with db.transaction() as tx:
            tx.execute_batch("CREATE TEMP TABLE seen (x INT)")
            with tx.cursor("SELECT generate_series(1, $1::int)", [1000]) as cursor:
                while True:
                    var batch = cursor.fetch(100).map(lambda (row) raises: row.get[Int](0)).collect()
                    if len(batch) == 0:
                        break
                    _ = tx.execute("INSERT INTO seen SELECT unnest($1::int[])", (batch^,))
            tx.commit()
    ```

    It ends with the transaction, or when a savepoint made before it is rolled back. Fetching from it then raises an
    error. Every batch takes a round trip: `stream()` is faster if nothing else has to run on the connection.

    Parameters:
        origin: The origin of the transaction and connection.
    """

    var _conn: Pointer[Connection, Self.origin]
    """The connection."""
    var name: String
    """The cursor's name on the server, for `UPDATE ... WHERE CURRENT OF`. Quote it with `quote_identifier()`."""

    def __init__(out self, conn: Pointer[Connection, Self.origin], var name: String):
        """Wraps a cursor that has been declared.

        Args:
            conn: The connection.
            name: The cursor's name.
        """
        self._conn = conn
        self.name = name^

    def __deinit__(deinit self):
        """Closes the cursor, ignoring errors. If the connection is busy, it stays open until the transaction ends."""
        try:
            self._conn[].db.close_cursor(self.name^)
        except:
            pass

    def __enter__(var self) -> Self:
        """Enters a `with` block that closes the cursor at its end.

        Returns:
            The cursor.
        """
        return self^

    def fetch(mut self, count: Int) raises ZouError -> Rows:
        """Returns the next rows.

        Args:
            count: The maximum number of rows. If it is negative, the rows before the current one, last one first,
                which needs `scroll=True`.

        Returns:
            The rows; none after the last one.

        Raises:
            PostgresError: If the query fails, or the cursor has been closed.
        """
        return Rows(self._conn[].db.exec(String("FETCH FORWARD ", count, " FROM ", quote_identifier(self.name))))

    def fetch_all(mut self) raises ZouError -> Rows:
        """Returns all remaining rows.

        Returns:
            The rows.

        Raises:
            PostgresError: If the query fails, or the cursor has been closed.
        """
        return Rows(self._conn[].db.exec(String("FETCH ALL FROM ", quote_identifier(self.name))))

    def move(mut self, count: Int) raises ZouError -> Int64:
        """Skips rows.

        Args:
            count: The number of rows, negative to go back, which needs `scroll=True`.

        Returns:
            The number of rows skipped, less than `count` at the end.

        Raises:
            PostgresError: If the query fails, or the cursor has been closed.
        """
        var result = self._conn[].db.exec(String("MOVE FORWARD ", count, " FROM ", quote_identifier(self.name)))
        return result.affected_rows()

    def seek(mut self, position: Int) raises ZouError:
        """Moves to a row, so that `fetch()` returns the ones after it.

        Args:
            position: The number of the row, starting with 1. 0 is before the first one, and -1 the last one.
                Going back needs `scroll=True`.

        Raises:
            PostgresError: If the query fails, or the cursor has been closed.
        """
        _ = self._conn[].db.exec(String("MOVE ABSOLUTE ", position, " FROM ", quote_identifier(self.name)))
