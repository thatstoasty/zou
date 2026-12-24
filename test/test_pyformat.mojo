from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import Connection, Int, PlaceholderStyle, String


def _db() raises -> Connection:
    var db = open_db()
    db.set_placeholder_style(PlaceholderStyle.pyformat)
    return db^


def test_execute() raises:
    var db = _db()
    db.execute_batch("CREATE TABLE t (id INT, name TEXT)")
    _ = db.execute("INSERT INTO t VALUES (%s, %s)", (1, "a"))
    _ = db.execute("INSERT INTO t (name, id) VALUES (%(name)s, 2), (%(name)s, 3)", {"name": "b"})
    assert_equal(db.one_column[String]("SELECT string_agg(id || name, ',' ORDER BY id) FROM t"), "1a,2b,3b")
    assert_equal(db.one_column[Int]("SELECT %s::int %% 3", (5,)), 2)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t WHERE name LIKE 'b%%' AND id > %s", (2,)), 1)
    # Without placeholders, `%` needs no doubling.
    assert_equal(db.one_column[Int]("SELECT 5 % 3"), 2)
    # A batch has no parameters, so it is sent as it is.
    db.execute_batch("INSERT INTO t VALUES (5 % 3, '%s %%')")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t WHERE id = 2 AND name = '%s %%'"), 1)
    # zou's own SQL uses `$1`.
    assert_true(db.table_exists("t"))


def test_statement() raises:
    var db = _db()
    var stmt = db.prepare("SELECT %(a)s::int + %(b)s::int")
    assert_equal(stmt.parameter_index("b").value(), 2)
    assert_equal(stmt.parameter_name(1).value(), "a")
    assert_equal(stmt.one_column[Int]({"b": 1, "a": 2}), 3)
    with stmt.stream({"b": 1, "a": 2}) as rows:
        assert_equal(rows.next().value().get[Int](0), 3)
    with assert_raises(contains="invalid parameter name"):
        _ = stmt.one_column[Int]({":a": 1, "b": 2})


def test_errors() raises:
    var db = _db()
    with assert_raises(contains="write a literal % as %% at offset 13"):
        _ = db.prepare("SELECT %s, 5 % 2 % 3")
    with assert_raises(contains="can't be mixed at offset 11"):
        _ = db.execute("SELECT %s, %(a)s", (1, 2))
    # The server's errors point into the original SQL.
    with assert_raises(contains="at offset 29: nope"):
        _ = db.prepare("SELECT '%%', %(first)s::int, nope")
    with assert_raises(contains="expected 2"):
        _ = db.execute("SELECT %s, %s", (1,))


def test_cache_tells_styles_apart() raises:
    var db = open_db()
    # `%s` is the modulo of a column named s here, and a parameter in the other style.
    comptime sql = "SELECT 7 %s FROM (VALUES (4)) v(s)"
    var stmt = db.prepare_cached(sql)
    assert_equal(stmt.one_column[Int](), 3)
    _ = stmt^
    db.set_placeholder_style(PlaceholderStyle.pyformat)
    with assert_raises():
        _ = db.prepare_cached(sql)
    db.set_placeholder_style(PlaceholderStyle.native)
    stmt = db.prepare_cached(sql)
    assert_equal(stmt.one_column[Int](), 3)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
