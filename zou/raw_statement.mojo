"""A prepared statement and its bound parameters. Not meant for library consumers; use `Statement`."""
from zou.error import PostgresError
from zou.inner_connection import InnerConnection, Parameter
from zou.placeholder import ParsedSql
from zou.result import Column, _prefers_binary


struct RawStatement(
    not Deinitable else "RawStatement must be explicitly destroyed. Use finalize() or forget().", Movable
):
    """A statement that exists on the server, or one that will be sent when it is run."""

    var name: String
    """The statement's name on the server. Empty if it is not prepared but sent along with each execution."""
    var parsed: ParsedSql
    """The SQL."""
    var columns: List[Column]
    """The columns the statement returned when it was prepared; empty for an unprepared statement."""
    var binary: Bool
    """Whether to ask for the rows in the binary format. Only a prepared statement's columns are known in time."""
    var parameters: List[Parameter]
    """The bound parameters. They start out as NULL and keep their value until bound again."""

    def __init__(
        out self,
        var parsed: ParsedSql,
        var name: String = "",
        var columns: List[Column] = [],
    ):
        """Wraps a statement.

        Args:
            parsed: The SQL.
            name: The statement's name on the server, if it is prepared.
            columns: The columns it returns, if it is prepared.
        """
        self.name = name^
        self.binary = _prefers_binary(columns)
        self.columns = columns^
        self.parameters = List[Parameter]()
        for _ in range(parsed.parameter_count):
            self.parameters.append(Parameter())
        self.parsed = parsed^

    def clear_bindings(mut self):
        """Sets every parameter to NULL."""
        for ref parameter in self.parameters:
            parameter = Parameter()

    def finalize(deinit self, mut conn: InnerConnection) raises PostgresError:
        """Closes the statement on the server, if it is prepared.

        Args:
            conn: The connection the statement belongs to.

        Raises:
            PostgresError: If the server can't be reached.
        """
        if self.name:
            conn.close_prepared(self.name^)

    def prepare_again(mut self, mut conn: InnerConnection) raises PostgresError:
        """Replaces the prepared statement on the server with a new one, keeping the bound parameters.

        Args:
            conn: The connection the statement belongs to.

        Raises:
            PostgresError: If the server rejects the SQL.
        """
        var old = self.name.copy()
        self.name = conn.next_statement_name()
        conn.close_prepared(old^)
        var description = conn.prepare(self.name.copy(), self.parsed.sql.copy())
        self.columns = description.columns.copy()
        self.binary = _prefers_binary(self.columns)

    def forget(deinit self):
        """Drops the statement without telling the server, which closes it when the connection ends."""
        pass
