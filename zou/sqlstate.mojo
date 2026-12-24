"""SQLSTATE error codes."""


struct SqlState(Equatable, ImplicitlyCopyable, TrivialRegisterPassable, Writable):
    """A five-character SQLSTATE code, e.g. `23505` for a unique violation.

    The constants cover the codes programs most often react to. Any other code can be written as
    `SqlState("55000")`; see [the full list](https://www.postgresql.org/docs/current/errcodes-appendix.html).
    """

    var _packed: UInt64
    """The code's characters, one per byte, the first in the highest used byte."""

    comptime SUCCESSFUL_COMPLETION = Self("00000")
    """`00000`: successful_completion."""
    comptime CONNECTION_EXCEPTION = Self("08000")
    """`08000`: connection_exception."""
    comptime CONNECTION_FAILURE = Self("08006")
    """`08006`: connection_failure."""
    comptime FEATURE_NOT_SUPPORTED = Self("0A000")
    """`0A000`: feature_not_supported."""
    comptime STRING_DATA_RIGHT_TRUNCATION = Self("22001")
    """`22001`: string_data_right_truncation."""
    comptime NUMERIC_VALUE_OUT_OF_RANGE = Self("22003")
    """`22003`: numeric_value_out_of_range."""
    comptime DIVISION_BY_ZERO = Self("22012")
    """`22012`: division_by_zero."""
    comptime INVALID_TEXT_REPRESENTATION = Self("22P02")
    """`22P02`: invalid_text_representation."""
    comptime INTEGRITY_CONSTRAINT_VIOLATION = Self("23000")
    """`23000`: integrity_constraint_violation."""
    comptime RESTRICT_VIOLATION = Self("23001")
    """`23001`: restrict_violation."""
    comptime NOT_NULL_VIOLATION = Self("23502")
    """`23502`: not_null_violation."""
    comptime FOREIGN_KEY_VIOLATION = Self("23503")
    """`23503`: foreign_key_violation."""
    comptime UNIQUE_VIOLATION = Self("23505")
    """`23505`: unique_violation."""
    comptime CHECK_VIOLATION = Self("23514")
    """`23514`: check_violation."""
    comptime EXCLUSION_VIOLATION = Self("23P01")
    """`23P01`: exclusion_violation."""
    comptime ACTIVE_SQL_TRANSACTION = Self("25001")
    """`25001`: active_sql_transaction."""
    comptime READ_ONLY_SQL_TRANSACTION = Self("25006")
    """`25006`: read_only_sql_transaction."""
    comptime NO_ACTIVE_SQL_TRANSACTION = Self("25P01")
    """`25P01`: no_active_sql_transaction."""
    comptime IN_FAILED_SQL_TRANSACTION = Self("25P02")
    """`25P02`: in_failed_sql_transaction."""
    comptime INVALID_SQL_STATEMENT_NAME = Self("26000")
    """`26000`: invalid_sql_statement_name."""
    comptime INVALID_PASSWORD = Self("28P01")
    """`28P01`: invalid_password."""
    comptime INVALID_CATALOG_NAME = Self("3D000")
    """`3D000`: invalid_catalog_name."""
    comptime INVALID_SAVEPOINT_SPECIFICATION = Self("3B001")
    """`3B001`: invalid_savepoint_specification."""
    comptime SERIALIZATION_FAILURE = Self("40001")
    """`40001`: serialization_failure."""
    comptime DEADLOCK_DETECTED = Self("40P01")
    """`40P01`: deadlock_detected."""
    comptime INSUFFICIENT_PRIVILEGE = Self("42501")
    """`42501`: insufficient_privilege."""
    comptime SYNTAX_ERROR = Self("42601")
    """`42601`: syntax_error."""
    comptime UNDEFINED_COLUMN = Self("42703")
    """`42703`: undefined_column."""
    comptime UNDEFINED_FUNCTION = Self("42883")
    """`42883`: undefined_function."""
    comptime UNDEFINED_TABLE = Self("42P01")
    """`42P01`: undefined_table."""
    comptime DUPLICATE_COLUMN = Self("42701")
    """`42701`: duplicate_column."""
    comptime DUPLICATE_TABLE = Self("42P07")
    """`42P07`: duplicate_table."""
    comptime DATATYPE_MISMATCH = Self("42804")
    """`42804`: datatype_mismatch."""
    comptime INDETERMINATE_DATATYPE = Self("42P18")
    """`42P18`: indeterminate_datatype."""
    comptime TOO_MANY_CONNECTIONS = Self("53300")
    """`53300`: too_many_connections."""
    comptime INVALID_PARAMETER_VALUE = Self("22023")
    """`22023`: invalid_parameter_value."""
    comptime OBJECT_IN_USE = Self("55006")
    """`55006`: object_in_use. zou also uses it for a connection that is busy with a stream."""
    comptime LOCK_NOT_AVAILABLE = Self("55P03")
    """`55P03`: lock_not_available."""
    comptime QUERY_CANCELED = Self("57014")
    """`57014`: query_canceled."""
    comptime ADMIN_SHUTDOWN = Self("57P01")
    """`57P01`: admin_shutdown."""
    comptime RAISE_EXCEPTION = Self("P0001")
    """`P0001`: raise_exception."""

    def __init__(out self, code: StringSpan):
        """Creates a code from its characters.

        Args:
            code: The five characters. Any after the fifth are ignored.
        """
        self._packed = 0
        var bytes = code.as_bytes()
        for i in range(min(len(bytes), 5)):
            self._packed = (self._packed << 8) | UInt64(bytes[i])

    def __eq__(self, other: Self) -> Bool:
        """Compares two codes.

        Args:
            other: The code to compare with.

        Returns:
            True if they are the same code.
        """
        return self._packed == other._packed

    def class_code(self) -> String:
        """Returns the first two characters, which identify the class of error.

        Returns:
            The class, e.g. `23` for integrity constraint violations.
        """
        return String(String(self)[byte=:2])

    def name(self) -> Optional[StaticString]:
        """Returns the condition name Postgres documents for the code.

        Returns:
            The name, e.g. `unique_violation`, or None if the code is not one of this type's constants.
        """
        if self == Self.SUCCESSFUL_COMPLETION:
            return StaticString("successful_completion")
        if self == Self.CONNECTION_EXCEPTION:
            return StaticString("connection_exception")
        if self == Self.CONNECTION_FAILURE:
            return StaticString("connection_failure")
        if self == Self.FEATURE_NOT_SUPPORTED:
            return StaticString("feature_not_supported")
        if self == Self.STRING_DATA_RIGHT_TRUNCATION:
            return StaticString("string_data_right_truncation")
        if self == Self.NUMERIC_VALUE_OUT_OF_RANGE:
            return StaticString("numeric_value_out_of_range")
        if self == Self.DIVISION_BY_ZERO:
            return StaticString("division_by_zero")
        if self == Self.INVALID_TEXT_REPRESENTATION:
            return StaticString("invalid_text_representation")
        if self == Self.INTEGRITY_CONSTRAINT_VIOLATION:
            return StaticString("integrity_constraint_violation")
        if self == Self.RESTRICT_VIOLATION:
            return StaticString("restrict_violation")
        if self == Self.NOT_NULL_VIOLATION:
            return StaticString("not_null_violation")
        if self == Self.FOREIGN_KEY_VIOLATION:
            return StaticString("foreign_key_violation")
        if self == Self.UNIQUE_VIOLATION:
            return StaticString("unique_violation")
        if self == Self.CHECK_VIOLATION:
            return StaticString("check_violation")
        if self == Self.EXCLUSION_VIOLATION:
            return StaticString("exclusion_violation")
        if self == Self.ACTIVE_SQL_TRANSACTION:
            return StaticString("active_sql_transaction")
        if self == Self.READ_ONLY_SQL_TRANSACTION:
            return StaticString("read_only_sql_transaction")
        if self == Self.NO_ACTIVE_SQL_TRANSACTION:
            return StaticString("no_active_sql_transaction")
        if self == Self.IN_FAILED_SQL_TRANSACTION:
            return StaticString("in_failed_sql_transaction")
        if self == Self.INVALID_SQL_STATEMENT_NAME:
            return StaticString("invalid_sql_statement_name")
        if self == Self.INVALID_PASSWORD:
            return StaticString("invalid_password")
        if self == Self.INVALID_CATALOG_NAME:
            return StaticString("invalid_catalog_name")
        if self == Self.INVALID_SAVEPOINT_SPECIFICATION:
            return StaticString("invalid_savepoint_specification")
        if self == Self.SERIALIZATION_FAILURE:
            return StaticString("serialization_failure")
        if self == Self.DEADLOCK_DETECTED:
            return StaticString("deadlock_detected")
        if self == Self.INSUFFICIENT_PRIVILEGE:
            return StaticString("insufficient_privilege")
        if self == Self.SYNTAX_ERROR:
            return StaticString("syntax_error")
        if self == Self.UNDEFINED_COLUMN:
            return StaticString("undefined_column")
        if self == Self.UNDEFINED_FUNCTION:
            return StaticString("undefined_function")
        if self == Self.UNDEFINED_TABLE:
            return StaticString("undefined_table")
        if self == Self.DUPLICATE_COLUMN:
            return StaticString("duplicate_column")
        if self == Self.DUPLICATE_TABLE:
            return StaticString("duplicate_table")
        if self == Self.DATATYPE_MISMATCH:
            return StaticString("datatype_mismatch")
        if self == Self.INDETERMINATE_DATATYPE:
            return StaticString("indeterminate_datatype")
        if self == Self.TOO_MANY_CONNECTIONS:
            return StaticString("too_many_connections")
        if self == Self.INVALID_PARAMETER_VALUE:
            return StaticString("invalid_parameter_value")
        if self == Self.OBJECT_IN_USE:
            return StaticString("object_in_use")
        if self == Self.LOCK_NOT_AVAILABLE:
            return StaticString("lock_not_available")
        if self == Self.QUERY_CANCELED:
            return StaticString("query_canceled")
        if self == Self.ADMIN_SHUTDOWN:
            return StaticString("admin_shutdown")
        if self == Self.RAISE_EXCEPTION:
            return StaticString("raise_exception")
        return None

    def write_to(self, mut writer: Some[Writer]):
        """Writes the five characters.

        Args:
            writer: The writer to write to.
        """
        for shift in range(32, -1, -8):
            writer.write(chr(Int((self._packed >> UInt64(shift)) & 0xFF)))
