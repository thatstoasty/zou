from db import open_db
from harness import run_suite
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import Connection, List, Notice, SqlState, String


comptime RAISE = "DO $$ BEGIN RAISE NOTICE 'hello' USING DETAIL = 'more', HINT = 'try this'; END $$"
comptime Messages = ArcPointer[List[Notice]]


def _db() raises -> Connection:
    var db = open_db()
    db.execute_batch("SET client_min_messages = notice")
    return db^


def _collect(mut db: Connection) -> Messages:
    var seen = Messages(List[Notice]())

    def keep(notice: Notice) {var seen}:
        seen[].append(notice.copy())

    db.register_notice_handler(keep)
    return seen


def test_fields() raises:
    var db = _db()
    var seen = _collect(db)
    db.execute_batch(RAISE)
    assert_equal(len(seen[]), 1)
    ref notice = seen[][0]
    assert_equal(notice.severity, "NOTICE")
    assert_equal(notice.message, "hello")
    assert_equal(notice.detail.value(), "more")
    assert_equal(notice.hint.value(), "try this")
    assert_true(notice.code.value() == SqlState("00000"))
    assert_true("PL/pgSQL" in notice.context.value())
    assert_equal(String(notice), "NOTICE: hello DETAIL: more HINT: try this")

    db.execute_batch("DO $$ BEGIN RAISE WARNING 'careful'; RAISE INFO 'é'; END $$")
    assert_equal(len(seen[]), 3)
    assert_equal(String(seen[][1]), "WARNING: careful")
    assert_equal(String(seen[][2]), "INFO: é")


def test_every_way_to_run_sql() raises:
    var db = _db()
    db.execute_batch(
        "CREATE FUNCTION pg_temp.f(i INT) RETURNS INT LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '%', i; RETURN i;"
        " END $$"
    )
    var seen = _collect(db)
    comptime sql = "SELECT pg_temp.f(g) FROM generate_series(1, 5) g"
    _ = db.one_column[Int]("SELECT pg_temp.f(1)")
    var stmt = db.prepare(sql)
    _ = stmt.query()
    with stmt.stream(chunk_size=2) as rows:
        for _ in rows:
            pass
    with db.copy_out("COPY (SELECT pg_temp.f(g) FROM generate_series(1, 5) g) TO STDOUT") as copy:
        for _ in copy:
            pass
    assert_equal(len(seen[]), 16)
    # A notice before an error arrives as well.
    with assert_raises(contains="division by zero"):
        _ = db.one_column[Int]("SELECT 1 / (pg_temp.f(7) - 7)")
    assert_equal(seen[][16].message, "7")


def test_replacing_and_clearing() raises:
    var db = _db()
    var first = _collect(db)
    var second = _collect(db)
    # The first handler was destroyed, with its share of the list.
    assert_equal(first.count(), 1)
    db.execute_batch(RAISE)
    assert_equal(len(first[]), 0)
    assert_equal(len(second[]), 1)

    db.silence_notices()
    assert_equal(second.count(), 1)
    db.execute_batch(RAISE)
    assert_equal(len(second[]), 1)

    var third = _collect(db)
    db.clear_notice_handler()
    assert_equal(third.count(), 1)
    # This one goes to stderr.
    db.execute_batch("DO $$ BEGIN RAISE NOTICE 'expected in the output of this test'; END $$")
    assert_equal(len(third[]), 0)


def _moved(var db: Connection) -> Connection:
    return db^


def test_moving_and_closing() raises:
    var db = _db()
    var seen = _collect(db)
    var connections = List[ArcPointer[Connection]]()
    connections.append(ArcPointer(_moved(db^)))
    connections[0][].execute_batch(RAISE)
    assert_equal(len(seen[]), 1)

    # Rows can outlive the connection and its handler.
    var stmt = connections[0][].prepare("SELECT 'kept'")
    var rows = stmt.query()
    var row = rows.next().value()
    _ = rows^
    _ = stmt^
    connections.clear()
    assert_equal(seen.count(), 1)
    assert_equal(row.get[String](0), "kept")
    with assert_raises(contains="out of range"):
        _ = row.get[String](1)


def test_plain_function() raises:
    var db = _db()

    def print_it(notice: Notice):
        print("expected in the output of this test:", notice)

    db.register_notice_handler(print_it)
    db.execute_batch(RAISE)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
