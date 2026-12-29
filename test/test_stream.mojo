from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Connection, Int, List, PostgresError, Row, SqlState, String, TransactionState, ZouError


comptime SERIES = "SELECT g FROM generate_series(1, $1::int) g"
comptime FAILS_AT_FIVE = "SELECT 1/(5-g) FROM generate_series(1, 10) g"


@fieldwise_init
struct Pair(Copyable):
    var id: Int
    var name: String


def _to_int(row: Row) raises -> Int:
    return row.get[Int](0)


def _assert_usable(mut db: Connection) raises:
    assert_true(db.is_autocommit())
    assert_equal(db.one_column[Int]("SELECT 42"), 42)


def _assert_busy(error: ZouError) raises:
    assert_true(error.code() == SqlState.OBJECT_IN_USE, String(error))


def test_sizes() raises:
    var db = open_db()
    for size in [0, 1, 99, 100, 101, 200, 250]:
        for chunk_size in [1, 100, 1000]:
            if chunk_size == 1 and size > 101:
                continue
            var expected = 0
            with db.stream(SERIES, (size,), chunk_size=chunk_size) as rows:
                for row in rows:
                    expected += 1
                    assert_equal(row.get[Int]("g"), expected)
            assert_equal(expected, size)
            _assert_usable(db)


def test_invalid_chunk_size() raises:
    var db = open_db()
    for chunk_size in [0, -1]:
        with assert_raises(contains="chunk_size must be at least 1"):
            _ = db.stream(SERIES, (1,), chunk_size=chunk_size)
    # Larger than the C int libpq takes.
    assert_equal(len(db.stream(SERIES, (3,), chunk_size=Int.max).map(_to_int).collect()), 3)
    _assert_usable(db)


def test_next() raises:
    var db = open_db()
    var rows = db.stream(SERIES, (2,))
    assert_equal(rows.next().value().get[Int](0), 1)
    assert_equal(rows.next().value().get[Int](0), 2)
    assert_false(rows.next())
    assert_false(rows.next())
    # The connection is free as soon as the end has been reached.
    _assert_usable(db)
    assert_false(rows.next())


def test_error_in_sql() raises:
    var db = open_db()
    # The mistake is raised by `stream()` itself, with its position.
    with assert_raises(contains="at offset 16"):
        _ = db.stream("SELECT :a::int, nope", {":a": 1})
    with assert_raises(contains="more than one statement"):
        _ = db.stream("SELECT 1; SELECT 2")
    with assert_raises(contains="no statement"):
        _ = db.stream("-- nothing")
    with assert_raises(contains="Invalid parameter count"):
        _ = db.stream(SERIES)
    _assert_usable(db)


def test_error_halfway() raises:
    var db = open_db()
    # At the end of the block, because the loop can't raise.
    var seen = 0
    with assert_raises(contains="division by zero"):
        with db.stream(FAILS_AT_FIVE, chunk_size=1) as rows:
            for _ in rows:
                seen += 1
    assert_equal(seen, 4)
    _assert_usable(db)

    # The rows that did not fill a chunk are lost.
    seen = 0
    with assert_raises(contains="division by zero"):
        with db.stream(FAILS_AT_FIVE, chunk_size=3) as rows:
            for _ in rows:
                seen += 1
    assert_equal(seen, 3)

    with assert_raises(contains="division by zero"):
        with db.stream(FAILS_AT_FIVE, chunk_size=1) as rows:
            while rows.next():
                pass
    with assert_raises(contains="division by zero"):
        with db.stream(_failing(), _to_int, chunk_size=2) as values:
            for _ in values:
                pass
    with assert_raises(contains="division by zero"):
        _ = db.stream(_failing(), _to_int, chunk_size=2).collect()
    _assert_usable(db)

    # Without a block, `raise_if_error()` tells.
    var rows = db.stream(FAILS_AT_FIVE, chunk_size=1)
    for _ in rows:
        pass
    with assert_raises(contains="division by zero"):
        rows.raise_if_error()

    # A loop over a temporary loses the error, but frees the connection.
    for _ in db.stream(FAILS_AT_FIVE, chunk_size=1):
        pass
    _assert_usable(db)


