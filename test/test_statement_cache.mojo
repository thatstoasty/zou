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


def test_schema_change() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1), (2)")
    comptime sql = "SELECT * FROM t WHERE x::text = $1 OR $1 IS NULL ORDER BY x"
    _ = db.prepare_cached(sql)
    db.execute_batch("ALTER TABLE t ALTER COLUMN x TYPE TEXT")
    # Outside a transaction it recovers by itself, with its parameters,
    var stmt = db.prepare_cached(sql)
    assert_equal(stmt.one_column[String](["2"]), "2")
    _ = stmt^
    db.execute_batch("ALTER TABLE t ADD COLUMN y INTEGER DEFAULT 7")
    stmt = db.prepare_cached(sql)
    with stmt.stream(["1"]) as rows:
        assert_equal(rows.next().value().get[Int]("y"), 7)
    assert_equal(stmt.column_count(), 2)
    _ = stmt^
    assert_equal(db.prepared_statement_cache_len(), 1)
    assert_equal(db.one_column[Int](ON_SERVER), 1)

    # but not inside one, which the error has aborted.
    db.execute_batch("ALTER TABLE t DROP COLUMN y")
    with db.transaction() as tx:
        var stale = tx.prepare_cached(sql)
        with assert_raises(contains="cached plan"):
            _ = stale.query(["1"])
        tx.rollback()
    assert_equal(db.prepared_statement_cache_len(), 0)
    stmt = db.prepare_cached(sql)
    assert_equal(stmt.one_column[String](["1"]), "1")


def test_closed_behind_our_back() raises:
    var db = open_db()
    _ = db.prepare_cached("SELECT $1::int")
    db.execute_batch("DEALLOCATE ALL")
    var stmt = db.prepare_cached("SELECT $1::int")
    assert_equal(stmt.one_column[Int]([3]), 3)
    # A statement that isn't from the cache is left alone.
    var plain = db.prepare("SELECT 1")
    db.execute_batch("DEALLOCATE ALL")
    with assert_raises(contains="does not exist"):
        _ = plain.query()


def test_other_errors_do_not_run_it_twice() raises:
    var db = open_db()
    db.execute_batch(
        "CREATE SEQUENCE s; CREATE FUNCTION pg_temp.f() RETURNS INT LANGUAGE plpgsql AS $$ BEGIN PERFORM nextval('s');"
        " RAISE EXCEPTION 'x' USING ERRCODE = '0A000'; END $$"
    )
    var stmt = db.prepare_cached("SELECT pg_temp.f()")
    with assert_raises(contains="0A000"):
        _ = stmt.query()
    assert_equal(db.one_column[Int]("SELECT nextval('s')"), 2)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
