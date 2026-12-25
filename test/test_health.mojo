from db import open_db
from harness import run_suite
from std import os
from std.ffi import c_int, external_call
from std.memory import ArcPointer
from std.sys import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from zou.connection import Connection

from zou import Notice, ServerStatus, String, ping


def _kill(mut db: Connection) raises:
    var pid = db.one_column[Int]("SELECT pg_backend_pid()")
    var other = open_db()
    assert_true(other.one_column[Bool]("SELECT pg_terminate_backend($1, 5000)", [pid]))


def test_reset() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    _ = db.prepare_cached("SELECT 1")
    assert_false(db.is_closed())
    _kill(db)
    with assert_raises(contains="terminat"):
        _ = db.one_column[Int]("SELECT 1")
    assert_true(db.is_closed())
    with assert_raises():
        _ = db.cancel_handle()

    db.reset()
    assert_false(db.is_closed())
    assert_equal(db.prepared_statement_cache_len(), 0)
    var stmt = db.prepare_cached("SELECT 1")
    assert_equal(stmt.one_column[Int](), 1)
    _ = stmt^
    assert_false(db.table_exists("t"))
    # A healthy connection can be reset too, which ends its transaction.
    db.execute_batch("BEGIN")
    db.reset()
    assert_true(db.is_autocommit())


def test_statements_and_streams_after_reset() raises:
    var db = open_db()
    var pointer = Pointer(to=db)
    var cached = db.prepare_cached("SELECT $1::int")
    var plain = db.prepare("SELECT 2")
    pointer[].reset()
    # The one from the cache is prepared again.
    assert_equal(cached.one_column[Int]([5]), 5)
    with assert_raises(contains="does not exist"):
        _ = plain.one_column[Int]()
    _ = plain^
    _ = cached^
    assert_equal(db.prepared_statement_cache_len(), 1)

    var stream = db.stream("SELECT generate_series(1, 1000)", chunk_size=10)
    _ = stream.next()
    pointer[].reset()
    with assert_raises():
        for _ in range(1000):
            _ = stream.next()
    _ = stream^
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_ping() raises:
    assert_true(ping(os.getenv("ZOU_TEST_DATABASE_URL")) == ServerStatus.accepting)
    assert_true(ping("host=/nonexistent") == ServerStatus.no_response)
    assert_true(ping("nonsense=1") == ServerStatus.not_attempted)


def test_cancel() raises:
    var db = open_db()
    db.execute_batch("SET client_min_messages = notice")
    var handle = ArcPointer(db.cancel_handle())

    # Called while the statement is running, just like another thread would.
    def cancel(notice: Notice) {var handle}:
        try:
            handle[].cancel()
        except e:
            print(e)

    db.register_notice_handler(cancel)
    for _ in range(2):  # A handle can be used more than once.
        try:
            db.execute_batch("DO $$ BEGIN RAISE NOTICE 'x'; PERFORM pg_sleep(30); END $$")
            raise Error("expected the statement to be cancelled")
        except e:
            assert_true("query_canceled" in String(e), String(e))
        assert_equal(db.one_column[Int]("SELECT 1"), 1)
    # Nothing is running.
    handle[].cancel()
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_cancel_a_stream() raises:
    var db = open_db()
    var handle = db.cancel_handle()
    with assert_raises(contains="query_canceled"):
        with db.stream("SELECT generate_series(1, 2000000000)", chunk_size=1) as rows:
            _ = rows.next()
            handle.cancel()
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_is_valid() raises:
    var db = open_db()
    assert_true(db.is_valid())
    assert_true(db.is_valid(None))
    assert_equal(db.one_column[Int]("SELECT 1"), 1)

    # In a transaction, even a failed one.
    db.execute_batch("BEGIN")
    assert_true(db.is_valid())
    with assert_raises(contains="division by zero"):
        db.execute_batch("SELECT 1/0")
    assert_true(db.is_valid())
    db.execute_batch("ROLLBACK")

    var pointer = Pointer(to=db)
    var stream = db.stream("SELECT generate_series(1, 1000)", chunk_size=10)
    _ = stream.next()
    with assert_raises(contains="busy"):
        _ = pointer[].is_valid()
    _ = stream^

    _kill(db)
    assert_false(db.is_closed())
    assert_false(db.is_valid())
    assert_true(db.is_closed())
    assert_false(db.is_valid())
    db.reset()
    assert_true(db.is_valid())


def test_is_valid_gives_up() raises:
    if os.getenv("ZOU_TEST_DATABASE_URL"):
        return  # The server process may be on another machine.
    var db = open_db()
    var pid = c_int(db.one_column[Int]("SELECT pg_backend_pid()"))
    comptime SIGSTOP: c_int = 17 if CompilationTarget.is_macos() else 19
    comptime SIGCONT: c_int = 19 if CompilationTarget.is_macos() else 18
    # A server process that is stopped doesn't answer.
    assert_equal(external_call["kill", c_int](pid, SIGSTOP), 0)
    var is_valid = db.is_valid(0.05)
    _ = external_call["kill", c_int](pid, SIGCONT)
    assert_false(is_valid)
    assert_true(db.is_closed())
    with assert_raises():
        _ = db.one_column[Int]("SELECT 1")
    db.reset()
    assert_equal(db.one_column[Int]("SELECT 2"), 2)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