def _failing() -> String:
    return FAILS_AT_FIVE


def test_error_while_discarding() raises:
    """An error after the point where the loop stopped is not hidden."""
    var db = open_db()
    with assert_raises(contains="division by zero"):
        with db.stream(FAILS_AT_FIVE, chunk_size=1) as rows:
            for _ in rows:
                break
    _assert_usable(db)


def test_error_at_commit() raises:
    """A deferred constraint is checked after the last row was sent."""
    var db = open_db()
    db.execute_batch("CREATE TABLE u (x INT UNIQUE DEFERRABLE INITIALLY DEFERRED)")
    var seen = 0
    with assert_raises(contains="unique_violation"):
        with db.stream("INSERT INTO u VALUES (1), (1) RETURNING x") as rows:
            for _ in rows:
                seen += 1
    assert_equal(seen, 2)
    with assert_raises(contains="unique_violation"):
        _ = db.stream("INSERT INTO u VALUES (1), (1)")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM u"), 0)


def _first(mut db: Connection) raises -> Int:
    with db.stream(SERIES, (1000,)) as rows:
        for row in rows:
            return row.get[Int](0)
    return -1


def _raise_typed(mut db: Connection) raises ZouError:
    with db.stream(FAILS_AT_FIVE, chunk_size=1) as rows:
        for _ in rows:
            raise ZouError(PostgresError("typed"))


def test_leaving_early() raises:
    var db = open_db()
    with db.stream(SERIES, (1000,)) as rows:
        for row in rows:
            if row.get[Int](0) == 150:
                break
    _assert_usable(db)

    assert_equal(_first(db), 1)
    _assert_usable(db)

    # The block's own error comes through, not one from the query. A typed one keeps its type.
    var message = String()
    try:
        _raise_typed(db)
    except e:
        message = e.postgres_error().value().message.copy()
    assert_equal(message, "typed")
    with assert_raises(contains="my own"):
        with db.stream(FAILS_AT_FIVE, chunk_size=1) as rows:
            for _ in rows:
                raise Error("my own")
    _assert_usable(db)

    # Without a block.
    var rows = db.stream(SERIES, (1000,))
    _ = rows.next()
    _ = rows^
    _assert_usable(db)


def test_returning_takes_effect_when_left_early() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    with db.stream("INSERT INTO t SELECT generate_series(1, 1000) RETURNING x") as rows:
        _ = rows.next()
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 1000)


def test_statement_without_rows() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    with db.stream("INSERT INTO t VALUES (1), (2), (3)") as rows:
        assert_false(rows.next())
    assert_equal(db.changes(), 3)


def test_copy_is_refused() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    for sql in ["COPY t FROM STDIN", "COPY t TO STDOUT"]:
        with assert_raises(contains="COPY"):
            _ = db.stream(String(sql))
        _assert_usable(db)


def test_connection_is_busy() raises:
    """Nothing can cut a stream short: it raises instead, and the stream still returns every row."""
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    # Prepared before the stream. A raw pointer stands in for code the borrow checker can't see through.
    var conn = Pointer(to=db)
    var stmt = conn[].prepare("SELECT 1")
    var refused = 0
    var count = 0
    with db.stream(SERIES, (1000,)) as rows:
        for _ in rows:
            count += 1
            if count != 150:
                continue
            try:
                _ = conn[].execute("INSERT INTO t VALUES (1)")
            except e:
                _assert_busy(e)
                refused += 1
            try:
                conn[].execute_batch("INSERT INTO t VALUES (1)")
            except e:
                _assert_busy(ZouError(e^))
                refused += 1
            try:
                _ = conn[].one_column[Int]("SELECT 1")
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = conn[].prepare("SELECT 1")
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = stmt.query()
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = conn[].stream("SELECT 1")
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = stmt.stream()
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = conn[].transaction()
            except e:
                _assert_busy(e)
                refused += 1
            try:
                _ = conn[].savepoint()
            except e:
                _assert_busy(e)
                refused += 1
    assert_equal(refused, 9)
    assert_equal(count, 1000)
    _assert_usable(db)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 0)


