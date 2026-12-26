from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import SIMD, Connection, Int, IsolationLevel, Row, String, TransactionOptions, TransactionState, ZouError


def _db() raises -> Connection:
    var db = open_db()
    db.execute_batch("CREATE TABLE foo (x INTEGER)")
    return db^


def assert_current_sum(x: Int, mut conn: Connection) raises:
    """Assert that the sum of all values in foo equals x."""
    assert_equal(conn.one_column[Int]("SELECT coalesce(sum(x), 0) FROM foo"), x)


def test_drop_rolls_back() raises:
    """Outside a `with` block, a transaction or savepoint that isn't committed is rolled back."""
    var db = _db()
    var tx = db.transaction()
    tx.execute_batch("INSERT INTO foo VALUES(1)")
    _ = tx^
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)

    var sp = db.savepoint()
    sp.execute_batch("INSERT INTO foo VALUES(1)")
    _ = sp^
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)

    tx = db.transaction()
    tx.execute_batch("INSERT INTO foo VALUES(2)")
    tx.commit()
    assert_current_sum(2, db)


def test_with_commits_on_normal_exit() raises:
    var db = _db()
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1)")
        with tx.savepoint() as sp:
            sp.execute_batch("INSERT INTO foo VALUES(2)")
    assert_true(db.is_autocommit())
    assert_current_sum(3, db)

    with db.savepoint() as sp:
        sp.execute_batch("INSERT INTO foo VALUES(4)")
    assert_true(db.is_autocommit())
    assert_current_sum(7, db)


def _insert_and_return(mut db: Connection, early: Bool) raises -> Int:
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1)")
        with tx.savepoint() as sp:
            sp.execute_batch("INSERT INTO foo VALUES(2)")
            if early:
                return 5
    # Mojo needs a return here even if the block always returns: it assumes `with` can swallow an error.
    return 6


def test_with_commits_on_return_and_break() raises:
    var db = _db()
    assert_equal(_insert_and_return(db, early=True), 5)
    assert_true(db.is_autocommit())
    assert_current_sum(3, db)

    for _ in range(3):
        with db.transaction() as tx:
            tx.execute_batch("INSERT INTO foo VALUES(4)")
            break
    assert_true(db.is_autocommit())
    assert_current_sum(7, db)


def _insert_then_raise(mut db: Connection, savepoint: Bool) raises:
    if savepoint:
        with db.savepoint() as sp:
            sp.execute_batch("INSERT INTO foo VALUES(1)")
            raise Error("from the block")
    else:
        with db.transaction() as tx:
            tx.execute_batch("INSERT INTO foo VALUES(1)")
            raise Error("from the block")


def _insert_invalid(mut db: Connection) raises ZouError:
    """Checks that a function with a typed error can use a `with` block."""
    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO foo VALUES($1)", [1])
        _ = tx.execute("INSERT INTO missing VALUES($1)", [1])


def test_with_rolls_back_on_error() raises:
    var db = _db()
    for savepoint in [False, True]:
        with assert_raises(contains="from the block"):
            _insert_then_raise(db, savepoint)
        assert_true(db.is_autocommit())
        assert_current_sum(0, db)

    # The error is that of the statement, not one about ending the transaction.
    with assert_raises(contains="missing"):
        _insert_invalid(db)
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)


def test_savepoint_error_keeps_outer_changes() raises:
    """An error caught around a savepoint undoes only that savepoint."""
    var db = _db()
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1)")
        with assert_raises(contains="missing"):
            with tx.savepoint() as sp:
                sp.execute_batch("INSERT INTO foo VALUES(2)")
                sp.execute_batch("INSERT INTO missing VALUES(2)")
        assert_true(tx.conn[].transaction_state() == TransactionState.open)
        tx.execute_batch("INSERT INTO foo VALUES(4)")
    assert_true(db.is_autocommit())
    assert_current_sum(5, db)


def test_rollback_in_block() raises:
    var db = _db()
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1)")
        tx.rollback()
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)

    # A savepoint stays open after a rollback, so later changes are kept.
    with db.savepoint() as sp:
        sp.execute_batch("INSERT INTO foo VALUES(1)")
        sp.rollback()
        sp.execute_batch("INSERT INTO foo VALUES(2)")
    assert_true(db.is_autocommit())
    assert_current_sum(2, db)


def _carry_on_after_error(mut db: Connection, savepoint: Bool) raises:
    if savepoint:
        with db.savepoint() as sp:
            _ = sp.execute("INSERT INTO foo VALUES(1)")
            with assert_raises(contains="division by zero"):
                sp.execute_batch("SELECT 1/0")
    else:
        with db.transaction() as tx:
            _ = tx.execute("INSERT INTO foo VALUES(1)")
            with assert_raises(contains="division by zero"):
                tx.execute_batch("SELECT 1/0")


