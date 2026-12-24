"""Sending statements without waiting for each one's result."""
from std.memory import ArcPointer
from zou.connection import Connection
from zou.error import PostgresError, ZouError, _statement_error
from zou.libpq.types import PQTRANS_IDLE
from zou.placeholder import ParsedSql
from zou.raw_statement import RawStatement
from zou.result import RawResult
from zou.row import Rows
from zou.sqlstate import SqlState
from zou.statement import Statement


comptime _MAX_REMEMBERED = 100
"""How many different statements a pipeline remembers, to prepare those that repeat."""


struct PipelineResult(Movable):
    """What one statement of a pipeline returned."""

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


struct _Repeated(Copyable):
    """A statement that a pipeline has run before."""

    var parsed: ArcPointer[ParsedSql]
    var name: String
    """Its name if it has been prepared, otherwise empty."""

    def __init__(out self, parsed: ArcPointer[ParsedSql]):
        self.parsed = parsed
        self.name = String()


struct _Queued(Copyable):
    """A command whose result has not been read yet."""

    var parsed: ArcPointer[ParsedSql]
    """The statement, to say where in it an error is."""
    var is_preparation: Bool
    """Whether this only prepares the statement, which is not the user's business."""

    def __init__(out self, parsed: ArcPointer[ParsedSql], *, is_preparation: Bool):
        self.parsed = parsed
        self.is_preparation = is_preparation


struct _PipelineState[origin: MutOrigin](Movable):
    """An open pipeline. Shared by the copies of its `Pipeline`, and abandoned with the last one."""

    var conn: Pointer[Connection, Self.origin]
    """The connection."""
    var interruptions: Int
    """The connection's count of interruptions when the pipeline started."""
    var in_transaction: Bool
    """Whether the pipeline was started inside a transaction."""
    var done: Bool
    """Whether the pipeline has ended, so that the connection no longer belongs to it."""
    var queue: List[_Queued]
    """The commands sent since the last `sync()`."""
    var statement_count: Int
    """How many of them are statements of the user."""
    var statements: List[_Repeated]
    """The statements that have been run."""
    var positions: Dict[String, Int]
    """Where each of them is in the list, by its SQL."""
    var failed: Optional[Int]
    """See `Pipeline.failed_statement()`."""

    def __init__(out self, conn: Pointer[Connection, Self.origin]) raises PostgresError:
        self.conn = conn
        self.interruptions = conn[].db.interruptions
        self.queue = List[_Queued]()
        self.statement_count = 0
        self.statements = List[_Repeated]()
        self.positions = Dict[String, Int]()
        self.failed = None
        self.done = True  # Nothing to clean up if starting fails.
        conn[].db.check_idle()
        self.in_transaction = conn[].db.transaction_status() != PQTRANS_IDLE
        conn[].db.start_pipeline()
        self.done = False

    def __deinit__(deinit self):
        self.abandon()

    def check_open(mut self) raises PostgresError:
        """Raises an error if the pipeline has ended, whether by itself or because its transaction did."""
        if not self.done and self.interruptions != self.conn[].db.interruptions:
            self.done = True
            raise PostgresError("the transaction ended before the pipeline did", SqlState.NO_ACTIVE_SQL_TRANSACTION)
        if self.done:
            raise PostgresError("the pipeline has already ended", SqlState("55000"))

    def forget_statements(mut self):
        """Closes the statements that were prepared, as soon as the connection is idle."""
        for ref statement in self.statements:
            if statement.name:
                try:
                    # The connection is busy, so this only puts it on a list.
                    self.conn[].db.close_prepared(statement.name.copy())
                except:
                    pass
        self.statements.clear()
        self.positions.clear()

    def abandon(mut self):
        """Ends the pipeline if it has not ended yet, ignoring errors."""
        # After an interruption, the connection may be busy with something else.
        if not self.done and self.interruptions == self.conn[].db.interruptions:
            self.forget_statements()
            self.conn[].db.abandon_pipeline(undo=not self.in_transaction and len(self.queue) > 0)
        self.done = True

    def sync(mut self, *, keep_results: Bool) raises ZouError -> List[PipelineResult]:
        """See `Pipeline.sync()`."""
        self.check_open()
        self.failed = None
        var queue = self.queue^
        self.queue = List[_Queued]()
        self.statement_count = 0
        var results = List[PipelineResult]()
        var changes = Int64(0)
        var error = Optional[ZouError](None)
        try:
            self.conn[].db.pipeline_sync()
            var statement = 0
            for ref queued in queue:
                try:
                    var result = self.conn[].db.pipeline_result()
                    if result and not queued.is_preparation:
                        changes += result.value().affected_rows()
                        if keep_results:
                            results.append(PipelineResult(result.take()))
                except e:
                    if self.conn[].db.is_closed():
                        raise e^
                    # The server skips the rest of the segment, so there is only one.
                    if not error:
                        error = _statement_error(e^, queued.parsed[])
                        self.failed = statement
                if not queued.is_preparation:
                    statement += 1
            self.conn[].db.end_segment()
        except e:
            self.abandon()
            raise e^
        if error:
            # Statements prepared after the failure don't exist.
            self.forget_statements()
            raise error.take()
        self.conn[]._changes = changes
        return results^

    def finish(mut self) raises ZouError:
        """See `Pipeline.finish()`."""
        self.check_open()
        var error = Optional[ZouError](None)
        try:
            _ = self.sync(keep_results=False)
        except e:
            error = e^
        if not self.done:
            self.done = True
            self.forget_statements()
            self.conn[].db.end_pipeline()
        if error:
            raise error.take()


