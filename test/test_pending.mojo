from db import open_db
from harness import run_suite
from std import os
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from std.time import perf_counter_ns

from zou import Connection, Int, List, PendingConnection, PendingQuery, String, TransactionState, wait_any


def _seconds_since(start: Int) -> Float64:
    return Float64(perf_counter_ns() - start) / 1e9


def test_many_queries_on_one_thread() raises:
    var url = os.getenv("ZOU_TEST_DATABASE_URL")
    var start = perf_counter_ns()
    var opening = List[PendingConnection]()
    for _ in range(8):
        opening.append(Connection.start_open(url.copy()))
    var connections = List[Connection]()
    while case .some(i) = wait_any(opening):
        connections.append(opening.pop(i).result())
    assert_equal(len(connections), 8)

    start = perf_counter_ns()
    var queries = List[PendingQuery[origin_of(connections[0])]]()
    for i in range(8):
        # The last one is done first.
        queries.append(connections[i].start_query("SELECT $1::int, pg_sleep(0.8 - $1 * 0.1)", [i]))
    var order = List[Int]()
    while case .some(i) = wait_any(queries):
        var result = queries.pop(i).result()
        order.append(result.rows.next().value().get[Int](0))
    assert_equal(order, [7, 6, 5, 4, 3, 2, 1, 0])
    # One after the other, they would take 3.6 seconds.
    assert_true(_seconds_since(start) < 2.5)


def test_result() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    var insert = db.start_query("INSERT INTO t SELECT generate_series(1, $1::int)", (5,)).result()
    assert_equal(insert.changes, 5)
    assert_false(insert.rows.next())
    assert_equal(db.changes(), 5)
    var select = db.start_query("SELECT x FROM t WHERE x > :low ORDER BY x", {":low": 3}).result()
    assert_equal(select.rows.next().value().get[Int](0), 4)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 5)


def test_not_ready() raises:
    var db = open_db()
    var query = db.start_query("SELECT pg_sleep(0.3)")
    var start = perf_counter_ns()
    assert_false(query.is_ready())
    assert_false(query.wait(timeout=0.05))
    assert_true(_seconds_since(start) < 0.25)
    assert_true(query.wants_read())
    assert_true(query.wait())
    assert_true(query.is_ready())
    assert_false(query.wants_read())
    assert_equal(query^.result().changes, 1)
    var none = List[PendingConnection]()
    assert_false(wait_any(none))


def test_errors() raises:
    var db = open_db()
    var query = db.start_query("SELECT 'é', nope")
    assert_true(query.wait())
    with assert_raises(contains="at offset 13: nope"):
        _ = query^.result()
    with assert_raises(contains="expected 1"):
        _ = db.start_query("SELECT $1::int")
    with assert_raises(contains="COPY"):
        _ = db.start_query("COPY pg_class TO STDOUT")
    # Fails after the first rows.
    with assert_raises(contains="division by zero"):
        _ = db.start_query("SELECT 1 / (50000 - g) FROM generate_series(1, 60000) g").result()
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_error_at_the_commit() raises:
    """The result arrives before the implicit transaction is committed, which can still fail."""
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT UNIQUE DEFERRABLE INITIALLY DEFERRED); INSERT INTO t VALUES (1)")
    var query = db.start_query("INSERT INTO t VALUES (1)")
    assert_true(query.wait())
    with assert_raises(contains="unique_violation"):
        _ = query^.result()
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 1)


def test_large_parameter() raises:
    # Far more than the socket's buffer holds. The server only reads it bit by bit.
    var db = open_db()
    var text = String("x") * 30_000_000
    var start = perf_counter_ns()
    var query = db.start_query("SELECT length($1::text), $1::text", (text,))
    var started = _seconds_since(start)
    assert_true(query.wants_write())
    var result = query^.result()
    var row = result.rows.next().value()
    assert_equal(row.get[Int](0), 30_000_000)
    assert_true(row.get[String](1) == text)
    assert_true(started < _seconds_since(start))
    # Back in blocking mode.
    assert_equal(db.one_column[Int]("SELECT length($1::text)", (text,)), 30_000_000)


def test_connection_is_busy() raises:
    var db = open_db()
    var conn = Pointer(to=db)
    var stmt = conn[].prepare("SELECT 1")
    var query = conn[].start_query("SELECT 1")
    with assert_raises(contains="busy"):
        _ = conn[].execute("SELECT 1")
    with assert_raises(contains="busy"):
        _ = conn[].start_query("SELECT 1")
    _ = stmt^  # Closed later.
    _ = query^.result()
    assert_equal(conn[].one_column[Int]("SELECT count(*) FROM pg_prepared_statements"), 0)


def test_dropped() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    _ = db.start_query("INSERT INTO t SELECT 1 FROM pg_sleep(0.1)")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 1)
    _ = db.start_query("SELECT nope")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 1)


def test_cancel() raises:
    var db = open_db()
    var handle = db.cancel_handle()
    var query = db.start_query("SELECT pg_sleep(20)")
    assert_false(query.wait(timeout=0.05))
    handle.cancel()
    with assert_raises(contains="query_canceled"):
        _ = query^.result()


def test_in_a_transaction() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    var conn = Pointer(to=db)
    with conn[].transaction() as tx:
        assert_equal(tx.start_query("INSERT INTO t VALUES (1)").result().changes, 1)
        with tx.savepoint() as sp:
            _ = sp.start_query("INSERT INTO t VALUES (2)").result()
            sp.rollback()
        tx.commit()
    assert_equal(conn[].one_column[Int]("SELECT sum(x) FROM t"), 1)

    var tx = conn[].transaction()
    # Taken from the connection, it doesn't keep the transaction alive.
    var query = conn[].start_query("INSERT INTO t VALUES (3)")
    tx^.finish()
    assert_true(conn[].transaction_state() == TransactionState.none)
    with assert_raises(contains="ended before the query"):
        _ = query^.result()
    assert_equal(conn[].one_column[Int]("SELECT sum(x) FROM t"), 1)


def test_lost_connection() raises:
    var db = open_db()
    var query = db.start_query("SELECT pg_terminate_backend(pg_backend_pid())")
    assert_true(query.wait(timeout=10.0))
    with assert_raises():
        _ = query^.result()
    assert_true(db.is_closed())
    db.reset()
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


def test_connecting_fails() raises:
    with assert_raises():
        _ = Connection.start_open("host=/nonexistent").result()
    with assert_raises(contains="invalid"):
        _ = Connection.start_open("nonsense=1")
    # Giving up.
    _ = Connection.start_open(os.getenv("ZOU_TEST_DATABASE_URL"))


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