def test_caught_error_is_not_a_silent_rollback() raises:
    """A block that ends normally after a statement failed can't be committed, and has to say so."""
    var db = _db()
    with assert_raises(contains="the transaction was rolled back"):
        _carry_on_after_error(db, savepoint=False)
    assert_true(db.is_autocommit())
    with assert_raises(contains="25P02"):
        _carry_on_after_error(db, savepoint=True)
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)


def _end_behind_its_back(mut db: Connection) raises:
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1); ROLLBACK")


def test_transaction_ended_by_sql() raises:
    """If the transaction is already gone, leaving the block must not look like a commit."""
    var db = _db()
    with assert_raises(contains="no transaction in progress"):
        _end_behind_its_back(db)
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)


def test_leaving_a_block_during_a_stream() raises:
    """A stream that is still open doesn't prevent the end of the block from committing."""
    var db = _db()
    var conn = Pointer(to=db)
    # Taken from the connection, a stream can outlive the block.
    var rows = conn[].stream("SELECT 1")
    while rows.next():
        pass
    with conn[].transaction() as tx:
        _ = tx.execute("INSERT INTO foo VALUES(1)")
        rows = conn[].stream("SELECT generate_series(1, 1000)")
        _ = rows.next()
    assert_true(conn[].is_autocommit())
    with assert_raises(contains="the transaction ended"):
        while rows.next():
            pass
    _ = rows^
    assert_current_sum(1, db)


def test_explicit_rollback_commit() raises:
    var db = _db()
    with db.transaction() as tx:
        with tx.savepoint() as sp:
            sp.execute_batch("INSERT INTO foo VALUES(1)")
            sp.rollback()
            sp.execute_batch("INSERT INTO foo VALUES(2)")
            sp.commit()
        tx.commit()
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(4)")
        tx.commit()
    assert_current_sum(6, db)


def test_nested_savepoints() raises:
    var db = _db()
    with db.transaction() as tx:
        tx.execute_batch("INSERT INTO foo VALUES(1)")
        with tx.savepoint() as sp:
            sp.execute_batch("INSERT INTO foo VALUES(2)")
            assert_current_sum(3, sp.conn[])
            var sp2 = sp.savepoint()
            sp2.execute_batch("INSERT INTO foo VALUES(4)")
            var sp3 = sp2.savepoint()
            sp3.execute_batch("INSERT INTO foo VALUES(8)")
            assert_current_sum(15, sp3.conn[])
            sp3.commit()
            _ = sp3^
            assert_current_sum(15, sp2.conn[])
            _ = sp2^  # Also undoes what sp3 committed.
            assert_current_sum(3, sp.conn[])
            sp.rollback()
        assert_current_sum(1, tx.conn[])
    assert_current_sum(1, db)


def test_savepoint_names() raises:
    var db = _db()
    with db.transaction() as tx:
        with tx.savepoint(String('odd "name"; DROP TABLE foo')) as sp:
            sp.execute_batch("INSERT INTO foo VALUES(1)")
            sp.rollback()
            sp.execute_batch("INSERT INTO foo VALUES(2)")
            sp.commit()
        tx.commit()
    assert_current_sum(2, db)


def test_top_level_savepoint() raises:
    """Outside of a transaction, a savepoint is one by itself, like in SQLite."""
    var db = _db()
    with db.savepoint() as sp:
        _ = sp.execute("INSERT INTO foo VALUES(1)")
        assert_false(sp.conn[].is_autocommit())
    assert_true(db.is_autocommit())
    with db.savepoint() as sp:
        _ = sp.execute("INSERT INTO foo VALUES(2)")
        sp.rollback()
    assert_true(db.is_autocommit())
    with db.savepoint() as sp:
        _ = sp.execute("INSERT INTO foo VALUES(4)")
        sp.commit()
    assert_true(db.is_autocommit())
    assert_current_sum(5, db)


def test_savepoint_recovers_from_error() raises:
    var db = _db()
    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO foo VALUES(1)")
        with tx.savepoint() as sp:
            with assert_raises(contains="division by zero"):
                sp.execute_batch("SELECT 1/0")
            assert_true(sp.conn[].transaction_state() == TransactionState.failed)
            with assert_raises(contains="25P02"):
                sp.commit()
            sp.rollback()
        assert_true(tx.conn[].transaction_state() == TransactionState.open)
        tx.commit()
    assert_current_sum(1, db)


def test_commit_of_failed_transaction_raises() raises:
    var db = _db()
    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO foo VALUES(1)")
        with assert_raises(contains="division by zero"):
            tx.execute_batch("SELECT 1/0")
        with assert_raises(contains="25P02"):
            _ = tx.execute("INSERT INTO foo VALUES(2)")
        with assert_raises(contains="the transaction was rolled back"):
            tx.commit()
    assert_true(db.is_autocommit())
    assert_current_sum(0, db)


