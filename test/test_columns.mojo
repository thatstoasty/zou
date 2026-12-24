from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import ColumnSource


def test_statement_columns() raises:
    var db = open_db()
    db.execute_batch(
        "CREATE TABLE t (id SERIAL PRIMARY KEY, dropped INT, price NUMERIC(10, 2) NOT NULL, name VARCHAR(20))",
        "; ALTER TABLE t DROP COLUMN dropped",
    )
    var stmt = db.prepare("SELECT price AS cost, name, count(*), 1.5::numeric, now()::timestamp(3) FROM t GROUP BY 1, 2")
    assert_equal(stmt.column_decltype(0), "numeric(10,2)")
    assert_equal(stmt.column_decltype(1), "character varying(20)")
    assert_equal(stmt.column_decltype(2), "bigint")
    assert_equal(stmt.column_decltype(3), "numeric")
    assert_equal(stmt.column_decltype(4), "timestamp(3) without time zone")
    var source = stmt.column_source(0).value().copy()
    assert_true(source.schema.startswith("pg_temp"))
    assert_equal(source.table, "t")
    assert_equal(source.column, "price")
    assert_equal(stmt.column(0).table_column, 3)
    assert_false(stmt.column_source(2))
    assert_equal(stmt.column(2).table_oid, 0)
    with assert_raises(contains="out of range"):
        _ = stmt.column_decltype(5)


def test_source_is_the_view() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT tablename, ctid FROM pg_catalog.pg_tables, pg_catalog.pg_class LIMIT 1")
    assert_equal(stmt.column_source(0).value(), ColumnSource("pg_catalog", "pg_tables", "tablename"))
    # A system column has a negative number.
    assert_equal(stmt.column_source(1).value(), ColumnSource("pg_catalog", "pg_class", "ctid"))


def test_column_metadata() raises:
    var db = open_db()
    db.execute_batch(
        "CREATE TABLE t (a SERIAL, b INT GENERATED ALWAYS AS IDENTITY, c VARCHAR(5) NOT NULL, d TEXT COLLATE \"C\",",
        "e INT, PRIMARY KEY (e, c))",
    )
    var a = db.column_metadata("t", "a")
    assert_equal(a.data_type, "integer")
    assert_false(a.collation_sequence)
    assert_true(a.not_null and a.auto_increment)
    assert_false(a.primary_key)
    assert_true(db.column_metadata("t", "b").auto_increment)
    var c = db.column_metadata("t", "c")
    assert_equal(c.data_type, "character varying(5)")
    assert_equal(c.collation_sequence.value(), "default")
    assert_true(c.primary_key and c.not_null)
    assert_false(c.auto_increment)
    var d = db.column_metadata("t", "d")
    assert_equal(d.collation_sequence.value(), "C")
    assert_false(d.not_null or d.primary_key)
    assert_true(db.column_metadata("t", "e").primary_key)
    assert_equal(db.column_metadata("pg_class", "relname", "pg_catalog").data_type, "name")
    with assert_raises(contains='column "nope" of relation "t" does not exist'):
        _ = db.column_metadata("t", "nope")


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
