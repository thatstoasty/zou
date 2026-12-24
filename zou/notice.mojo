"""Notices and warnings from the server."""
from std.memory.alloc import unsafe_alloc
from zou.error import PostgresError
from zou.libpq.types import ImmExternalPointer, MutExternalPointer, PGresult
from zou.sqlstate import SqlState


struct Notice(Copyable, Writable):
    """A message from the server that is not an error, e.g. from `RAISE NOTICE` or `DROP TABLE IF EXISTS`."""

    var severity: String
    """`WARNING`, `NOTICE`, `INFO`, `LOG` or `DEBUG`."""
    var message: String
    """The main message."""
    var code: Optional[SqlState]
    """The SQLSTATE code. `00000` for an ordinary notice."""
    var detail: Optional[String]
    """More about the message."""
    var hint: Optional[String]
    """A suggestion about what to do."""
    var context: Optional[String]
    """What the server was doing, e.g. which PL/pgSQL function it was running."""
    var schema: Optional[String]
    """The schema the message is about, if any."""
    var table: Optional[String]
    """The table the message is about, if any."""
    var column: Optional[String]
    """The column the message is about, if any."""
    var constraint: Optional[String]
    """The constraint the message is about, if any."""

    def __init__(out self, var report: PostgresError):
        """Creates a notice from a report, which has the same fields as that of an error.

        Args:
            report: The report.
        """
        self.severity = report.severity.or_else("NOTICE")
        self.message = report.message.copy()
        self.code = report.code
        self.detail = report.detail.copy()
        self.hint = report.hint.copy()
        self.context = report.context.copy()
        self.schema = report.schema.copy()
        self.table = report.table.copy()
        self.column = report.column.copy()
        self.constraint = report.constraint.copy()

    def write_to(self, mut writer: Some[Writer]):
        """Writes the notice, e.g. `NOTICE: table "t" does not exist, skipping`.

        Args:
            writer: The writer to write to.
        """
        writer.write(self.severity, ": ", self.message)
        if self.detail:
            writer.write(" DETAIL: ", self.detail.value())
        if self.hint:
            writer.write(" HINT: ", self.hint.value())


comptime NoticeHandlerFn = def(Notice) -> None
"""A function or closure that receives notices. It can't raise."""

comptime _Address = MutExternalPointer[NoneType]


def _receive[F: NoticeHandlerFn](handler: _Address, result: ImmExternalPointer[PGresult]) abi("C"):
    """What libpq calls. It frees the result afterwards."""
    handler.unsafe_bitcast[F]()[](Notice(PostgresError.from_result(result)))


def _free[F: NoticeHandlerFn](handler: _Address):
    var ptr = handler.unsafe_bitcast[F]()
    ptr.unsafe_deinit_pointee()
    ptr.unsafe_free()


def _captures_reference[F: AnyType]() -> Bool:
    comptime closure = reflect[F]
    comptime for i in range(closure.field_count()):
        comptime if reflect[closure.field_types()[i]].name().startswith("ref["):
            return True
    return False


struct NoticeHandler(Movable):
    """Owns a handler of any type, at an address that stays the same when the connection moves."""

    var _handler: _Address
    """The handler."""
    var _receiver: _Address
    """The address of the C function that calls it."""
    var _free: def(_Address) thin -> None
    """Destroys the handler."""

    def __init__[F: NoticeHandlerFn](out self, var handler: F):
        """Takes ownership of a handler.

        Parameters:
            F: The type of the handler.

        Args:
            handler: The handler.
        """
        # libpq calls it long after the variables it refers to are gone, and the compiler doesn't notice.
        comptime assert not _captures_reference[
            F
        ](), "A notice handler must own what it captures: use `{var x}`, with an `ArcPointer` to share state."
        var ptr = unsafe_alloc[F](1)
        ptr.unsafe_write(handler^)
        self._handler = ptr.unsafe_bitcast[NoneType]()
        var receiver = _receive[F]
        self._receiver = Pointer(to=receiver).unsafe_bitcast[_Address]()[]
        self._free = _free[F]

    def __deinit__(deinit self):
        """Destroys the handler. libpq must not refer to it any more."""
        self._free(self._handler)
