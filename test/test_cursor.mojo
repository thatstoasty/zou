from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises

from zou import Connection, Int, List, Row, String


def _first(row: Row) raises -> Int:
    return row.get[Int](0)


def _open_cursors(mut db: Connection) raises -> Int:
    return db.one_column[Int]("SELECT count(*) FROM pg_cursors WHERE name LIKE 'zou%'")


def test_fetch_while_writing() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    with db.transaction() as tx:
        with tx.cursor("SELECT generate_series($1::int, :last)", (1, 25)) as cursor:
            var sizes = List[Int]()
            while True:
                var batch = cursor.fetch(10).map(_first).collect()
                if len(batch) == 0:
                    break
                sizes.append(len(batch))
                for x in batch:
                    _ = tx.execute("INSERT INTO t VALUES ($1)", [x])
            assert_equal(sizes, [10, 10, 5])
        assert_equal(tx.one_column[Int]("SELECT count(*) FROM pg_cursors WHERE name LIKE 'zou%'"), 0)
        tx.commit()
    assert_equal(db.one_column[Int]("SELECT sum(x) FROM t"), 325)


def test_moving() raises:
    var db = open_db()
    var tx = db.transaction()
    var cursor = tx.cursor("SELECT generate_series(1, 10)", scroll=True)
    assert_equal(cursor.move(3), 3)
    assert_equal(cursor.fetch(2).map(_first).collect(), [4, 5])
    assert_equal(cursor.fetch(-2).map(_first).collect(), [4, 3])
    cursor.seek(0)
    assert_equal(cursor.fetch(1).map(_first).collect(), [1])
    cursor.seek(8)
    assert_equal(cursor.fetch_all().map(_first).collect(), [9, 10])
    assert_equal(cursor.move(5), 0)

    var forward = tx.cursor("SELECT generate_series(1, 10)")
    _ = forward.fetch(5)
    with assert_raises(contains="can only scan forward"):
        forward.seek(0)


def test_errors() raises:
    var db = open_db()
    with db.transaction() as tx:
        # The offset is that in the query, not in the statement zou sends.
        with assert_raises(contains="at offset 13: nope"):
            _ = tx.cursor("SELECT 'é', nope")
        tx.rollback()
    with db.transaction() as tx:
        with assert_raises(contains="expected 1"):
            _ = tx.cursor("SELECT $1::int")
        with assert_raises():
            _ = tx.cursor("DELETE FROM pg_class")
        tx.rollback()
    with db.transaction() as tx:
        with tx.cursor("SELECT 10 / (3 - g) FROM generate_series(1, 5) g") as cursor:
            assert_equal(len(cursor.fetch(2).map(_first).collect()), 2)
            with assert_raises(contains="division by zero"):
                _ = cursor.fetch(2)
        tx.rollback()


def test_closing_does_not_hurt_the_transaction() raises:
    var db = open_db()
    with db.transaction() as tx:
        with tx.savepoint() as sp:
            var cursor = sp.cursor("SELECT 1")
            sp.execute_batch("ROLLBACK TO SAVEPOINT zou_sp")
            with assert_raises(contains="does not exist"):
                _ = cursor.fetch(1)
            sp.rollback()
        # Dropping the cursor, which the rollback had closed, was no error.
    with db.transaction() as tx:
        with tx.savepoint() as sp:
            var cursor = sp.cursor("SELECT 1")
            sp.execute_batch("ROLLBACK TO SAVEPOINT zou_sp")
            _ = cursor^
            assert_equal(sp.one_column[Int]("SELECT 1"), 1)
        tx.commit()


def test_after_the_transaction() raises:
    var db = open_db()
    var tx = db.transaction()
    var cursor = tx.cursor("SELECT generate_series(1, 10)")
    _ = cursor.fetch(1)
    Pointer(to=tx)[].commit()
    with assert_raises(contains="does not exist"):
        _ = cursor.fetch(1)
    _ = cursor^
    _ = tx^
    assert_equal(_open_cursors(db), 0)


def test_while_busy() raises:
    var db = open_db()
    var tx = db.transaction()
    var cursor = tx.cursor("SELECT generate_series(1, 10)")
    with Pointer(to=tx)[].stream("SELECT generate_series(1, 1000)", chunk_size=1) as rows:
        _ = rows.next()
        with assert_raises(contains="busy"):
            _ = cursor.fetch(1)
        _ = cursor^  # Can't be closed now, but must not disturb the stream.
        assert_equal(len(rows.collect()), 999)
    tx.commit()
    assert_equal(_open_cursors(db), 0)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