def test_dropping_statements_while_busy() raises:
    var db = open_db()
    var conn = Pointer(to=db)
    var dropped = conn[].prepare("SELECT 1")
    var discarded = conn[].prepare("SELECT 2")
    var finalized = conn[].prepare("SELECT 3")
    _ = conn[].prepare_cached("SELECT 4")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM pg_prepared_statements"), 4)

    var rows = conn[].stream(SERIES, (1000,))
    _ = rows.next()
    _ = dropped^
    discarded^.discard()
    finalized^.finalize()
    conn[].flush_prepared_statement_cache()
    var count = 1
    while rows.next():
        count += 1
    assert_equal(count, 1000)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM pg_prepared_statements"), 0)


def test_rows_outlive_everything() raises:
    var kept = List[Row]()
    var db = open_db()
    with db.stream("SELECT g, 'row ' || g FROM generate_series(1, 5) g", chunk_size=2) as rows:
        for row in rows:
            kept.append(row)
    db^.close()
    assert_equal(len(kept), 5)
    for i in range(5):
        assert_equal(kept[i].get[String](1), String("row ", i + 1))


def test_prepared_and_cached() raises:
    var db = open_db()
    var stmt = db.prepare(SERIES)
    for size in [250, 3]:
        with stmt.stream((size,)) as rows:
            assert_equal(len(rows.collect()), size)
        with stmt.stream(_to_int, (size,)) as values:
            assert_equal(len(values.collect()), size)
    # `stmt` is not used again, but must live as long as the stream.
    var last = stmt.stream((1000,))
    var count = 0
    while last.next():
        count += 1
    assert_equal(count, 1000)

    var cached = db.prepare_cached(SERIES)
    with cached.stream((3,)) as rows:
        assert_equal(len(rows.collect()), 3)
    _ = cached^
    assert_equal(db.prepared_statement_cache_len(), 1)


def test_stale_cached_statement() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT); INSERT INTO t VALUES (1)")
    _ = db.prepare_cached("SELECT * FROM t")
    db.execute_batch("ALTER TABLE t ADD COLUMN y INT")
    with db.transaction() as tx:
        with assert_raises(contains="cached plan must not change result type"):
            var stale = tx.prepare_cached("SELECT * FROM t")
            _ = stale.stream()
        tx.rollback()
    assert_equal(db.prepared_statement_cache_len(), 0)
    _ = db.prepare_cached("SELECT * FROM t")
    db.execute_batch("ALTER TABLE t DROP COLUMN y, ADD COLUMN z TEXT")
    # Outside of a transaction, it is prepared again.
    var stmt = db.prepare_cached("SELECT * FROM t")
    with stmt.stream() as rows:
        assert_equal(rows.next().value().column_count(), 2)


def test_mapped_and_typed() raises:
    var db = open_db()
    var sql = String("SELECT g AS id, 'n' || g AS name FROM generate_series(1, 5) g")

    var offset = 10

    def shifted(row: Row) raises {var offset} -> Int:
        return row.get[Int](0) + offset

    var total = 0
    with db.stream(sql, transform=shifted, chunk_size=2) as values:
        for value in values:
            total += value
    assert_equal(total, 65)

    var names = String()
    with db.stream[Pair](sql, chunk_size=2) as pairs:
        for pair in pairs:
            names += pair.name
    assert_equal(names, "n1n2n3n4n5")

    var stmt = db.prepare(sql)
    with stmt.stream[Pair]() as pairs:
        assert_equal(pairs.collect()[4].id, 5)


def test_typed() raises:
    var db = open_db()
    # The columns are matched once, for all chunks.
    with db.stream[Pair]("SELECT 'n' || g AS name, g AS id FROM generate_series(1, 5) g", chunk_size=2) as pairs:
        var last = 0
        for pair in pairs:
            last += 1
            assert_equal(pair.id, last)
            assert_equal(pair.name, String("n", last))
        assert_equal(last, 5)
    with db.stream[Int](SERIES, (5,), chunk_size=2) as values:
        assert_equal(values.collect(), [1, 2, 3, 4, 5])
    var stmt = db.prepare(SERIES)
    with stmt.stream[Int]((3,)) as values:
        assert_equal(values.collect(), [1, 2, 3])
    with assert_raises(contains="No column named 'id'"):
        with db.stream[Pair]("SELECT g, 'a' AS name FROM generate_series(1, 1000) g") as pairs:
            for _ in pairs:
                pass
    _assert_usable(db)


