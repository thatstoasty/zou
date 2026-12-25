from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Connection, Date, Int, List, Optional, String, Time, Timestamp, TimestampTz


def test_date_matches_postgres() raises:
    """Compares the calendar with the server's, across leap years, centuries and the change to BC."""
    var db = open_db()
    var sql = """
        SELECT d, d::text, extract(year FROM d)::int, extract(month FROM d)::int, extract(day FROM d)::int,
            d - '2000-01-01'::date
        FROM (
            SELECT '4714-11-24 BC'::date + g * 997 FROM generate_series(0, 6000) g
            UNION ALL SELECT '0002-12-01 BC'::date + g FROM generate_series(0, 1000) g
            UNION ALL SELECT '1899-12-01'::date + g FROM generate_series(0, 800) g
            UNION ALL SELECT '1999-12-01'::date + g FROM generate_series(0, 800) g
            UNION ALL SELECT '5874897-12-31'::date - g FROM generate_series(0, 400) g
        ) AS dates (d)"""
    var count = 0
    var stmt = db.prepare(sql)
    for row in stmt.query():
        var date = row.get[Date](0)
        assert_equal(String(date), row.get[String](1))
        assert_equal(date.year(), row.get[Int](2))
        assert_equal(date.month(), row.get[Int](3))
        assert_equal(date.day(), row.get[Int](4))
        assert_equal(date.days, row.get[Int32](5))
        assert_equal(Date(date.year(), date.month(), date.day()), date)
        count += 1
    assert_equal(count, 6001 + 1001 + 801 + 801 + 401)


def test_date_round_trip() raises:
    var db = open_db()
    for text in ["2024-02-29", "0044-03-15 BC", "0001-01-01", "10000-01-01", "4714-11-24 BC", "5874897-12-31", "infinity", "-infinity"]:
        var date = Date.parse(text)
        assert_equal(String(date), text)
        assert_equal(db.one_column[Date]("SELECT $1::date", (date,)), date)
        assert_equal(db.one_column[String]("SELECT $1::date", (date,)), text)


def test_invalid_dates() raises:
    for date in [(2023, 2, 29), (1900, 2, 29), (2024, 0, 1), (2024, 13, 1), (2024, 4, 31), (2024, 1, 0), (0, 1, 1)]:
        with assert_raises(contains="there is no date"):
            _ = Date(date[0], date[1], date[2])
    with assert_raises(contains="out of range"):
        _ = Date(-4714, 11, 23)
    with assert_raises(contains="there is no date"):
        _ = Date(Int.max, 1, 1)
    for text in ["", "2024-1-1", "24-01-01", "2024-01-01 ", "2024-01-01 00:00:00", "01/02/2024", "01-02-2024", "Infinity"]:
        with assert_raises(contains="is not a date in ISO form"):
            _ = Date.parse(text)


def test_time() raises:
    var db = open_db()
    for text in ["00:00:00", "04:05:06.7", "23:59:59.999999", "00:00:00.000001", "12:00:00.01", "24:00:00"]:
        var time = Time.parse(text)
        assert_equal(String(time), text)
        assert_equal(db.one_column[Time]("SELECT $1::time", (time,)), time)
        assert_equal(db.one_column[String]("SELECT $1::time", (time,)), text)
    var time = Time(4, 5, 6, 700_000)
    assert_equal(String(time), "04:05:06.7")
    assert_equal(time.hour(), 4)
    assert_equal(time.minute(), 5)
    assert_equal(time.second(), 6)
    assert_equal(time.microsecond(), 700_000)
    for text in ["24:00:01", "25:00:00", "12:60:00", "12:00:60"]:
        with assert_raises(contains="there is no time"):
            _ = Time.parse(text)
    for text in ["", "12:00", "1:00:00", "12:00:00.", "12:00:00.1234567", "12:00:00 PM"]:
        with assert_raises(contains="is not a time"):
            _ = Time.parse(text)
    with assert_raises(contains="is not a time without a time zone"):
        _ = db.one_column[Time]("SELECT '12:00+02'::timetz")


def test_timestamp() raises:
    var db = open_db()
    for text in [
        "2024-01-02 03:04:05.6",
        "1999-12-31 23:59:59.999999",
        "0044-03-15 12:00:00 BC",
        "4714-11-24 00:00:00 BC",
        "294276-12-31 23:59:59.999999",
        "infinity",
        "-infinity",
    ]:
        var timestamp = Timestamp.parse(text)
        assert_equal(String(timestamp), text)
        assert_equal(db.one_column[Timestamp]("SELECT $1::timestamp", (timestamp,)), timestamp)
        assert_equal(db.one_column[String]("SELECT $1::timestamp", (timestamp,)), text)
    var timestamp = Timestamp(Date(1969, 7, 20), Time(20, 17, 40))
    assert_equal(timestamp, Timestamp.parse("1969-07-20T20:17:40"))
    assert_equal(timestamp.date(), Date(1969, 7, 20))
    assert_equal(timestamp.time(), Time(20, 17, 40))
    assert_equal(Timestamp(Date(2000, 1, 1)).microseconds, 0)