struct Pipeline[origin: MutOrigin](ImplicitlyCopyable):
    """Sends statements without waiting for the result of each. Made by `Connection.pipeline()`.

    ```mojo
    from zou import Connection

    def main() raises:
        var db = Connection.open()
        db.execute_batch("CREATE TEMP TABLE t (x INT)")
        with db.pipeline() as p:
            for i in range(1000):
                _ = p.execute("INSERT INTO t VALUES ($1)", [i])
            _ = p.execute("SELECT count(*) FROM t")
            var results = p.sync()
            print(results[1000].rows.next().value().get[Int](0))
    ```

    Everything up to the next `sync()`, or the end of the block, succeeds or fails as a whole, unless a transaction
    was open when the pipeline started: then that decides. After an error, the server skips the remaining statements,
    and `sync()` or the end of the block raises it. If something else makes the block fail, the statements since the
    last `sync()` are undone too.

    Statements that repeat are prepared automatically. To load many rows into one table, `copy_in()` is still faster.
    Copies of a `Pipeline` are the same pipeline.

    Parameters:
        origin: The origin of the connection or transaction.
    """

    var _state: ArcPointer[_PipelineState[Self.origin]]
    """The pipeline."""

    def __init__(out self, conn: Pointer[Connection, Self.origin]) raises PostgresError:
        """Starts a pipeline.

        Args:
            conn: The connection.

        Raises:
            PostgresError: If the connection is busy.
        """
        self._state = ArcPointer(_PipelineState(conn))

    def execute[P: AnyType, //](mut self, var sql: String, params: P = ()) raises ZouError -> Int:
        """Queues a statement. It can return rows, which `sync()` returns.

        Parameters:
            P: The type of the parameters to bind. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Args:
            sql: The SQL statement. Not `COPY`, which pipelines can't run.
            params: The parameters to bind to the SQL statement. Must conform to the `Params` trait (e.g., a tuple or a list of parameters).

        Returns:
            The statement's position in the list that `sync()` returns.

        Raises:
            InvalidParameterCountError: If the number of parameters given doesn't match the statement.
            PostgresError: If the pipeline has ended, or the connection is lost. Errors in the statement are raised
                by `sync()`.
        """
        ref state = self._state[]
        state.check_open()
        ref conn = state.conn[]

        var position = state.positions.get(sql)
        var parsed: ArcPointer[ParsedSql]
        if position:
            parsed = state.statements[position.value()].parsed
        else:
            parsed = ArcPointer(conn._parse(sql.copy()))
            if parsed[].starts_with("copy"):
                raise PostgresError("COPY can't run in a pipeline", SqlState.FEATURE_NOT_SUPPORTED)

        # Binding needs a statement. It is not prepared, so dropping it does nothing.
        var stmt = Statement(state.conn, RawStatement(parsed[].copy()))
        stmt._bind(params)

        var name = String()
        if position:
            ref statement = state.statements[position.value()]
            # It is worth preparing now that it has turned out to repeat.
            if not statement.name:
                name = conn.db.next_statement_name()
                conn.db.pipeline_prepare(name.copy(), parsed[].sql.copy())
                state.queue.append(_Queued(parsed, is_preparation=True))
                statement.name = name.copy()
            else:
                name = statement.name.copy()
        elif len(state.statements) < _MAX_REMEMBERED:
            state.positions[sql^] = len(state.statements)
            state.statements.append(_Repeated(parsed))

        conn.db.pipeline_execute(name^, parsed[].sql.copy(), stmt.stmt.parameters)
        state.queue.append(_Queued(parsed, is_preparation=False))
        state.statement_count += 1
        return state.statement_count - 1

    def sync(mut self) raises ZouError -> List[PipelineResult]:
        """Waits until the statements queued since the last `sync()` have run, and commits them unless a transaction
        is open.

        Until then, their results take up memory. To send a great many statements, call this every few thousand.

        Returns:
            The results, one per statement.

        Raises:
            PostgresError: If a statement failed. `failed_statement()` tells which one. Those before it are undone,
                those after it were skipped, and the pipeline can still be used.
        """
        return self._state[].sync(keep_results=True)

    def failed_statement(self) -> Optional[Int]:
        """Returns which statement made the last `sync()`, or the end of the pipeline, fail.

        Returns:
            Its position, as returned by `execute()`, or None if all succeeded.
        """
        return self._state[].failed

    def finish(mut self) raises ZouError:
        """Does what `sync()` does, but discards the results, and ends the pipeline. The end of a `with` block does
        this too.

        Raises:
            PostgresError: If a statement failed. The pipeline has ended nevertheless.
        """
        self._state[].finish()

    def __enter__(self) -> Self:
        """Enters a `with` block that finishes the pipeline at its end.

        Returns:
            The pipeline.
        """
        return self

    def __exit__(mut self) raises ZouError:
        """Leaves the `with` block, finishing the pipeline unless that has been done.

        Raises:
            PostgresError: If a statement failed.
        """
        if not self._state[].done:
            self.finish()

    # With any other bound on `E`, the compiler silently calls the `__exit__` above instead.
    def __exit__[E: AnyType](mut self, error: E) -> Bool:
        """Leaves the `with` block because of an error. The statements since the last `sync()` are undone, unless
        a transaction is open.

        Parameters:
            E: The type of the error.

        Args:
            error: The error.

        Returns:
            False, so that the error is raised further.
        """
        self._state[].abandon()
        return False
