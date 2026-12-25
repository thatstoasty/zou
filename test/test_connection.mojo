from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import SIMD, Connection, Int, Row, String, version, version_number


@fieldwise_init
struct Person(Copyable, Defaultable):
    var id: Int
    var name: String

    def __init__(out self):
        self.id = 0
        self.name = ""


@fieldwise_init
struct Pair(Copyable):
    var a: Int
    var b: Int


def _get_int(r: Row) raises -> Int:
    return r.get[Int](0)


def _people() raises -> Connection:
    var db = open_db()
    db.execute_batch("""
        CREATE TABLE people (id INTEGER, name TEXT);
        INSERT INTO people VALUES (1, 'Alice'), (2, 'Bob');
    """)
    return db^


def test_open_failure() raises:
    with assert_raises(contains="No such file or directory"):
        _ = Connection.open("host=/nonexistent/zou-test")
    with assert_raises(contains="invalid connection option"):
        _ = Connection.open("nonsense=1")


def test_info() raises:
    var db = open_db()
    assert_true(db.server_version() >= 100000)
    assert_equal(db.db_name(), db.one_column[String]("SELECT current_database()::text"))
    assert_true(version_number() >= 170000)
    assert_true(version().startswith(String(version_number() // 10000)))
    assert_equal(db.one_column[String]("SHOW client_encoding"), "UTF8")


def test_context_manager_and_close() raises:
    with open_db() as db:
        assert_equal(db.one_column[Int]("SELECT 1"), 1)
    var other = open_db()
    other^.close()


def test_execute() raises:
    var db = open_db()
    assert_equal(db.execute("CREATE TABLE foo (x INTEGER)"), 0)
    assert_equal(db.execute("INSERT INTO foo VALUES ($1)", [1]), 1)
    assert_equal(db.execute("INSERT INTO foo VALUES (?1), (?2)", (2, 3)), 2)
    assert_equal(db.changes(), 2)
    assert_equal(db.one_row("SELECT sum(x) FROM foo", _get_int), 6)
    assert_equal(db.execute("DELETE FROM foo WHERE x > :min", {":min": 1}), 2)
    assert_equal(db.execute("UPDATE foo SET x = 5 WHERE false"), 0)


def test_execute_rejects_rows() raises:
    var db = open_db()
    with assert_raises(contains="the statement returned rows"):
        _ = db.execute("SELECT 1")


def test_prepared_execute_with_returning_does_not_run() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE foo (x INTEGER)")
    var stmt = db.prepare("INSERT INTO foo VALUES (1) RETURNING x")
    with assert_raises(contains="the statement returned rows"):
        _ = stmt.execute()
    _ = stmt^
    assert_equal(db.one_column[Int]("SELECT count(*) FROM foo"), 0)


def test_execute_batch() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE foo (x INTEGER); INSERT INTO foo VALUES (1); INSERT INTO foo VALUES (2), (3)")
    assert_equal(db.changes(), 2)
    db.execute_batch("INSERT INTO foo VALUES (", 4, ")")
    db.execute_batch("")
    db.execute_batch("SELECT 1")
    # A failing batch is undone as a whole.
    with assert_raises(contains="division by zero"):
        db.execute_batch("INSERT INTO foo VALUES (5); SELECT 1/0")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM foo"), 4)


def test_copy_is_rejected_and_connection_stays_usable() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE foo (x INTEGER)")
    with assert_raises(contains="COPY"):
        db.execute_batch("COPY foo FROM STDIN")
    assert_true(db.is_autocommit())
    with assert_raises(contains="COPY"):
        _ = db.execute("COPY foo TO STDOUT")
    assert_true(db.is_autocommit())
    assert_equal(db.one_column[Int]("SELECT count(*) FROM foo"), 0)


def test_prepare_query() raises:
    var db = _people()
    var stmt = db.prepare("SELECT id, name FROM people WHERE id >= $1 ORDER BY id DESC")
    var names = List[String]()
    for row in stmt.query([1]):
        names.append(row.get[String](1))
    assert_equal(names, ["Bob", "Alice"])
    names.clear()
    for row in stmt.query([2]):
        names.append(row.get[String]("name"))
    assert_equal(names, ["Bob"])


def test_mapped_and_typed_rows() raises:
    var db = _people()

    def to_person(r: Row) raises -> Person:
        return Person(r.get[Int](0), r.get[String](1))

    var stmt = db.prepare("SELECT id, name FROM people ORDER BY id")
    var mapped = stmt.query(to_person).collect()
    var typed = stmt.query[Person]().collect()
    assert_equal(len(mapped), 2)
    assert_equal(len(typed), 2)
    assert_equal(mapped[1].name, "Bob")
    assert_equal(typed[1].name, "Bob")
    assert_equal(typed[0].id, 1)

    var pairs = db.prepare("SELECT id, id * 2 FROM people ORDER BY id")
    for pair in pairs.query[Pair]():
        assert_equal(pair.a * 2, pair.b)


def test_capturing_transform() raises:
    var db = _people()
    var offset = 10

    def add(r: Row) raises {var offset} -> Int:
        return r.get[Int](0) + offset

    assert_equal(db.one_row("SELECT id FROM people WHERE name = $1", add, ["Bob"]), 12)


def test_one_row() raises:
    var db = _people()
    assert_equal(db.one_row("SELECT id FROM people WHERE name = 'Bob'", _get_int), 2)
    with assert_raises(contains="returned no rows"):
        _ = db.one_row("SELECT id FROM people WHERE id = 3", _get_int)
    with assert_raises(contains="more than one row"):
        _ = db.one_row("SELECT id FROM people", _get_int)


def test_maybe_one_row() raises:
    var db = _people()
    assert_equal(db.maybe_one_row("SELECT id FROM people WHERE id = $1", _get_int, [2]).value(), 2)
    assert_false(db.maybe_one_row("SELECT id FROM people WHERE id = $1", _get_int, [3]))


def test_one_column() raises:
    var db = _people()
    assert_equal(db.one_column[String]("SELECT name FROM people WHERE id = $1", [1]), "Alice")
    assert_equal(db.one_column[Int]("INSERT INTO people VALUES (9, 'Eve') RETURNING id"), 9)
    with assert_raises(contains="returned no rows"):
        _ = db.one_column[Int]("SELECT id FROM people WHERE false")


def test_table_and_column_exists() raises:
    var db = _people()
    assert_true(db.table_exists("people"))
    assert_false(db.table_exists("nope"))
    assert_true(db.table_exists("pg_class", "pg_catalog"))
    assert_false(db.table_exists("pg_class", "public"))
    assert_true(db.column_exists("people", "name"))
    assert_false(db.column_exists("people", "nope"))
    db.execute_batch("ALTER TABLE people DROP COLUMN name")
    assert_false(db.column_exists("people", "name"))


def test_server_closes_connection() raises:
    var db = open_db()
    var other = open_db()
    var pid = db.one_column[Int]("SELECT pg_backend_pid()")
    assert_true(other.one_column[Bool]("SELECT pg_terminate_backend($1)", [pid]))
    try:
        _ = db.one_column[Int]("SELECT 1")
        raise Error("expected the query to fail")
    except e:
        assert_true("terminat" in String(e), String(e))


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
