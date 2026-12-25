from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Int, Interval, List, Optional, String


def _intervals() -> List[Interval]:
    """All combinations of signs and of parts that are zero, and the limits."""
    var intervals = List[Interval]()
    for months in [Int32(0), 1, -1, 12, -12, 14, -14, 24, Int32.max, -Int32.max]:
        for days in [Int32(0), 1, -1, 3, -3, Int32.max, -Int32.max]:
            for microseconds in [Int64(0), 1, -1, 1_000_000, -14_706_700_000, 360_000_000_000, Int64.max, -Int64.max]:
                intervals.append(Interval(months=months, days=days, microseconds=microseconds))
    intervals.append(Interval(microseconds=Int64.min))
    intervals.append(Interval(days=Int32.min))
    intervals.append(Interval(months=Int32.min))
    return intervals^


def test_round_trip() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT $1::interval, $1::interval::text")
    for interval in _intervals():
        for row in stmt.query((interval,)):
            assert_equal(row.get[Interval](0), interval)
            # `write_to` prints what Postgres does.
            assert_equal(String(interval), row.get[String](1))


def test_written_the_same_with_every_style() raises:
    var db = open_db()
    # The styles would print it differently, so let the server take it apart.
    var expected = "SELECT $1::interval = make_interval(months => $2, days => $3) + $4::float8 * interval '1 microsecond'"
    for style in ["postgres", "sql_standard", "iso_8601", "postgres_verbose"]:
        db.execute_batch(String("SET IntervalStyle = ", style))
        for months in [Int32(0), 14, -14]:
            for days in [Int32(0), 3, -3]:
                for microseconds in [Int64(0), 5, -5]:
                    var interval = Interval(months=months, days=days, microseconds=microseconds)
                    var same = db.one_column[Bool](expected, (interval, months, days, microseconds))
                    assert_true(same, String(style, ": ", interval))


def test_other_styles_are_refused() raises:
    var db = open_db()
    for style in ["sql_standard", "iso_8601", "postgres_verbose"]:
        db.execute_batch(String("SET IntervalStyle = ", style))
        for text in ["1 year 2 mons 3 days 04:05:06", "1 mon", "-3 days", "0"]:
            with assert_raises(contains="IntervalStyle"):
                print(style, text, db.one_column[Interval]("SELECT $1::interval", (text,)))


def test_infinity() raises:
    var db = open_db()
    var infinity = materialize[Interval.infinity]()
    var negative = materialize[Interval.negative_infinity]()
    assert_false(infinity.is_finite())
    assert_false(negative.is_finite())
    assert_true(Interval().is_finite())
    assert_equal(String(infinity), "infinity")
    assert_equal(String(negative), "-infinity")
    if db.one_column[Int]("SELECT current_setting('server_version_num')::int") >= 170000:
        assert_equal(db.one_column[Interval]("SELECT $1::interval", (infinity,)), infinity)
        assert_equal(db.one_column[Interval]("SELECT $1::interval", (negative,)), negative)


def test_null_and_arrays() raises:
    var db = open_db()
    assert_true(not db.one_column[Optional[Interval]]("SELECT NULL::interval"))
    var intervals: List[Interval] = [Interval(months=-1, microseconds=5), Interval()]
    assert_equal(db.one_column[List[Interval]]("SELECT $1::interval[]", (intervals.copy(),)), intervals)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
