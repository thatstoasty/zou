"""`set_prepared_statements_enabled(False)`, for connection poolers without support for prepared statements."""
from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises

from zou import Connection, Int, List, String


comptime ON_SERVER = "SELECT count(*) FROM pg_prepared_statements"


def _cached(mut db: Connection, sql: String) raises -> Int:
    var stmt = db.prepare_cached(sql)
    return stmt.one_column[Int]()


def test_nothing_is_prepared() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    assert_equal(_cached(db, "SELECT 1"), 1)
    assert_equal(db.one_column[Int](ON_SERVER), 1)
    db.set_prepared_statements_enabled(False)
    assert_equal(db.one_column[Int](ON_SERVER), 0)

    # On the server's side of a pooler, any of these would be a different connection.
    var stmt = db.prepare("INSERT INTO t VALUES (:x)")
    for i in range(3):
        assert_equal(stmt.execute({":x": i}), 1)
    _ = stmt^
    for _ in range(3):
        var cached = db.prepare_cached("SELECT sum(x), (SELECT count(*) FROM pg_prepared_statements) FROM t")
        assert_equal(cached.column_count(), 0)
        var rows = cached.query()
        var row = rows.next().value()
        assert_equal(row.get[Int](0), 3)
        assert_equal(row.get[Int](1), 0)
    assert_equal(db.prepared_statement_cache_len(), 0)
    with db.pipeline() as p:
        for _ in range(5):
            _ = p.execute(ON_SERVER)
        for ref result in p.sync():
            assert_equal(result.rows.next().value().get[Int](0), 0)
    with db.transaction() as tx:
        with tx.cursor(ON_SERVER) as cursor:
            var fetched = cursor.fetch(1)
            assert_equal(fetched.next().value().get[Int](0), 0)
        with tx.stream(ON_SERVER) as rows:
            assert_equal(rows.next().value().get[Int](0), 0)

    db.set_prepared_statements_enabled(True)
    var again = db.prepare(ON_SERVER)
    assert_equal(again.one_column[Int](), 1)


def test_mistakes_are_found_later() raises:
    var db = open_db()
    db.set_prepared_statements_enabled(False)
    var stmt = db.prepare("SELECT nope")
    with assert_raises(contains="at offset 7: nope"):
        _ = stmt.query()
    _ = stmt^
    with assert_raises():
        _ = db.prepare("")
    var select = db.prepare("SELECT 1")
    with assert_raises(contains="returned"):
        _ = select.execute()


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
