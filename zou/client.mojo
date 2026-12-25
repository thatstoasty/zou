"""What connections, transactions and savepoints have in common."""
from zou.error import PostgresError, ZouError
from zou.row import Row, Rows, RowTransformFn


trait Client(Movable):
    """Something that runs SQL: a `Connection`, a `Transaction` or a `Savepoint`.

    A function that takes a `Client` works with all of them, so its caller decides whether it is part of a transaction:

    ```mojo
    from zou import Client, Connection

    def add_user[C: Client](mut db: C, name: String) raises -> Int:
        return db.one_column[Int]("INSERT INTO users (name) VALUES ($1) RETURNING id", (name,))

    def main() raises:
        var db = Connection.open()
        db.execute_batch("CREATE TEMPORARY TABLE users (id SERIAL, name TEXT)")
        print(add_user(db, "Alice"))
        with db.transaction() as tx:
            print(add_user(tx, "Bob"))
            tx.commit()
    ```

    It has the methods that are the same in all three. Those whose result borrows the connection, such as `prepare()`
    and `stream()`, are not among them.
    """

    def execute[P: AnyType](mut self, var sql: String, params: P = ()) raises ZouError -> Int64:
        """Runs a statement that doesn't return rows. See `Connection.execute`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL statement.
            params: The parameters to bind.

        Returns:
            The number of rows affected.

        Raises:
            ZouError: If the statement fails or returns rows.
        """
        ...

    def execute_batch[*Ts: Writable](mut self, *sql: *Ts) raises PostgresError:
        """Runs several statements. See `Connection.execute_batch`.

        Parameters:
            Ts: The types of the SQL pieces.

        Args:
            sql: The SQL, in pieces that are written together into one string.

        Raises:
            PostgresError: If a statement fails.
        """
        ...

    def query[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Rows:
        """Runs a query and returns its rows. See `Connection.query`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            params: The parameters to bind.

        Returns:
            The rows.

        Raises:
            ZouError: If the query fails.
        """
        ...

    def one_row[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Row:
        """Runs a query that returns exactly one row. See `Connection.one_row`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            params: The parameters to bind.

        Returns:
            The row.

        Raises:
            ZouError: If the query fails, or returns no rows or more than one.
        """
        ...

    def one_row[
        T: Movable & Deinitable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](mut self, var sql: String, var transform: F, params: P = ()) raises ZouError -> T:
        """Runs a query that returns exactly one row, and transforms it. See `Connection.one_row`.

        Parameters:
            T: The type to transform the row into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            transform: A function that takes a `Row` and returns a `T`.
            params: The parameters to bind.

        Returns:
            The transformed row.

        Raises:
            ZouError: If the query or the function fails, or the query returns no rows or more than one.
        """
        ...

    def maybe_one_row[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Optional[Row]:
        """Runs a query and returns its first row, if there is one. See `Connection.maybe_one_row`.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            params: The parameters to bind.

        Returns:
            The row, or None.

        Raises:
            ZouError: If the query fails.
        """
        ...

    def maybe_one_row[
        T: Movable,
        F: RowTransformFn[T],
        P: AnyType,
        //,
    ](mut self, var sql: String, var transform: F, params: P = ()) raises ZouError -> Optional[T]:
        """Runs a query and transforms its first row, if there is one. See `Connection.maybe_one_row`.

        Parameters:
            T: The type to transform the row into.
            F: The type of the transform function.
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            transform: A function that takes a `Row` and returns a `T`.
            params: The parameters to bind.

        Returns:
            The transformed row, or None.

        Raises:
            ZouError: If the query or the function fails.
        """
        ...

    def one_column[T: Movable, P: AnyType](mut self, var sql: String, params: P = ()) raises ZouError -> T:
        """Returns the first column of the first row. See `Connection.one_column`.

        Parameters:
            T: The type to retrieve the value as. Must conform to `FromSQL`.
            P: The type of the parameters to bind. Must conform to the `Params` trait.

        Args:
            sql: The SQL query.
            params: The parameters to bind.

        Returns:
            The value.

        Raises:
            ZouError: If the query fails, returns no rows, or the value can't be converted.
        """
        ...

    def notify(mut self, var channel: String, var payload: String = "") raises ZouError:
        """Sends a notification. See `Connection.notify`.

        Args:
            channel: The channel.
            payload: The message.

        Raises:
            ZouError: If the server refuses it.
        """
        ...

    def changes(self) -> Int64:
        """Returns the number of rows affected by the last statement. See `Connection.changes`.

        Returns:
            The number of rows.
        """
        ...
