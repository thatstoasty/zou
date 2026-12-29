from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Connection, Int, List, PlaceholderStyle, String, TransactionState


comptime INSERT = "INSERT INTO t VALUES ($1, $2)"
comptime ON_SERVER = "SELECT count(*) FROM pg_prepared_statements"


def _db() raises -> Connection:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT PRIMARY KEY, name TEXT)")
    return db^


def _count(mut db: Connection) raises -> Int:
    return db.one_column[Int]("SELECT count(*) FROM t")


def test_many_inserts() raises:
    var db = _db()
    with db.pipeline() as p:
        for i in range(5000):
            assert_equal(p.execute(INSERT, (i, "a")), i)
    assert_true(db.is_autocommit())
    assert_equal(db.changes(), 5000)
    assert_equal(_count(db), 5000)
    # It was prepared, and closed again.
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_results() raises:
    var db = _db()
    with db.pipeline() as p:
        _ = p.execute(INSERT, (1, "é"))
        var select = p.execute("SELECT x, name FROM t WHERE x = :x", {":x": 1})
        _ = p.execute(INSERT, (2, None))
        var update = p.execute("UPDATE t SET name = 'b'")
        var results = p.sync()
        assert_equal(len(results), 4)
        var row = results[select].rows.next().value()
        assert_equal(row.get[String](1), "é")
        assert_equal(results[update].changes, 2)
        # Positions start again.
        assert_equal(p.execute("SELECT count(*) FROM pg_prepared_statements"), 0)
        results = p.sync()
        assert_equal(results[0].rows.next().value().get[Int](0), 1)
        assert_equal(len(p.sync()), 0)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_error_in_the_middle() raises:
    var db = _db()
    with db.pipeline() as p:
        _ = p.execute(INSERT, (1, "kept"))
        _ = p.sync()
        _ = p.execute(INSERT, (2, "undone"))
        _ = p.execute("SELECT 'é', nope")
        _ = p.execute("SELECT 1")
        _ = p.execute("SELECT 1")  # Its preparation is skipped.
        with assert_raises(contains="at offset 13: nope"):
            _ = p.sync()
        assert_equal(p.failed_statement().value(), 1)
        # The pipeline goes on.
        for _ in range(3):
            _ = p.execute("SELECT 1")
        _ = p.execute(INSERT, (3, "kept"))
        assert_equal(len(p.sync()), 4)
        assert_false(p.failed_statement())
    assert_equal(db.one_column[Int]("SELECT sum(x) FROM t"), 4)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_error_at_the_end_of_the_block() raises:
    var db = _db()
    with assert_raises(contains="unique_violation"):
        with db.pipeline() as p:
            for i in range(1000):
                _ = p.execute(INSERT, (i % 900, "a"))
    assert_equal(_count(db), 0)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_error_in_the_commit() raises:
    var db = _db()
    db.execute_batch("CREATE TABLE child (x INT REFERENCES t (x) DEFERRABLE INITIALLY DEFERRED)")
    # Each statement succeeds, and only then the server finds that it can't commit them.
    with db.pipeline() as p:
        _ = p.execute("INSERT INTO child VALUES (1)")
        with assert_raises(contains="foreign_key_violation"):
            _ = p.sync()
        assert_false(p.failed_statement())
        # The pipeline goes on.
        for x in range(2, 5):
            _ = p.execute("INSERT INTO child VALUES ($1)", (x,))
            _ = p.execute(INSERT, (x, "parent"))
        assert_equal(len(p.sync()), 6)
    with assert_raises(contains="foreign_key_violation"):
        with db.pipeline() as p:
            _ = p.execute("INSERT INTO child VALUES (1)")
    assert_equal(db.one_column[Int]("SELECT sum(x) FROM child"), 9)
    # The error of a statement comes first, and is the only one.
    with db.pipeline() as p:
        _ = p.execute("INSERT INTO child VALUES (1)")
        _ = p.execute("SELECT nope")
        with assert_raises(contains="nope"):
            _ = p.sync()
        assert_equal(p.failed_statement().value(), 1)
    # In a transaction, its own commit fails.
    var tx = db.transaction()
    with tx.pipeline() as p:
        _ = p.execute("INSERT INTO child VALUES (1)")
        assert_equal(len(p.sync()), 1)
    with assert_raises(contains="foreign_key_violation"):
        tx.commit()
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_block_that_raises() raises:
    var db = _db()
    with assert_raises(contains="mine"):
        with db.pipeline() as p:
            _ = p.execute(INSERT, (1, "synced"))
            _ = p.sync()
            for i in range(10, 20):
                _ = p.execute(INSERT, (i, "undone"))
            raise Error("mine")
    assert_equal(_count(db), 1)
    # A mistake that zou finds by itself doesn't reach the server.
    with db.pipeline() as p:
        _ = p.execute(INSERT, (2, "a"))
        with assert_raises(contains="expected 2"):
            _ = p.execute(INSERT, (3,))
        with assert_raises():
            _ = p.execute("")
        with assert_raises(contains="COPY"):
            _ = p.execute("copy t FROM STDIN")
    assert_equal(_count(db), 2)


