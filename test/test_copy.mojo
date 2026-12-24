from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from zou.copy import CopyRowEncoder
from zou.error import BindError

from zou import Connection, CopyRow, Int, List, Optional, PostgresError, SqlState, String, TransactionState, ZouError


def _db() raises -> Connection:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (id INT, name TEXT)")
    return db^


def _count(mut db: Connection) raises -> Int:
    assert_true(db.is_autocommit())
    return db.one_column[Int]("SELECT count(*) FROM t")


def _difficult_texts() -> List[String]:
    return [
        "plain",
        "",
        "tab\there",
        "line\nbreak",
        "carriage\rreturn",
        "\r\n",
        "back\\slash",
        "\\",
        "\\N",
        "\\.",
        "\\t is not a tab",
        "\x08\x0b\x0c\x01\x7f",
        "çüé 日本 🔥",
        "NULL",
        ' "quoted", \'text\' ',
        "\t",
        "\n",
    ]


def test_write_row_matches_execute() raises:
    var db = _db()
    db.execute_batch("CREATE TABLE expected (id INT, name TEXT)")
    var texts = _difficult_texts()
    with db.copy_in("COPY t FROM STDIN") as copy:
        for i in range(len(texts)):
            copy.write_row((i, texts[i]))
        copy.write_row((None, None))
    assert_equal(db.changes(), Int64(len(texts) + 1))
    for i in range(len(texts)):
        _ = db.execute("INSERT INTO expected VALUES ($1, $2)", (i, texts[i]))
    _ = db.execute("INSERT INTO expected VALUES ($1, $2)", (None, None))
    assert_equal(
        db.one_column[Int](
            "SELECT count(*) FROM t JOIN expected e ON t.id IS NOT DISTINCT FROM e.id AND t.name IS NOT DISTINCT"
            " FROM e.name"
        ),
        len(texts) + 1,
    )
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t WHERE name IS NULL"), 1)


def test_types() raises:
    var db = open_db()
    db.execute_batch(
        "CREATE TABLE a (b BOOL, i BIGINT, u NUMERIC, r FLOAT8, s TEXT, y BYTEA, o INT); CREATE TABLE e (LIKE a)"
    )
    var bytes: List[Byte] = [0, 1, 9, 10, 92, 127, 128, 255]
    var none = Optional[Int](None)
    var big = UInt64.max
    with db.copy_in("COPY a FROM STDIN") as copy:
        copy.write_row((True, Int64.min, big, 0.1, "x", bytes.copy(), Optional(5)))
        copy.write_row((False, Int64.max, big, -1e300, String("y"), List[Byte](), none))
    _ = db.execute("INSERT INTO e VALUES ($1,$2,$3,$4,$5,$6,$7)", (True, Int64.min, big, 0.1, "x", bytes.copy(), Optional(5)))
    _ = db.execute(
        "INSERT INTO e VALUES ($1,$2,$3,$4,$5,$6,$7)", (False, Int64.max, big, -1e300, "y", List[Byte](), none)
    )
    assert_equal(db.one_column[Int]("SELECT count(*) FROM (TABLE a INTERSECT TABLE e) x"), 2)
    assert_true(db.one_column[List[Byte]]("SELECT y FROM a WHERE b") == bytes)


@fieldwise_init
struct Person(Copyable):
    var id: Int
    var name: String


__extension Person(CopyRow):
    def write_values(self, mut row: CopyRowEncoder) raises BindError:
        row.add(self.id)
        row.add(self.name)


def test_kinds_of_rows() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (a TEXT, b TEXT); CREATE TABLE n (); CREATE TABLE one (a TEXT)")
    var list: List[String] = ["1", "2"]
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row(list)
        copy.write_row(["3", "4"])
        copy.write_row(Person(5, "6"))
    assert_equal(db.one_column[String]("SELECT string_agg(a || b, ',' ORDER BY a) FROM t"), "12,34,56")

    # A row without columns, and a single empty value, are both an empty line.
    with db.copy_in("COPY n FROM STDIN") as copy:
        copy.write_row(())
        copy.write_row(())
    assert_equal(db.one_column[Int]("SELECT count(*) FROM n"), 2)
    with db.copy_out("COPY n TO STDOUT") as copy:
        assert_equal(len(copy.read_row().value()), 0)
    with db.copy_in("COPY one FROM STDIN") as copy:
        copy.write_row([""])
    with db.copy_out("COPY one TO STDOUT") as copy:
        var row = copy.read_row().value().copy()
        assert_equal(len(row), 1)
        assert_equal(row[0].value(), "")


