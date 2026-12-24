"""A prepared statement and its bound parameters. Not meant for library consumers; use `Statement`."""
from zou.error import PostgresError
from zou.inner_connection import Parameter, _close_prepared
from zou.libpq.types import MutExternalPointer, PGconn
from zou.placeholder import ParsedSql
from zou.result import Column


struct RawStatement(
    not Deinitable else "RawStatement must be explicitly destroyed. Use finalize() or forget().", Movable
):
    """A statement that exists on the server, or one that will be sent when it is run."""

    var conn: MutExternalPointer[PGconn]
    """The connection the statement belongs to."""
    var name: String
    """The statement's name on the server. Empty if it is not prepared but sent along with each execution."""
    var parsed: ParsedSql
    """The SQL."""
    var columns: List[Column]
    """The columns the statement returned when it was prepared; empty for an unprepared statement."""
    var parameters: List[Parameter]
    """The bound parameters. They start out as NULL and keep their value until bound again."""

    def __init__(
        out self,
        conn: MutExternalPointer[PGconn],
        var parsed: ParsedSql,
        var name: String = "",
        var columns: List[Column] = [],
    ):
        """Wraps a statement.

        Args:
            conn: The connection the statement belongs to.
            parsed: The SQL.
            name: The statement's name on the server, if it is prepared.
            columns: The columns it returns, if it is prepared.
        """
        self.conn = conn
        self.name = name^
        self.columns = columns^
        self.parameters = List[Parameter]()
        for _ in range(parsed.parameter_count):
            self.parameters.append(Parameter())
        self.parsed = parsed^

    def clear_bindings(mut self):
        """Sets every parameter to NULL."""
        for ref parameter in self.parameters:
            parameter = Parameter()

    def finalize(deinit self) raises PostgresError:
        """Closes the statement on the server, if it is prepared.

        Raises:
            PostgresError: If the server can't be reached.
        """
        if self.name:
            _close_prepared(self.conn, self.name^)

    def forget(deinit self):
        """Drops the statement without telling the server, which closes it when the connection ends."""
        pass
