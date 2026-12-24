from harness import run_suite
from std import os
from std.ffi import c_int, external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from std.time import perf_counter_ns

from zou import Connection, ConnectionPool, Int, List, String


comptime Address = Pointer[NoneType, MutUntrackedOrigin]


def _pool(size: Int, discard_all: Bool = False) raises -> ConnectionPool:
    return ConnectionPool.open(os.getenv("ZOU_TEST_DATABASE_URL"), size=size, discard_all=discard_all)


def _pid(mut db: Connection) raises -> Int:
    return db.one_column[Int]("SELECT pg_backend_pid()")


def _cached(mut db: Connection, sql: String) raises -> Int:
    var stmt = db.prepare_cached(sql)
    return stmt.one_column[Int]()


def test_reuse() raises:
    var pool = _pool(3)
    assert_equal(pool.open_count(), 1)
    var pid: Int
    with pool.connection() as db:
        pid = _pid(db)
        assert_equal(pool.idle_count(), 0)
        var other = pool.connection()
        assert_true(_pid(other) != pid)
        assert_equal(pool.open_count(), 2)
    assert_equal(pool.idle_count(), 2)
    with pool.connection() as db:
        # The one used last, whose caches are warm.
        assert_equal(_pid(db), pid)
    assert_equal(pool.open_count(), 2)


def test_returned_in_the_middle_of_something() raises:
    var pool = _pool(1)
    with pool.connection() as db:
        db.execute_batch("CREATE TEMP TABLE t (x INT)")
        db.execute_batch("BEGIN; INSERT INTO t VALUES (1)")
    with pool.connection() as db:
        assert_true(db.is_autocommit())
        assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 0)
        assert_equal(db.changes(), 0)
        with assert_raises():
            db.execute_batch("BEGIN; SELECT nope")
    with pool.connection() as db:
        assert_true(db.is_autocommit())
        # Not everything is undone.
        db.execute_batch("SET work_mem = '5MB'")
        _ = _cached(db, "SELECT 1")
    with pool.connection() as db:
        assert_equal(db.one_column[String]("SHOW work_mem"), "5MB")
        assert_equal(db.prepared_statement_cache_len(), 1)
    assert_equal(pool.open_count(), 1)


def test_discard_all() raises:
    var pool = _pool(1, discard_all=True)
    with pool.connection() as db:
        db.execute_batch("SET work_mem = '5MB'; CREATE TEMP TABLE t (x INT)")
        _ = _cached(db, "SELECT 1")
    with pool.connection() as db:
        assert_true(db.one_column[String]("SHOW work_mem") != "5MB")
        assert_false(db.table_exists("t"))
        assert_equal(db.prepared_statement_cache_len(), 0)
        assert_equal(_cached(db, "SELECT 1"), 1)


def test_dead_connections_are_replaced() raises:
    var pool = _pool(2)
    # One that is lost while it is in use,
    with pool.connection() as db:
        with assert_raises():
            _ = db.execute("SELECT pg_terminate_backend(pg_backend_pid())")
    assert_equal(pool.open_count(), 0)
    # and one that is lost while it is idle.
    var pid: Int
    with pool.connection() as db:
        pid = _pid(db)
    var killer = Connection.open(os.getenv("ZOU_TEST_DATABASE_URL"))
    assert_true(killer.one_column[Bool]("SELECT pg_terminate_backend($1::int, 5000)", (pid,)))
    with pool.connection() as db:
        assert_true(_pid(db) != pid)
    assert_equal(pool.open_count(), 1)


def test_exhaustion() raises:
    var pool = _pool(2)
    var a = pool.connection()
    var b = pool.connection()
    var start = perf_counter_ns()
    with assert_raises(contains="all 2 connections of the pool are in use"):
        _ = pool.connection(timeout=0.2)
    var seconds = Float64(perf_counter_ns() - start) / 1e9
    assert_true(0.15 < seconds < 5)
    with assert_raises(contains="in use"):
        _ = pool.connection(timeout=0.0)
    # Closing one for good makes room, too.
    a^.close()
    assert_equal(pool.open_count(), 1)
    a = pool.connection(timeout=0.0)
    assert_equal(a.one_column[Int]("SELECT 1"), 1)
    _ = b^
    assert_equal(pool.idle_count(), 1)
    _ = a^
    assert_equal(pool.idle_count(), 2)


def test_opening_fails() raises:
    with assert_raises():
        _ = ConnectionPool.open("host=/nonexistent")
    with assert_raises(contains="at least 1"):
        _ = _pool(0)


def test_connection_outlives_the_pool() raises:
    var pool = _pool(1)
    var db = pool.connection()
    _ = pool^
    assert_equal(db.one_column[Int]("SELECT 1"), 1)


comptime ROUNDS = 200


struct _Work(Movable):
    var pool: ConnectionPool
    var done: Int
    var error: String

    def __init__(out self, pool: ConnectionPool):
        self.pool = pool
        self.done = 0
        self.error = String()


def _worker(arg: Address) abi("C") -> Optional[Address]:
    ref work = arg.unsafe_bitcast[_Work]()[]
    try:
        for i in range(ROUNDS):
            with work.pool.connection() as db:
                # Leave some connections in a transaction, and lose some.
                if i % 50 == 49:
                    try:
                        _ = db.execute("SELECT pg_terminate_backend(pg_backend_pid())")
                    except:
                        pass
                elif i % 10 == 9:
                    db.execute_batch("BEGIN; SELECT 1")
                assert_true(i % 50 == 49 or db.one_column[Int]("SELECT $1::int", (i,)) == i)
            work.done += 1
    except e:
        work.error = String(e)
    return None


def test_threads() raises:
    """More threads than connections, so they have to wait for each other."""
    comptime THREADS = 8
    var pool = _pool(3)
    var work = List[_Work]()
    for _ in range(THREADS):
        work.append(_Work(pool))
    var threads = List[UInt64](length=THREADS, fill=0)
    var function = _worker
    for i in range(THREADS):
        var status = external_call["pthread_create", c_int](
            threads.unsafe_ptr().unsafe_offset(i),
            Optional[Address](None),
            Pointer(to=function).unsafe_bitcast[Address]()[],
            Pointer(to=work[i]).unsafe_bitcast[NoneType](),
        )
        assert_equal(status, 0)
    for i in range(THREADS):
        _ = external_call["pthread_join", c_int](threads[i], Optional[Address](None))
    for i in range(THREADS):
        assert_equal(work[i].error, "")
        assert_equal(work[i].done, ROUNDS)
    assert_true(pool.open_count() <= 3)
    assert_equal(pool.idle_count(), pool.open_count())


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
