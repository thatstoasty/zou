from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import Int, String


comptime ON_SERVER = "SELECT count(*) FROM pg_prepared_statements"


def test_reuse_and_cleared_bindings() raises:
    var db = open_db()
    for i in range(3):
        var stmt = db.prepare_cached("  SELECT $1::int  ")
        assert_equal(stmt.one_column[Int]([i]), i)
    assert_equal(db.prepared_statement_cache_len(), 1)
    assert_equal(db.one_column[Int](ON_SERVER), 1)
    var named = db.prepare_cached("SELECT :a::int")
    assert_equal(named.one_column[Int]({":a": 1}), 1)
    _ = named^
    var again = db.prepare_cached("SELECT :a::int")
    var nothing = Dict[String, Int]()
    assert_true(not again.one_column[Optional[Int]](nothing))


def test_eviction_and_flush() raises:
    var db = open_db()
    db.set_prepared_statement_cache_capacity(2)
    for i in range(4):
        _ = db.prepare_cached(String("SELECT ", i))
    assert_equal(db.prepared_statement_cache_len(), 2)
    assert_equal(db.one_column[Int](ON_SERVER), 2)
    db.flush_prepared_statement_cache()
    assert_equal(db.one_column[Int](ON_SERVER), 0)
    db.set_prepared_statement_cache_capacity(0)
    _ = db.prepare_cached("SELECT 1")
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_discard() raises:
    var db = open_db()
    var stmt = db.prepare_cached("SELECT 1")
    stmt^.discard()
    assert_equal(db.prepared_statement_cache_len(), 0)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_schema_change_drops_statement() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1)")
    comptime sql = "SELECT * FROM t"
    _ = db.prepare_cached(sql)
    db.execute_batch("ALTER TABLE t ALTER COLUMN x TYPE TEXT")
    var stale = db.prepare_cached(sql)
    with assert_raises(contains="cached plan"):
        _ = stale.query()
    _ = stale^
    assert_equal(db.prepared_statement_cache_len(), 0)
    var fresh = db.prepare_cached(sql)
    assert_equal(fresh.one_column[String](), "1")


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
