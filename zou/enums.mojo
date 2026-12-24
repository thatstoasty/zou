"""Informational enums."""
from zou.libpq.types import Oid
from zou.oid import (
    BOOL_ARRAY_OID,
    BOOL_OID,
    BPCHAR_ARRAY_OID,
    BYTEA_ARRAY_OID,
    BYTEA_OID,
    CHAR_ARRAY_OID,
    CIDR_ARRAY_OID,
    DATE_ARRAY_OID,
    FLOAT4_ARRAY_OID,
    FLOAT4_OID,
    FLOAT8_ARRAY_OID,
    FLOAT8_OID,
    INET_ARRAY_OID,
    INT2_ARRAY_OID,
    INT2_OID,
    INT4_ARRAY_OID,
    INT4_OID,
    INT8_ARRAY_OID,
    INT8_OID,
    INTERVAL_ARRAY_OID,
    JSON_ARRAY_OID,
    JSONB_ARRAY_OID,
    NAME_ARRAY_OID,
    NUMERIC_ARRAY_OID,
    NUMERIC_OID,
    OID_ARRAY_OID,
    OID_OID,
    TEXT_ARRAY_OID,
    TIME_ARRAY_OID,
    TIMESTAMP_ARRAY_OID,
    TIMESTAMPTZ_ARRAY_OID,
    TIMETZ_ARRAY_OID,
    UUID_ARRAY_OID,
    VARCHAR_ARRAY_OID,
    XML_ARRAY_OID,
)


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
    case array
    """An array of a built-in type."""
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
        if Self.of_elements(oid):
            return Self.array
        return Self.text

    @staticmethod
    def of_elements(oid: Oid) -> Optional[Self]:
        """Returns how zou reads the elements of an array type.

        Args:
            oid: The array type's OID.

        Returns:
            The kind of value of the elements, or None if the type is not an array of a built-in type. Types that
            were created in the database, such as enums, have OIDs that differ from one database to the next.
        """
        if oid == INT4_ARRAY_OID or oid == INT8_ARRAY_OID or oid == INT2_ARRAY_OID or oid == OID_ARRAY_OID:
            return Self.integer
        if oid == FLOAT8_ARRAY_OID or oid == FLOAT4_ARRAY_OID:
            return Self.float
        if oid == BOOL_ARRAY_OID:
            return Self.boolean
        if oid == NUMERIC_ARRAY_OID:
            return Self.numeric
        if oid == BYTEA_ARRAY_OID:
            return Self.blob
        if oid in (
            CHAR_ARRAY_OID,
            NAME_ARRAY_OID,
            TEXT_ARRAY_OID,
            BPCHAR_ARRAY_OID,
            VARCHAR_ARRAY_OID,
            INET_ARRAY_OID,
            CIDR_ARRAY_OID,
            XML_ARRAY_OID,
            JSON_ARRAY_OID,
            TIMESTAMP_ARRAY_OID,
            DATE_ARRAY_OID,
            TIME_ARRAY_OID,
            TIMESTAMPTZ_ARRAY_OID,
            INTERVAL_ARRAY_OID,
            TIMETZ_ARRAY_OID,
            UUID_ARRAY_OID,
            JSONB_ARRAY_OID,
        ):
            return Self.text
        return None

    def name(self) -> StaticString:
        """Returns the name used for this kind of value in error messages.

        Returns:
            One of `BOOLEAN`, `INTEGER`, `REAL`, `NUMERIC`, `TEXT`, `BYTEA`, `ARRAY` or `NULL`.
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
            case .array:
                return "ARRAY"
            case .null:
                return "NULL"
