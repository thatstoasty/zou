from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from zou.types.to_sql import ToSQLOutput

from zou import SIMD, Bool, Int, List, Optional, String, ToSQL, Value


comptime INFINITY = Float64.max
"""`max` is infinity; the largest finite value is `max_finite`."""


def test_integers_round_trip() raises:
    var db = open_db()
    for v in [Int64.min, Int64(-1), Int64(0), Int64(42), Int64.max]:
        assert_equal(db.one_column[Int64]("SELECT $1::bigint", [v]), v)
    assert_equal(db.one_column[Int8]("SELECT $1::smallint", [Int8(-128)]), -128)
    assert_equal(db.one_column[UInt8]("SELECT 255"), 255)
    with assert_raises(contains="256"):
        _ = db.one_column[UInt8]("SELECT 256")
    with assert_raises(contains="-1"):
        _ = db.one_column[UInt64]("SELECT -1")


def test_wide_integers_use_numeric() raises:
    var db = open_db()
    comptime sql = "SELECT $1::numeric"
    assert_equal(db.one_column[UInt64](sql, [UInt64.max]), UInt64.max)
    assert_equal(db.one_column[Int128](sql, [Int128.min]), Int128.min)
    assert_equal(db.one_column[Int128](sql, [Int128.max]), Int128.max)
    assert_equal(db.one_column[UInt128](sql, [UInt128.max]), UInt128.max)
    # They also fit wherever their value does.
    assert_equal(db.one_column[Int]("SELECT $1::int", [UInt64(7)]), 7)


def test_floats_round_trip() raises:
    var db = open_db()
    for v in [0.1, -2.5, 1e300, 5e-324, 1.7976931348623157e308]:
        assert_equal(db.one_column[Float64]("SELECT $1::float8", [Float64(v)]), Float64(v))
    assert_equal(db.one_column[Float32]("SELECT $1::float4", [Float32(0.1)]), Float32(0.1))
    var nan = db.one_column[Float64]("SELECT 'NaN'::float8")
    assert_true(nan != nan)
    assert_equal(db.one_column[Float64]("SELECT '-Infinity'::float8"), -INFINITY)
    assert_equal(db.one_column[Float64]("SELECT $1::float8", [INFINITY]), INFINITY)
    assert_equal(db.one_column[Float64]("SELECT 3"), 3.0)


def test_numeric() raises:
    var db = open_db()
    assert_equal(db.one_column[Float64]("SELECT 1.25::numeric"), 1.25)
    assert_equal(db.one_column[String]("SELECT 1.250::numeric"), "1.250")
    assert_equal(db.one_column[Int]("SELECT -6.00::numeric"), -6)
    assert_equal(db.one_column[Int]("SELECT sum(x) FROM (VALUES (1::bigint), (2)) t(x)"), 3)
    with assert_raises(contains="not a whole number"):
        _ = db.one_column[Int]("SELECT 1.5::numeric")
    with assert_raises(contains="not a whole number"):
        _ = db.one_column[Int]("SELECT 'NaN'::numeric")
    with assert_raises(contains="is out of range"):
        _ = db.one_column[Int]("SELECT 9223372036854775808::numeric")
    with assert_raises(contains="is out of range"):
        _ = db.one_column[Int]("SELECT 1e100::numeric")


def test_booleans() raises:
    var db = open_db()
    assert_true(db.one_column[Bool]("SELECT $1::boolean", [True]))
    assert_false(db.one_column[Bool]("SELECT $1::boolean", [False]))
    # Schemas ported from SQLite store them as integers.
    assert_true(db.one_column[Bool]("SELECT 1"))
    assert_false(db.one_column[Bool]("SELECT 0"))
    with assert_raises(contains="value is TEXT, expected BOOLEAN"):
        _ = db.one_column[Bool]("SELECT 'x'")


def test_text() raises:
    var db = open_db()
    for s in ["", "héllo ☃", "it's", "a\\b\n"]:
        assert_equal(db.one_column[String]("SELECT $1::text", [String(s)]), s)
    with assert_raises(contains="NUL byte"):
        _ = db.one_column[String]("SELECT $1::text", [String("a\0b")])
    with assert_raises(contains="value is INTEGER"):
        _ = db.one_column[String]("SELECT 1")