def _refuse_three(row: Row) raises -> Int:
    var value = row.get[Int](0)
    if value == 3:
        raise Error("no threes")
    return value


def test_transform_error() raises:
    var db = open_db()
    var seen = 0
    with assert_raises(contains="no threes"):
        with db.stream(SERIES, _refuse_three, (1000,)) as values:
            for _ in values:
                seen += 1
    assert_equal(seen, 2)
    _assert_usable(db)

    # Buffered rows report errors at the end of a block too.
    var stmt = db.prepare(SERIES)
    with assert_raises(contains="no threes"):
        with stmt.query(_refuse_three, (5,)) as values:
            for _ in values:
                pass
    with assert_raises(contains="Field count mismatch"):
        with stmt.query[Pair]((5,)) as pairs:
            for _ in pairs:
                pass


def test_transaction() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO t SELECT generate_series(1, 1000)")
        with tx.stream("SELECT x FROM t") as rows:
            for _ in rows:
                break
        with tx.savepoint() as sp:
            with sp.stream("SELECT x FROM t", _to_int) as values:
                assert_equal(len(values.collect()), 1000)
            with assert_raises(contains="division by zero"):
                with sp.stream(FAILS_AT_FIVE) as rows:
                    _ = rows.next()
            sp.rollback()
            sp.commit()
        # Committing while rows are being read is refused, and does no harm.
        var pairs = tx.stream[Pair]("SELECT x AS id, 'a' AS name FROM t")
        _ = pairs.next()
        with assert_raises(contains="the connection is busy"):
            tx.commit()
        assert_equal(len(pairs.collect()), 999)
        tx.commit()
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 1000)


def test_everything_a_stream_needs_outlives_it() raises:
    """Nothing but the stream is used after it was made, so only its origin keeps the others alive."""
    var other = open_db()
    var stmt = other.prepare(SERIES)
    var mapped = stmt.stream(_to_int, (1000,))
    assert_equal(len(mapped.collect()), 1000)

    var third = open_db()
    var outer = third.transaction()
    var sp = outer.savepoint()
    var values = sp.stream(SERIES, (1000,))
    var seen = 0
    while values.next():
        seen += 1
    assert_equal(seen, 1000)

    var db = open_db()
    var tx = db.transaction()
    # `tx` is not used after this, but dropping it now would roll back and lose the rows.
    var rows = tx.stream(SERIES, (1000,))
    var count = 0
    while rows.next():
        count += 1
    assert_equal(count, 1000)


def test_transaction_ending_under_a_stream() raises:
    """A stream taken from the connection doesn't keep the transaction alive, but must not lose rows silently."""
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INT)")
    var conn = Pointer(to=db)
    var tx = conn[].transaction()
    _ = tx.execute("INSERT INTO t VALUES (1)")
    var rows = conn[].stream(SERIES, (1000,))
    _ = rows.next()
    _ = tx^
    # Rolled back, rather than left open because the connection was busy.
    assert_true(conn[].transaction_state() == TransactionState.none)
    assert_equal(conn[].one_column[Int]("SELECT count(*) FROM t"), 0)
    var other = conn[].stream(SERIES, (1000,))
    with assert_raises(contains="the transaction ended"):
        while rows.next():
            pass
    assert_false(rows.next())
    _ = rows^
    # The interrupted stream left the one after it alone.
    var count = 0
    while other.next():
        count += 1
    assert_equal(count, 1000)


def test_lost_connection() raises:
    var db = open_db()
    with assert_raises(contains="terminating connection"):
        with db.stream(
            "SELECT CASE WHEN g = 500 THEN pg_terminate_backend(pg_backend_pid()) END FROM generate_series(1, 1000) g",
        ) as rows:
            for _ in rows:
                pass


def test_error_context() raises:
    var db = open_db()
    var context = String()
    try:
        db.execute_batch("DO $$ BEGIN PERFORM 1/0; END $$")
    except e:
        context = e.context.value().copy()
    assert_true("PL/pgSQL" in context, context)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
