"""Helper utilities."""
from std.ffi import CStringSpan, c_char
from zou.libpq.types import ImmExternalPointer


comptime MoveDestructible = Movable & Deinitable
"""Trait alias for types that are both `Movable` and `Deinitable`."""


def _c_string(ptr: ImmExternalPointer[c_char]) -> StringSpan[ImmUntrackedOrigin]:
    """Views a NUL-terminated string owned by libpq."""
    return StringSpan(unsafe_from_utf8=CStringSpan(unsafe_from_ptr=ptr))


def quote_identifier(name: StringSpan) -> String:
    """Quotes a name so it can be put in SQL as an identifier, whatever characters it contains.

    A quoted identifier is case-sensitive.

    Args:
        name: The name of a table, column, savepoint, ...

    Returns:
        The name in double quotes, with any double quotes in it doubled.
    """
    return String('"', String(name).replace('"', '""'), '"')