def test_dropped() raises:
    var db = _db()
    var p = db.pipeline()
    _ = p.execute(INSERT, (1, "a"))
    _ = p^
    assert_equal(_count(db), 0)
    var q = db.pipeline()
    _ = q.execute(INSERT, (1, "a"))
    q.finish()
    with assert_raises(contains="already ended"):
        _ = q.execute(INSERT, (2, "a"))
    _ = q^
    assert_equal(_count(db), 1)


def test_connection_is_busy() raises:
    var db = _db()
    var pointer = Pointer(to=db)
    var stmt = pointer[].prepare("SELECT 1")
    with pointer[].pipeline() as p:
        with assert_raises(contains="busy"):
            _ = pointer[].execute("SELECT 1")
        with assert_raises(contains="busy"):
            _ = pointer[].pipeline()
        with assert_raises(contains="busy"):
            _ = pointer[].transaction()
        _ = stmt^  # Closed later.
        _ = p.execute(INSERT, (1, "a"))
        _ = p.sync()
        with assert_raises(contains="busy"):
            _ = pointer[].copy_in("COPY t FROM STDIN")
    assert_equal(_count(db), 1)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def test_in_a_transaction() raises:
    var db = _db()
    with db.transaction() as tx:
        with tx.pipeline() as p:
            _ = p.execute(INSERT, (1, "a"))
            _ = p.sync()
        assert_false(Pointer(to=tx)[].conn[].is_autocommit())
        tx.rollback()
    assert_equal(_count(db), 0)

    with db.transaction() as tx:
        # An error of the block's own leaves the transaction usable.
        with assert_raises(contains="mine"):
            with tx.pipeline() as p:
                _ = p.execute(INSERT, (1, "a"))
                raise Error("mine")
        with tx.savepoint() as sp:
            with assert_raises(contains="unique_violation"):
                with sp.pipeline() as p:
                    _ = p.execute(INSERT, (1, "again"))
            sp.rollback()
        tx.commit()
    assert_equal(_count(db), 1)


def test_transaction_ending_under_a_pipeline() raises:
    var db = _db()
    var conn = Pointer(to=db)
    var tx = conn[].transaction()
    # Taken from the connection, it doesn't keep the transaction alive.
    var p = conn[].pipeline()
    _ = p.execute(INSERT, (1, "a"))
    _ = tx^
    with assert_raises(contains="ended before the pipeline"):
        _ = p.sync()
    _ = p^
    assert_true(db.transaction_state() == TransactionState.none)
    assert_equal(_count(db), 0)


def test_large_in_both_directions() raises:
    # Far more than the socket's buffers hold, so both sides have to read while they are sending.
    var db = open_db()
    var text = String("x") * 20000
    with db.pipeline() as p:
        for _ in range(1500):
            _ = p.execute("SELECT $1::text", (text.copy(),))
        var results = p.sync()
        assert_equal(len(results), 1500)
        assert_equal(results[1499].rows.next().value().get[String](0).byte_length(), 20000)


def test_lost_connection() raises:
    var db = open_db()
    with assert_raises():
        with db.pipeline() as p:
            _ = p.execute("SELECT pg_terminate_backend(pg_backend_pid())")
            for _ in range(10):
                _ = p.execute("SELECT 1")
            _ = p.sync()
    assert_true(db.is_closed())
    db.reset()
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_reset_under_a_pipeline() raises:
    var db = open_db()
    var conn = Pointer(to=db)
    var p = conn[].pipeline()
    _ = p.execute("SELECT 1")
    conn[].reset()
    assert_equal(conn[].one_column[Int]("SELECT 1"), 1)
    with assert_raises(contains="ended before the pipeline"):
        _ = p.sync()


def test_many_different_statements_and_pyformat() raises:
    var db = open_db()
    db.set_placeholder_style(PlaceholderStyle.pyformat)
    with db.pipeline() as p:
        for i in range(250):
            for _ in range(2):
                _ = p.execute(String("SELECT ", i, " + %s::int"), (1,))
        var results = p.sync()
        assert_equal(results[499].rows.next().value().get[Int](0), 250)
    assert_equal(db.one_column[Int](ON_SERVER), 0)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
