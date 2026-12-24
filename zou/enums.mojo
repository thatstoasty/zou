"""Informational enums."""
from zou.libpq.types import Oid
from zou.oid import BOOL_OID, BYTEA_OID, FLOAT4_OID, FLOAT8_OID, INT2_OID, INT4_OID, INT8_OID, NUMERIC_OID, OID_OID


enum DataType(Equatable, ImplicitlyCopyable, Writable):
    """The kinds of value zou tells apart when it reads a column.

    Postgres has many more types. Those without a case of their own, such as `uuid`, `date`,
    `timestamptz` or `jsonb`, are read as text in the form the server prints them.
    """

    case boolean
    """`boolean`."""
    case integer
    """`smallint`, `integer`, `bigint` or `oid`: read as a 64-bit signed integer."""
    case float
    """`real` or `double precision`: read as a 64-bit IEEE floating point number."""
    case numeric
    """`numeric`: arbitrary precision, read as text and converted on request."""
    case text
    """`text`, and every type without a case of its own."""
    case blob
    """`bytea`."""
    case null
    """A SQL NULL of any type."""

    @staticmethod
    def from_oid(oid: Oid) -> Self:
        """Returns how zou reads values of a type.

        Args:
            oid: The type's OID.

        Returns:
            The kind of value; never `null`.
        """
        if oid == INT4_OID or oid == INT8_OID or oid == INT2_OID or oid == OID_OID:
            return Self.integer
        if oid == FLOAT8_OID or oid == FLOAT4_OID:
            return Self.float
        if oid == BOOL_OID:
            return Self.boolean
        if oid == NUMERIC_OID:
            return Self.numeric
        if oid == BYTEA_OID:
            return Self.blob
        return Self.text

    def name(self) -> StaticString:
        """Returns the name used for this kind of value in error messages.

        Returns:
            One of `BOOLEAN`, `INTEGER`, `REAL`, `NUMERIC`, `TEXT`, `BYTEA` or `NULL`.
        """
        match self:
            case .boolean:
                return "BOOLEAN"
            case .integer:
                return "INTEGER"
            case .float:
                return "REAL"
            case .numeric:
                return "NUMERIC"
            case .text:
                return "TEXT"
            case .blob:
                return "BYTEA"
            case .null:
                return "NULL"
