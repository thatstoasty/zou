"""Opaque types, typedefs and constants matching `libpq-fe.h` and `postgres_ext.h`."""
from std.ffi import c_int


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
comptime PG_DIAG_SCHEMA_NAME: c_int = 115  # 's'
"""Error field: the schema the error is about."""
comptime PG_DIAG_TABLE_NAME: c_int = 116  # 't'
"""Error field: the table the error is about."""
comptime PG_DIAG_COLUMN_NAME: c_int = 99  # 'c'
"""Error field: the column the error is about."""
comptime PG_DIAG_CONSTRAINT_NAME: c_int = 110  # 'n'
"""Error field: the constraint the error is about."""
