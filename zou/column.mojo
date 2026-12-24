"""Where columns come from, and how they were declared."""


@fieldwise_init
struct ColumnSource(Copyable, Equatable, Writable):
    """Where a query's result column is read from, from `Statement.column_source()`."""

    var schema: String
    """The schema, e.g. `public`."""
    var table: String
    """The name of the table or view."""
    var column: String
    """The column's name in the table, which may differ from that of the result column."""


@fieldwise_init
struct ColumnMetadata(Copyable, Writable):
    """How a table's column was declared, from `Connection.column_metadata()`."""

    var data_type: String
    """The type with its modifier, e.g. `numeric(10,2)`."""
    var collation_sequence: Optional[String]
    """The name of the collation, `default` for that of the database, or None if the type has none."""
    var not_null: Bool
    """Whether the column has a NOT NULL constraint."""
    var primary_key: Bool
    """Whether the column is part of the primary key."""
    var auto_increment: Bool
    """Whether the column is an identity column or a `serial`."""