def test_timestamptz_in_time_zones() raises:
    var db = open_db()
    # Includes local mean time, with seconds in the offset, and both limits, where the local date is out of range.
    var texts = [
        "2024-07-01 12:00:00+00",
        "1850-01-01 00:00:00.5+00",
        "0044-03-15 00:00:00+00 BC",
        "4714-11-24 00:00:00+00 BC",
        "294276-12-31 23:59:59.999999+00",
        "infinity",
        "-infinity",
    ]
    for zone in ["UTC", "America/New_York", "Asia/Kolkata", "Asia/Kathmandu", "Pacific/Kiritimati"]:
        db.execute_batch(String("SET TimeZone = '", zone, "'"))
        for text in texts:
            var moment = TimestampTz.parse(text)
            assert_equal(String(moment), text)
            assert_equal(db.one_column[TimestampTz]("SELECT $1::timestamptz", (moment,)), moment)
            assert_true(db.one_column[Bool]("SELECT $1::timestamptz = $2::timestamptz", (moment, text)))
    var moment = TimestampTz.parse("2024-01-02 03:04:05-04:56:02")
    assert_equal(String(moment), "2024-01-02 08:00:07+00")
    assert_equal(TimestampTz.parse("2024-01-02T08:00:07Z"), moment)
    assert_equal(moment.date(), Date(2024, 1, 2))
    assert_equal(moment.time(), Time(8, 0, 7))


def test_time_zones_are_not_mixed_up() raises:
    var db = open_db()
    with assert_raises(contains="use `TimestampTz`"):
        _ = db.one_column[Timestamp]("SELECT now()")
    with assert_raises(contains="use `Timestamp`"):
        _ = db.one_column[TimestampTz]("SELECT now()::timestamp")
    with assert_raises(contains="is not a date"):
        _ = db.one_column[Date]("SELECT now()")
    with assert_raises(contains="is not a timestamp"):
        _ = db.one_column[Timestamp]("SELECT '2024-01-01'::date")


def test_unix() raises:
    var db = open_db()
    var moment = TimestampTz.from_unix(microseconds=1_704_067_200_000_001)
    assert_equal(String(moment), "2024-01-01 00:00:00.000001+00")
    assert_equal(moment.to_unix(), 1_704_067_200_000_001)
    assert_equal(String(TimestampTz.from_unix(microseconds=-1)), "1969-12-31 23:59:59.999999+00")
    assert_equal(db.one_column[TimestampTz]("SELECT to_timestamp(1e9)").to_unix(), 1_000_000_000_000_000)
    with assert_raises(contains="out of range"):
        _ = TimestampTz.from_unix(microseconds=Int64.min)
    with assert_raises(contains="infinite"):
        _ = materialize[TimestampTz.infinity]().to_unix()
    with assert_raises(contains="out of range"):
        _ = TimestampTz.parse("294276-12-31 00:00:00Z").to_unix()


def test_out_of_range() raises:
    for text in ["294277-01-01 00:00:00", "4714-11-23 23:59:59 BC", "5874897-01-01 00:00:00"]:
        with assert_raises(contains="out of range"):
            _ = Timestamp.parse(text)
    with assert_raises(contains="out of range"):
        _ = TimestampTz.parse("294276-12-31 23:59:59-01")
    with assert_raises(contains="out of range"):
        _ = Timestamp(Date(294277, 1, 1))


def test_infinity() raises:
    var infinity = materialize[Date.infinity]()
    var negative = materialize[Date.negative_infinity]()
    assert_false(infinity.is_finite())
    assert_true(negative < Date(2024, 1, 1) < infinity)
    with assert_raises(contains="infinite"):
        _ = infinity.year()
    assert_equal(Timestamp(infinity), materialize[Timestamp.infinity]())
    assert_equal(TimestampTz(negative), materialize[TimestampTz.negative_infinity]())
    assert_equal(materialize[Timestamp.negative_infinity]().date(), negative)
    with assert_raises(contains="infinite"):
        _ = materialize[Timestamp.infinity]().time()


def _assert_refused(mut db: Connection, sql: String) raises:
    with assert_raises(contains="ISO form"):
        print(db.one_column[Date](sql))


def test_date_styles() raises:
    var db = open_db()
    for style in ["SQL, DMY", "SQL, MDY", "Postgres, DMY", "Postgres, MDY", "German", "ISO, DMY"]:
        db.execute_batch(String("SET DateStyle = '", style, "'"))
        # Writing works with all of them.
        var date = Date(2024, 1, 2)
        assert_true(db.one_column[Bool]("SELECT $1::date = make_date(2024, 1, 2)", (date,)))
        var moment = TimestampTz(date, Time(3, 4, 5))
        assert_true(
            db.one_column[Bool]("SELECT $1::timestamptz = make_timestamptz(2024, 1, 2, 3, 4, 5, 'UTC')", (moment,))
        )
        if style == "ISO, DMY":
            assert_equal(db.one_column[Date]("SELECT $1::date", (date,)), date)
            continue
        _assert_refused(db, "SELECT '2024-01-02'::date")
        with assert_raises(contains="ISO form"):
            _ = db.one_column[TimestampTz]("SELECT now()")
        with assert_raises(contains="ISO form"):
            _ = db.one_column[Timestamp]("SELECT now()::timestamp")


def test_null_arrays_and_copy() raises:
    var db = open_db()
    assert_true(not db.one_column[Optional[Date]]("SELECT NULL::date"))
    with assert_raises(contains="value is NULL, expected TIMESTAMPTZ"):
        _ = db.one_column[TimestampTz]("SELECT NULL::timestamptz")
    var dates: List[Date] = [Date(2024, 1, 2), Date(-44, 3, 15)]
    assert_equal(db.one_column[List[Date]]("SELECT $1::date[]", (dates.copy(),)), dates)
    var moments: List[TimestampTz] = [TimestampTz(Date(2024, 1, 2), Time(3, 4, 5, 6))]
    assert_equal(db.one_column[List[TimestampTz]]("SELECT $1::timestamptz[]", (moments.copy(),)), moments)
    db.execute_batch("CREATE TABLE t (d DATE, at TIMESTAMPTZ)")
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((dates[1], moments[0]))
    assert_equal(db.one_column[Date]("SELECT d FROM t"), dates[1])
    assert_equal(db.one_column[TimestampTz]("SELECT at FROM t"), moments[0])


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
