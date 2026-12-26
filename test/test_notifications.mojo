from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true
from std.time import perf_counter
from zou.connection import Connection

from zou import Int, String


def _channel(mut db: Connection, name: String) raises -> String:
    # Test files share a database.
    return String(name, " ", db.one_column[Int]("SELECT pg_backend_pid()"))


def test_between_connections() raises:
    var db = open_db()
    var other = open_db()
    var channel = _channel(db, 'An "odd" name;')
    db.listen(channel)
    assert_equal(len(db.notifications()), 0)
    other.notify(channel, "é'1")
    other.notify(channel)
    var received = db.notifications(timeout=10.0)
    if len(received) == 1:
        received.extend(db.notifications(timeout=10.0))
    assert_equal(len(received), 2)
    assert_equal(received[0].channel, channel)
    assert_equal(received[0].payload, "é'1")
    assert_equal(received[0].pid, other.one_column[Int]("SELECT pg_backend_pid()"))
    assert_equal(received[1].payload, "")


def test_already_received() raises:
    var db = open_db()
    var channel = _channel(db, "own")
    db.listen(channel)
    db.notify(channel, "a")
    # This arrives together with the result of another statement.
    assert_equal(db.one_column[Int]("SELECT 1"), 1)
    var received = db.notifications(timeout=None)
    assert_equal(received[0].payload, "a")


def test_timeout() raises:
    var db = open_db()
    db.listen(_channel(db, "quiet"))
    var start = perf_counter()
    assert_equal(len(db.notifications(timeout=0.2)), 0)
    var elapsed = perf_counter() - start
    assert_true(0.19 < elapsed < 5, String(elapsed))
    assert_equal(len(db.notifications(timeout=-1.0)), 0)


def test_transactions() raises:
    var db = open_db()
    var other = open_db()
    var channel = _channel(db, "tx")
    db.listen(channel)
    with other.transaction() as tx:
        tx.notify(channel, "rolled back")
        tx.rollback()
    with other.transaction() as tx:
        tx.notify(channel, "committed")
        assert_equal(len(db.notifications(timeout=0.05)), 0)
        tx.commit()
    var received = db.notifications(timeout=10.0)
    assert_equal(len(received), 1)
    assert_equal(received[0].payload, "committed")


def test_unlisten() raises:
    var db = open_db()
    var a = _channel(db, "a")
    var b = _channel(db, "b")
    db.listen(a)
    db.listen(b)
    db.unlisten(a)
    db.notify(a, "1")
    db.notify(b, "2")
    var received = db.notifications(timeout=10.0)
    assert_equal(len(received), 1)
    assert_equal(received[0].payload, "2")
    db.unlisten()
    db.notify(b)
    assert_equal(len(db.notifications(timeout=0.05)), 0)


def test_errors() raises:
    var db = open_db()
    with assert_raises(contains="longer than 63"):
        db.listen(String("x") * 64)
    with assert_raises():
        db.listen("")
    with assert_raises(contains="busy"):
        with db.stream("SELECT generate_series(1, 1000)", chunk_size=1):
            _ = Pointer(to=db)[].notifications()
    var pid = db.one_column[Int]("SELECT pg_backend_pid()")
    var other = open_db()
    _ = other.one_column[Bool]("SELECT pg_terminate_backend($1)", [pid])
    with assert_raises():
        _ = db.notifications(timeout=10.0)
    assert_true(db.is_closed())


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