def test_other_types_are_text() raises:
    var db = open_db()
    assert_equal(db.one_column[String]("SELECT '2026-01-02'::date"), "2026-01-02")
    assert_equal(db.one_column[String]("SELECT '{\"a\": [1]}'::jsonb"), '{"a": [1]}')
    assert_equal(db.one_column[String]("SELECT '{1,2}'::int[]"), "{1,2}")
    comptime uuid = "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"
    assert_equal(db.one_column[String]("SELECT $1::uuid", [uuid]), uuid)
    assert_true(db.one_column[Bool]("SELECT '{\"a\": 1}'::jsonb ? 'a'"))


def test_bytes() raises:
    var db = open_db()
    var data = [Byte(0), Byte(1), Byte(0xFF), Byte(ord("\\")), Byte(0)]
    db.execute_batch("CREATE TABLE b (id SERIAL, x BYTEA, y BYTEA)")
    _ = db.execute("INSERT INTO b (x, y) VALUES ($1, $2)", (List[Byte](Span(data)), List[Byte]()))
    _ = db.execute("INSERT INTO b (x) VALUES ($1)", (Span(data),))
    assert_equal(db.one_column[Int]("SELECT octet_length(x) FROM b WHERE id = 1"), 5)

    for output in ["hex", "escape"]:
        db.execute_batch("SET bytea_output = ", output)
        var stmt = db.prepare("SELECT id, y, x FROM b ORDER BY id")
        var i = 0
        for row in stmt.query():
            assert_equal(row.get[List[Byte]](2), List[Byte](Span(data)))
            if i == 0:
                assert_equal(len(row.get[List[Byte]]("y")), 0)
                assert_equal(len(row.get_ref("x").as_blob()), 5)
            else:
                assert_false(row.get[Optional[List[Byte]]]("y"))
            i += 1
        assert_equal(i, 2)


def test_null() raises:
    var db = open_db()
    assert_true(db.one_column[Bool]("SELECT $1::text IS NULL", (None,)))
    assert_true(db.one_column[Bool]("SELECT $1::int IS NULL", [Optional[Int](None)]))
    assert_equal(db.one_column[Optional[Int]]("SELECT $1::int", [Optional(3)]).value(), 3)
    assert_false(db.one_column[Optional[String]]("SELECT NULL::text"))
    with assert_raises(contains="value is NULL, expected INTEGER"):
        _ = db.one_column[Int]("SELECT NULL::int")


def test_server_infers_parameter_types() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (a SMALLINT, b NUMERIC(10, 2), c TIMESTAMP, d VARCHAR(5), e INT[])")
    _ = db.execute("INSERT INTO t VALUES ($1, $2, $3, $4, $5)", (1, 2.5, "2026-01-02 03:04:05", "x", "{1,2}"))
    assert_true(
        db.one_column[Bool]("SELECT a = 1 AND b = 2.50 AND c = '2026-01-02 03:04:05' AND d = 'x' AND e[2] = 2 FROM t")
    )
    try:
        _ = db.one_column[Int]("SELECT $1::int", ["abc"])
        raise Error("expected an error")
    except e:
        assert_true("invalid input syntax" in String(e), String(e))


@fieldwise_init
struct Computed(Copyable, Movable):
    """Returns an owned `Value` of the kind selected by `kind`."""

    var kind: Int


__extension Computed(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        if self.kind == 0:
            return Value()
        elif self.kind == 1:
            return Value.integer(42)
        elif self.kind == 2:
            return Value.real(1.5)
        elif self.kind == 3:
            return Value.text(String("computed"))
        elif self.kind == 4:
            return Value.boolean(True)
        return Value.numeric(String("1.10"))


def test_owned_values() raises:
    var db = open_db()
    comptime sql = "SELECT coalesce($1::text, 'NULL')"
    assert_equal(db.one_column[String](sql, (Computed(0),)), "NULL")
    assert_equal(db.one_column[String](sql, (Computed(1),)), "42")
    assert_equal(db.one_column[String](sql, (Computed(2),)), "1.5")
    assert_equal(db.one_column[String](sql, (Computed(3),)), "computed")
    assert_equal(db.one_column[String](sql, (Computed(4),)), "true")
    assert_equal(db.one_column[String](sql, (Computed(5),)), "1.10")


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