def test_finish() raises:
    var db = _db()
    with db.copy_in("COPY t FROM STDIN"):
        pass
    assert_equal(db.changes(), 0)

    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((1, "a"))
        assert_equal(copy.finish(), 1)
        assert_equal(copy.finish(), 1)
        with assert_raises(contains="already ended"):
            copy.write_row((2, "b"))
    assert_equal(_count(db), 1)

    # Without a block. Forgetting `finish()` loads nothing, but frees the connection.
    var copy = db.copy_in("COPY t FROM STDIN")
    copy.write_row((2, "b"))
    assert_equal(copy.finish(), 1)
    var forgotten = db.copy_in("COPY t FROM STDIN")
    forgotten.write_row((3, "c"))
    _ = forgotten^
    assert_equal(_count(db), 2)


def _write_and_return(mut db: Connection) raises:
    with db.copy_in("COPY t FROM STDIN") as copy:
        for i in range(10):
            copy.write_row((i, "x"))
            if i == 4:
                return


def _write_and_raise(mut db: Connection) raises ZouError:
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((1, "x"))
        raise ZouError(PostgresError("typed"))


def test_leaving_the_block() raises:
    var db = _db()
    _write_and_return(db)
    assert_equal(_count(db), 5)

    with assert_raises(contains="my own"):
        with db.copy_in("COPY t FROM STDIN") as copy:
            copy.write_row((1, "x"))
            raise Error("my own")
    assert_equal(_count(db), 5)
    with assert_raises(contains="typed"):
        _write_and_raise(db)
    assert_equal(_count(db), 5)


def test_abort() raises:
    var db = _db()
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((1, "x"))
        copy.abort("changed my mind")
        copy.abort()
        assert_equal(copy.finish(), 0)
    assert_equal(_count(db), 0)


def test_rows_that_are_refused() raises:
    var db = _db()
    # Nothing of such a row is sent, so the copy can go on.
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((1, "x"))
        with assert_raises(contains="got 1, expected 2"):
            copy.write_row((2,))
        with assert_raises(contains="got 3, expected 2"):
            copy.write_row((2, "x", 3))
        with assert_raises(contains="nul_byte"):
            copy.write_row((2, "a\0b"))
        copy.write_row((3, "y"))
    assert_equal(_count(db), 2)

    # Left alone, the error leaves the block and nothing is loaded.
    with assert_raises(contains="nul_byte"):
        with db.copy_in("COPY t FROM STDIN") as copy:
            copy.write_row((4, "z"))
            copy.write_row((5, "a\0b"))
    assert_equal(_count(db), 2)


def test_bad_data() raises:
    var db = _db()
    var context = String()
    try:
        with db.copy_in("COPY t FROM STDIN") as copy:
            copy.write_row((1, "x"))
            copy.write_row(("two", "x"))
            for i in range(100000):
                copy.write_row((i, "x"))
    except e:
        assert_true(e.code() == SqlState.INVALID_TEXT_REPRESENTATION, String(e))
        context = e.postgres_error().value().context.value().copy()
    assert_true("line 2, column id" in context, context)
    assert_equal(_count(db), 0)


def test_many_rows_and_csv() raises:
    var db = _db()
    with db.copy_in("COPY t FROM STDIN") as copy:
        for i in range(100000):
            copy.write_row((i, "some text"))
    assert_equal(db.changes(), 100000)
    assert_equal(_count(db), 100000)
    db.execute_batch("TRUNCATE t")

    # Pieces can end anywhere, and may be empty.
    with db.copy_in("COPY t (id, name) FROM STDIN (FORMAT csv, HEADER)") as copy:
        for piece in ["id,na", "me\n1,\"a,", "\nb\"\n", "", "2,"]:
            copy.write(String(piece).as_bytes())
    assert_equal(_count(db), 2)
    assert_equal(db.one_column[String]("SELECT name FROM t WHERE id = 1"), "a,\nb")


