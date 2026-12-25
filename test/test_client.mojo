from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import Client, Int, List, Row, String


def _use[C: Client](mut db: C, name: String) raises:
    """Calls everything a `Client` has."""

    def name_of(row: Row) raises -> String:
        return row.get[String]("name")

    db.execute_batch("CREATE TABLE ", name, " (id INT, name TEXT); CREATE TABLE ", name, "_empty (id INT)")
    var insert = String("INSERT INTO ", name, " VALUES ($1, $2)")
    assert_equal(db.execute(insert, (1, "a")), 1)
    _ = db.execute(insert, (2, "b"))
    assert_equal(db.changes(), 1)

    var ids = List[Int]()
    for row in db.query(String("SELECT id FROM ", name, " WHERE id < $1 ORDER BY id"), (10,)):
        ids.append(row.get[Int](0))
    assert_equal(ids, [1, 2])
    var by_id = String("SELECT * FROM ", name, " WHERE id = $1")
    assert_equal(db.one_row(by_id, (2,)).get[String]("name"), "b")
    assert_equal(db.one_row(by_id, name_of, (1,)), "a")
    assert_equal(db.maybe_one_row(by_id, (1,)).value().get[Int]("id"), 1)
    assert_true(not db.maybe_one_row(by_id, (3,)))
    assert_equal(db.maybe_one_row(by_id, name_of, (2,)).value(), "b")
    assert_equal(db.one_column[Int](String("SELECT count(*) FROM ", name)), 2)
    db.notify("zou_client", name)


def test_client() raises:
    var db = open_db()
    _use(db, "in_connection")
    with db.transaction() as tx:
        _use(tx, "in_transaction")
        with tx.savepoint() as sp:
            _use(sp, "in_savepoint")
            sp.commit()
        tx.commit()
    assert_equal(db.one_column[Int]("SELECT count(*) FROM in_savepoint"), 2)


def test_rows_without_transform() raises:
    var db = open_db()

    def first(row: Row) raises -> Int:
        return row.get[Int](0)

    # A function in second place is still a transform, not parameters.
    assert_equal(db.one_row("SELECT 7", first), 7)
    assert_equal(db.one_row("SELECT 7").get[Int](0), 7)
    assert_equal(db.maybe_one_row("SELECT 7", first).value(), 7)
    assert_equal(db.maybe_one_row("SELECT 7 UNION SELECT 8 ORDER BY 1").value().get[Int](0), 7)
    assert_equal(db.query("SELECT generate_series(1, 3)").map(first).collect(), [1, 2, 3])
    with assert_raises(contains="returned no rows"):
        _ = db.one_row("SELECT 1 WHERE false")
    with assert_raises(contains="more than one row"):
        _ = db.one_row("SELECT generate_series(1, 2)")
    with assert_raises(contains="at offset 7: nope"):
        _ = db.query("SELECT nope")
    with assert_raises(contains="got 0, expected 1"):
        _ = db.query("SELECT $1::int")

    var stmt = db.prepare("SELECT g FROM generate_series(1, $1) g")
    var row = stmt.one_row([1])
    assert_equal(stmt.one_row(first, [1]), 1)
    assert_true(not stmt.maybe_one_row([0]))
    with assert_raises(contains="returned no rows"):
        _ = stmt.one_row([0])
    with assert_raises(contains="more than one row"):
        _ = stmt.one_row([2])
    _ = stmt^
    db^.close()
    # A row outlives the statement and the connection.
    assert_equal(row.get[Int]("g"), 1)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