def _insert_duplicates(mut db: Connection, savepoint: Bool) raises:
    if savepoint:
        with db.savepoint() as sp:
            sp.execute_batch("INSERT INTO u VALUES (1), (1)")
    else:
        with db.transaction() as tx:
            tx.execute_batch("INSERT INTO u VALUES (1), (1)")


def test_failing_commit_is_reported() raises:
    var db = _db()
    db.execute_batch("CREATE TABLE u (x INTEGER UNIQUE DEFERRABLE INITIALLY DEFERRED)")
    var tx = db.transaction()
    tx.execute_batch("INSERT INTO u VALUES (1), (1)")
    with assert_raises(contains="23505"):
        tx.commit()
    _ = tx^
    for savepoint in [False, True]:
        with assert_raises(contains="23505"):
            _insert_duplicates(db, savepoint)
        assert_true(db.is_autocommit())
    assert_equal(db.one_column[Int]("SELECT count(*) FROM u"), 0)


def test_ending_twice() raises:
    var db = _db()
    var tx = db.transaction()
    _ = tx.execute("INSERT INTO foo VALUES(1)")
    tx.commit()
    with assert_raises(contains="no transaction in progress"):
        tx.commit()
    with assert_raises(contains="no transaction in progress"):
        tx.rollback()
    _ = tx^
    assert_current_sum(1, db)


def test_nested_transaction_is_rejected() raises:
    var db = _db()
    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO foo VALUES(1)")
        with assert_raises(contains="already a transaction in progress"):
            _ = tx.conn[].transaction()
        # The outer transaction is unharmed.
        tx.commit()
    assert_current_sum(1, db)


def test_options() raises:
    var db = _db()
    comptime level = "SHOW transaction_isolation"
    with db.transaction() as tx:
        assert_equal(tx.one_column[String](level), "read committed")
    with db.transaction(IsolationLevel.repeatable_read) as tx:
        assert_equal(tx.one_column[String](level), "repeatable read")
        assert_equal(tx.one_column[String]("SHOW transaction_read_only"), "off")
    with db.transaction(IsolationLevel.serializable, read_only=True, deferrable=True) as tx:
        assert_equal(tx.one_column[String](level), "serializable")
        assert_equal(tx.one_column[String]("SHOW transaction_deferrable"), "on")
        assert_equal(tx.one_column[String]("SHOW transaction_read_only"), "on")

    with db.transaction(read_only=True) as tx:
        with assert_raises(contains="25006"):
            tx.execute_batch("CREATE TABLE public.zou_never_created (x int)")
        tx.rollback()

    var options = TransactionOptions()
    options.isolation_level = IsolationLevel.serializable
    options.read_only = True
    db.set_transaction_options(options)
    with db.transaction(read_only=False) as tx:
        assert_equal(tx.one_column[String](level), "serializable")
        assert_equal(tx.one_column[String]("SHOW transaction_read_only"), "off")


def test_forwarding() raises:
    var db = _db()

    def get_int(r: Row) raises -> Int:
        return r.get[Int](0)

    with db.transaction() as tx:
        assert_equal(tx.execute("INSERT INTO foo VALUES ($1), ($2)", (1, 2)), 2)
        assert_equal(tx.changes(), 2)
        assert_equal(tx.one_row("SELECT x FROM foo WHERE x = $1", get_int, [2]), 2)
        assert_false(tx.maybe_one_row("SELECT x FROM foo WHERE x = $1", get_int, [3]))
        with tx.savepoint() as sp:
            assert_equal(sp.execute("INSERT INTO foo VALUES ($1)", [3]), 1)
            assert_equal(sp.changes(), 1)
            assert_equal(sp.one_row("SELECT x FROM foo WHERE x = $1", get_int, [3]), 3)
            assert_equal(sp.one_column[Int]("SELECT sum(x) FROM foo"), 6)
            assert_false(sp.maybe_one_row("SELECT x FROM foo WHERE x = $1", get_int, [4]))


def test_prepare() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE p (x INT)")
    with db.transaction() as tx:
        var insert = tx.prepare("INSERT INTO p VALUES ($1)")
        for i in range(3):
            _ = insert.execute([i])
        with tx.savepoint() as sp:
            var again = sp.prepare_cached("INSERT INTO p VALUES ($1)")
            _ = again.execute([10])
            var count = sp.prepare("SELECT count(*) FROM p")
            assert_equal(count.one_column[Int](), 4)
            sp.rollback()
        var total = tx.prepare_cached("SELECT sum(x) FROM p")
        assert_equal(total.one_column[Int](), 3)
        tx.commit()
    assert_equal(db.prepared_statement_cache_len(), 2)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM pg_prepared_statements"), 2)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