def test_wrong_statements() raises:
    var db = _db()
    db.execute_batch("INSERT INTO t VALUES (1, 'x')")
    with assert_raises(contains="only run COPY"):
        _ = db.copy_in("DELETE FROM t")
    with assert_raises(contains="only run COPY"):
        _ = db.copy_out("/* COPY */ -- COPY\n DELETE FROM t")
    with assert_raises(contains="MultipleStatementError"):
        _ = db.copy_in("COPY t FROM STDIN; DELETE FROM t")
    with assert_raises(contains="NoStatementError"):
        _ = db.copy_in("")
    with assert_raises(contains="it is not a COPY FROM STDIN"):
        _ = db.copy_in("COPY t TO '/dev/null'")
    with assert_raises(contains="`copy_out()`"):
        _ = db.copy_in("COPY t TO STDOUT")
    with assert_raises(contains="`copy_in()`"):
        _ = db.copy_out("COPY t FROM STDIN")
    with assert_raises(contains="at offset 7"):
        _ = db.copy_in("COPY t FRM STDIN")
    with assert_raises(contains="undefined_table"):
        _ = db.copy_in("COPY nope FROM STDIN")
    # Elsewhere, COPY is still refused.
    with assert_raises(contains="`copy_in()`"):
        db.execute_batch("COPY t FROM STDIN; DELETE FROM t")
    with assert_raises(contains="`copy_out()`"):
        _ = db.execute("COPY t TO STDOUT")
    assert_equal(_count(db), 1)
    # Comments and case don't matter.
    with db.copy_in(" /* a /* b */ */ -- c\n copy t FROM STDIN") as copy:
        copy.write_row((2, "y"))
    assert_equal(_count(db), 2)


def test_binary() raises:
    var db = _db()
    db.execute_batch("INSERT INTO t VALUES (1, 'x'), (2, NULL); CREATE TABLE t2 (LIKE t)")
    var data = List[Byte]()
    with db.copy_out("COPY t TO STDOUT (FORMAT binary)") as copy:
        with assert_raises(contains="binary"):
            _ = copy.read_row()
        for piece in copy:
            data.extend(Span(piece))
    with db.copy_in("COPY t2 FROM STDIN (FORMAT binary)") as copy:
        with assert_raises(contains="binary"):
            copy.write_row((1, "x"))
        copy.write(data)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM (TABLE t INTERSECT TABLE t2) x"), 2)


def test_copy_out() raises:
    var db = _db()
    var texts = _difficult_texts()
    for i in range(len(texts)):
        _ = db.execute("INSERT INTO t VALUES ($1, $2)", (i, texts[i]))
    _ = db.execute("INSERT INTO t VALUES (NULL, NULL)")

    with db.copy_out("COPY t TO STDOUT") as copy:
        for i in range(len(texts)):
            var row = copy.read_row().value().copy()
            assert_equal(len(row), 2)
            assert_equal(row[0].value(), String(i))
            assert_equal(row[1].value(), texts[i])
        var last = copy.read_row().value().copy()
        assert_false(last[0])
        assert_false(last[1])
        assert_false(copy.read_row())
        assert_false(copy.read_row())
        # Free as soon as the end has been reached.
        assert_true(db.is_autocommit())
    assert_equal(db.changes(), Int64(len(texts) + 1))

    # From one connection straight into another.
    var other = _db()
    with db.copy_out("COPY t TO STDOUT") as source:
        with other.copy_in("COPY t FROM STDIN") as target:
            for data in source:
                target.write(data)
    comptime digest = "SELECT md5(string_agg(coalesce(id || name, 'null'), '|' ORDER BY id)) FROM t"
    assert_equal(other.one_column[String](digest), db.one_column[String](digest))
    assert_equal(_count(other), len(texts) + 1)


def test_copy_out_csv() raises:
    var db = open_db()
    var text = String()
    with db.copy_out("COPY (SELECT g, 'a,b' FROM generate_series(1, 2) g) TO STDOUT (FORMAT csv)") as copy:
        for data in copy:
            text += String(from_utf8=Span(data))
    assert_equal(text, '1,"a,b"\n2,"a,b"\n')


def test_copy_out_not_utf8() raises:
    var db = open_db()
    with assert_raises(contains="not UTF-8"):
        with db.copy_out("COPY (SELECT 'é') TO STDOUT (ENCODING 'latin1')") as copy:
            _ = copy.read_row()


comptime FAILS_AT_FIVE = "COPY (SELECT 1/(5-g) FROM generate_series(1, 10) g) TO STDOUT"


def test_copy_out_errors() raises:
    var db = open_db()
    var seen = 0
    with assert_raises(contains="division by zero"):
        with db.copy_out(FAILS_AT_FIVE) as copy:
            for _ in copy:
                seen += 1
    assert_equal(seen, 4)
    with assert_raises(contains="division by zero"):
        with db.copy_out(FAILS_AT_FIVE) as copy:
            while copy.read():
                pass
    # After the point where the loop stopped.
    with assert_raises(contains="division by zero"):
        with db.copy_out(FAILS_AT_FIVE) as copy:
            _ = copy.read()
    with assert_raises(contains="my own"):
        with db.copy_out(FAILS_AT_FIVE) as copy:
            _ = copy.read()
            raise Error("my own")
    assert_true(db.is_autocommit())


