"""Prepared statements whose columns allow it return binary results, which must read the same as text ones."""
from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Bool, Connection, Int, List, Optional, String, UInt


comptime VALUES = """
    SELECT * FROM (VALUES
        ((-32768)::int2, (-2147483648)::int4, (-9223372036854775808)::int8, 0.1::float8, true, ''::bytea, 'é'::text),
        (32767::int2, 2147483647::int4, 9223372036854775807::int8, '-Infinity'::float8, false, '\\x00ff5c'::bytea, ''),
        (-1::int2, -1::int4, -1::int8, 5e-324::float8, NULL, NULL, NULL),
        (0::int2, 256::int4, 4294967296::int8, -0.0::float8, true, '\\x5c78'::bytea, '\\x00')
    ) v (a, b, c, d, e, f, g)
"""


def _value[T: Movable](mut db: Connection, sql: String) raises -> T:
    var stmt = db.prepare_cached(sql)
    return stmt.one_column[T]()


def test_same_as_text() raises:
    var db = open_db()
    var text_db = open_db()
    text_db.set_prepared_statements_enabled(False)
    var binary = db.prepare(VALUES)
    var text = text_db.prepare(VALUES)
    assert_true(binary.stmt.binary)
    assert_false(text.stmt.binary)
    var a = binary.query()
    var b = text.query()
    for _ in range(4):
        var x = a.next().value()
        var y = b.next().value()
        for i in range(3):
            assert_equal(x.get[Int](i), y.get[Int](i))
        assert_equal(x.get[Float64](3).to_bits(), y.get[Float64](3).to_bits())
        assert_equal(x.get[Optional[Bool]](4), y.get[Optional[Bool]](4))
        assert_equal(x.get[Optional[List[Byte]]](5), y.get[Optional[List[Byte]]](5))
        assert_equal(x.get[Optional[String]](6), y.get[Optional[String]](6))
        # Mistakes are reported the same way.
        with assert_raises(contains="value is INTEGER, expected TEXT"):
            _ = x.get[String](0)
    assert_false(a.next())
    var nan = db.prepare("SELECT 'NaN'::float8")
    var value = nan.one_column[Float64]()
    assert_true(value != value)


def test_stream_and_cache() raises:
    var db = open_db()
    for _ in range(3):
        var stmt = db.prepare_cached("SELECT g, g / 4.0::float8 FROM generate_series(1, 1000) g")
        assert_true(stmt.stmt.binary)
        var total = 0.0
        with stmt.stream(chunk_size=7) as rows:
            for row in rows:
                total += row.get[Float64](1) - Float64(row.get[Int](0)) / 4
        assert_equal(total, 0)


def test_only_when_every_column_allows_it() raises:
    var db = open_db()
    for sql in [
        "SELECT 1, 1.5::numeric",
        "SELECT 1, 0.1::real",
        "SELECT 1, now()",
        "SELECT 1, ARRAY[1]",
        "SELECT 1, 4000000000::oid",
        "SELECT 'nothing to gain'::text",
        "SELECT 1, '{}'::jsonb",
    ]:
        assert_false(db.prepare(sql).stmt.binary)
    # A `real` is the number it is printed as.
    assert_equal(_value[Float64](db, "SELECT 0.1::real"), 0.1)
    assert_equal(_value[UInt](db, "SELECT 4000000000::oid"), 4000000000)
    # A domain is reported as its base type.
    db.execute_batch("CREATE DOMAIN pg_temp.positive AS INT CHECK (VALUE > 0)")
    var stmt = db.prepare("SELECT 5::pg_temp.positive")
    assert_true(stmt.stmt.binary)
    assert_equal(stmt.one_column[Int](), 5)


def test_type_change() raises:
    """A cached statement must not go on asking for binary when a column's type no longer allows it."""
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT); INSERT INTO t VALUES (5)")
    comptime SQL = "SELECT x FROM t"
    assert_equal(_value[Int](db, SQL), 5)
    db.execute_batch("ALTER TABLE t ALTER x TYPE NUMERIC USING x + 0.5")
    assert_equal(_value[String](db, SQL), "5.5")
    db.execute_batch("ALTER TABLE t ALTER x TYPE FLOAT8")
    assert_equal(_value[Float64](db, SQL), 5.5)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
