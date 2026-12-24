"""Opaque types, typedefs and constants matching `libpq-fe.h` and `postgres_ext.h`."""
from std.ffi import c_char, c_int
from std.sys.defines import is_defined


comptime LIBPQ_LINK_STATIC = is_defined["LIBPQ_STATIC"]()
"""Whether libpq is linked into the program instead of loaded when it starts.

Set with `mojo build -D LIBPQ_STATIC`, along with the archives; see `scripts/test_static.sh`. Every C call is then an
`external_call`, and `libpq()` is never used. `mojo run` can't link archives.
"""


comptime MutExternalPointer[type: AnyType] = Pointer[type, MutUntrackedOrigin]
"""Mutable pointer to external memory.

Parameters:
    type: The type pointed to.
"""
comptime ImmExternalPointer[type: AnyType] = Pointer[type, ImmUntrackedOrigin]
"""Immutable pointer to external memory.

Parameters:
    type: The type pointed to.
"""

comptime Oid = UInt32
"""A Postgres object identifier. zou uses them to identify column types."""


struct PGconn(Movable):
    """A connection to the server. Opaque: only used behind pointers."""

    pass


struct PGresult(Movable):
    """The result of a command. Opaque: only used behind pointers."""

    pass


struct PGcancelConn(Movable):
    """A connection that carries a request to cancel. Opaque: only used behind pointers."""

    pass


struct PGnotify(Movable):
    """A notification. libpq allocates it. `scripts/cabi_check.py` checks the layout."""

    var relname: ImmExternalPointer[c_char]
    """The channel's name."""
    var be_pid: c_int
    """The process ID of the server process that sent it."""
    var extra: ImmExternalPointer[c_char]
    """The payload; empty if there is none."""


comptime CONNECTION_OK: c_int = 0
"""Connection status: ready."""
comptime CONNECTION_BAD: c_int = 1
"""Connection status: failed."""

comptime PGRES_EMPTY_QUERY: c_int = 0
"""Result status: the query string was empty."""
comptime PGRES_COMMAND_OK: c_int = 1
"""Result status: a command that returns no rows succeeded."""
comptime PGRES_TUPLES_OK: c_int = 2
"""Result status: a command that returns rows succeeded, possibly with zero rows."""
comptime PGRES_COPY_OUT: c_int = 3
"""Result status: a COPY from the server started."""
comptime PGRES_COPY_IN: c_int = 4
"""Result status: a COPY to the server started."""
comptime PGRES_BAD_RESPONSE: c_int = 5
"""Result status: the server's response was not understood."""
comptime PGRES_NONFATAL_ERROR: c_int = 6
"""Result status: a notice or warning."""
comptime PGRES_FATAL_ERROR: c_int = 7
"""Result status: the command failed."""
comptime PGRES_COPY_BOTH: c_int = 8
"""Result status: a COPY in both directions started (replication only)."""
comptime PGRES_TUPLES_CHUNK: c_int = 12
"""Result status: some of a command's rows, with more results to follow."""

comptime PGRES_PIPELINE_SYNC: c_int = 10
"""Result status: a pipeline's synchronization point was reached."""
comptime PGRES_PIPELINE_ABORTED: c_int = 11
"""Result status: the command was skipped because an earlier one in the pipeline failed."""

comptime PQ_PIPELINE_OFF: c_int = 0
"""Pipeline status: not in pipeline mode."""

comptime PGRES_POLLING_FAILED: c_int = 0
"""Progress of connecting: it failed."""
comptime PGRES_POLLING_READING: c_int = 1
"""Progress of connecting: waiting for the socket to have data."""
comptime PGRES_POLLING_WRITING: c_int = 2
"""Progress of connecting: waiting for the socket to take data."""
comptime PGRES_POLLING_OK: c_int = 3
"""Progress of connecting: done."""

comptime PQPING_OK: c_int = 0
"""Ping result: the server accepts connections."""
comptime PQPING_REJECT: c_int = 1
"""Ping result: the server is running but rejects connections."""
comptime PQPING_NO_RESPONSE: c_int = 2
"""Ping result: the server can't be reached."""
comptime PQPING_NO_ATTEMPT: c_int = 3
"""Ping result: nothing was sent, e.g. because the connection string is invalid."""

comptime PQTRANS_IDLE: c_int = 0
"""Transaction status: idle, outside a transaction block."""
comptime PQTRANS_ACTIVE: c_int = 1
"""Transaction status: a command is in progress."""
comptime PQTRANS_INTRANS: c_int = 2
"""Transaction status: idle, inside a transaction block."""
comptime PQTRANS_INERROR: c_int = 3
"""Transaction status: idle, inside a failed transaction block."""
comptime PQTRANS_UNKNOWN: c_int = 4
"""Transaction status: the connection is bad."""

comptime PG_DIAG_SEVERITY: c_int = 83  # 'S'
"""Error field: the severity, possibly translated."""
comptime PG_DIAG_SEVERITY_NONLOCALIZED: c_int = 86  # 'V'
"""Error field: the severity, never translated."""
comptime PG_DIAG_SQLSTATE: c_int = 67  # 'C'
"""Error field: the SQLSTATE code."""
comptime PG_DIAG_MESSAGE_PRIMARY: c_int = 77  # 'M'
"""Error field: the main message."""
comptime PG_DIAG_MESSAGE_DETAIL: c_int = 68  # 'D'
"""Error field: more detail about the problem."""
comptime PG_DIAG_MESSAGE_HINT: c_int = 72  # 'H'
"""Error field: a suggestion about what to do."""
comptime PG_DIAG_CONTEXT: c_int = 87  # 'W'
"""Error field: what the server was doing, e.g. a PL/pgSQL call stack or a line of COPY data."""
comptime PG_DIAG_STATEMENT_POSITION: c_int = 80  # 'P'
"""Error field: where in the statement the error is, as a 1-based character position."""
comptime PG_DIAG_SOURCE_FUNCTION: c_int = 82  # 'R'
"""Error field: the function in the server's source code that reported the error. Never translated."""
comptime PG_DIAG_SCHEMA_NAME: c_int = 115  # 's'
"""Error field: the schema the error is about."""
comptime PG_DIAG_TABLE_NAME: c_int = 116  # 't'
"""Error field: the table the error is about."""
comptime PG_DIAG_COLUMN_NAME: c_int = 99  # 'c'
"""Error field: the column the error is about."""
comptime PG_DIAG_CONSTRAINT_NAME: c_int = 110  # 'n'
"""Error field: the constraint the error is about."""