def test_leaving_copy_out_early() raises:
    var db = open_db()
    comptime sql = "COPY (SELECT generate_series(1, 100000)) TO STDOUT"
    with db.copy_out(sql) as copy:
        for _ in copy:
            break
    assert_true(db.is_autocommit())
    assert_equal(db.changes(), 100000)
    var dropped = db.copy_out(sql)
    _ = dropped.read()
    _ = dropped^
    assert_equal(db.one_column[Int]("SELECT 42"), 42)


def test_connection_is_busy() raises:
    var db = _db()
    var conn = Pointer(to=db)
    var stmt = conn[].prepare("SELECT 1")
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((1, "x"))
        with assert_raises(contains="object_in_use"):
            _ = conn[].execute("DELETE FROM t")
        with assert_raises(contains="object_in_use"):
            _ = conn[].copy_in("COPY t FROM STDIN")
        with assert_raises(contains="object_in_use"):
            _ = conn[].stream("SELECT 1")
        with assert_raises(contains="object_in_use"):
            _ = conn[].transaction()
        _ = stmt^  # Closed after the copy.
        copy.write_row((2, "y"))
    assert_equal(_count(db), 2)
    assert_equal(db.one_column[Int]("SELECT count(*) FROM pg_prepared_statements"), 0)

    var count = 0
    with db.copy_out("COPY (SELECT generate_series(1, 1000)) TO STDOUT") as copy:
        for _ in copy:
            count += 1
            if count == 10:
                with assert_raises(contains="object_in_use"):
                    _ = conn[].execute("DELETE FROM t")
    assert_equal(count, 1000)
    assert_equal(_count(db), 2)


def test_transaction() raises:
    var db = _db()
    with db.transaction() as tx:
        with tx.copy_in("COPY t FROM STDIN") as copy:
            copy.write_row((1, "x"))
        with tx.savepoint() as sp:
            with assert_raises(contains="invalid input syntax"):
                with sp.copy_in("COPY t FROM STDIN") as copy:
                    copy.write_row(("bad", "x"))
            sp.rollback()
            with sp.copy_in("COPY t FROM STDIN") as copy:
                copy.write_row((2, "y"))
            with sp.copy_out("COPY t TO STDOUT") as copy:
                assert_equal(copy.finish(), 2)
            sp.commit()
        with tx.copy_out("COPY t TO STDOUT") as copy:
            assert_equal(copy.read_row().value()[1].value(), "x")
        tx.commit()
    assert_equal(_count(db), 2)


def test_everything_a_copy_needs_outlives_it() raises:
    """Nothing but the copy is used after it was made, so only its origin keeps the others alive."""
    var db = _db()
    var tx = db.transaction()
    var copy = tx.copy_in("COPY t FROM STDIN")
    for i in range(1000):
        copy.write_row((i, "x"))
    assert_equal(copy.finish(), 1000)

    var other = _db()
    var outer = other.transaction()
    var sp = outer.savepoint()
    var source = sp.copy_out("COPY (SELECT generate_series(1, 1000)) TO STDOUT")
    var count = 0
    while source.read():
        count += 1
    assert_equal(count, 1000)


def test_transaction_ending_under_a_copy() raises:
    var db = _db()
    var conn = Pointer(to=db)
    var tx = conn[].transaction()
    var copy = conn[].copy_in("COPY t FROM STDIN")
    copy.write_row((1, "x"))
    tx^.finish()
    assert_true(conn[].transaction_state() == TransactionState.none)
    with assert_raises(contains="the transaction ended"):
        _ = copy.finish()

    tx = conn[].transaction()
    var source = conn[].copy_out("COPY (SELECT generate_series(1, 100000)) TO STDOUT")
    _ = source.read()
    tx^.finish()
    assert_true(conn[].transaction_state() == TransactionState.none)
    with assert_raises(contains="the transaction ended"):
        _ = source.read()
    assert_equal(_count(db), 0)


def test_lost_connection() raises:
    var db = _db()
    var other = open_db()
    var pid = db.one_column[Int]("SELECT pg_backend_pid()")
    with assert_raises(contains="terminating connection"):
        with db.copy_in("COPY t FROM STDIN") as copy:
            copy.write_row((1, "x"))
            _ = other.one_column[Bool]("SELECT pg_terminate_backend($1, 5000)", (pid,))
            copy.write_row((2, "x"))


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
