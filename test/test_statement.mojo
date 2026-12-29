from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from zou.oid import INT4_OID
from zou.types.from_sql import FromSQL, FromSQLError
from zou.types.value_ref import ValueRef

from zou import SIMD, Array, DataType, Date, Dict, Int, List, Row, String, Tuple


def _get_int(r: Row) raises -> Int:
    return r.get[Int](0)


def test_execute_named() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE test (id INTEGER, name TEXT)")
    var stmt = db.prepare("INSERT INTO test (id, name) VALUES (:id, :name)")
    assert_equal(stmt.execute({":id": "1", ":name": "one"}), 1)
    # A name that isn't given keeps its value.
    assert_equal(stmt.execute({":id": "2"}), 1)
    # Until the bindings are cleared.
    stmt.clear_bindings()
    assert_equal(stmt.execute({":id": "3"}), 1)
    _ = stmt^
    assert_equal(db.one_column[Int]("SELECT count(*) FROM test WHERE name = 'one'"), 2)
    assert_true(db.one_column[Bool]("SELECT name IS NULL FROM test WHERE id = 3"))


def test_params_collections() raises:
    var db = open_db()
    assert_equal(db.one_column[String]("SELECT $1::text || $2", ["a", "b"]), "ab")
    var array: Array[Int, 2] = [1, 2]
    assert_equal(db.one_column[Int]("SELECT $1::int + $2::int", array), 3)
    assert_equal(db.one_column[String]("SELECT $1::int || $2::text", (1, "x")), "1x")
    assert_equal(db.one_column[Int]("SELECT $1::int - $2::int", {2: 1, 1: 5}), 4)


def test_parameter_count_mismatch() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT $1::int + $2::int")
    assert_equal(stmt.bind_parameter_count(), 2)
    with assert_raises(contains="got 0, expected 2"):
        _ = stmt.query()
    with assert_raises(contains="got 1, expected 2"):
        _ = stmt.query([1])
    with assert_raises(contains="got 3, expected 2"):
        _ = stmt.query((1, 2, 3))
    assert_equal(stmt.one_row(_get_int, (1, 2)), 3)


def test_parameter_names() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT :a::int, $2::int")
    assert_equal(stmt.parameter_index(":a").value(), 1)
    assert_false(stmt.parameter_index(":b"))
    assert_equal(stmt.parameter_name(1).value(), ":a")
    assert_false(stmt.parameter_name(2))
    assert_false(stmt.parameter_name(0))
    assert_false(stmt.parameter_name(3))


def test_columns_are_known_before_running() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (id INTEGER, \"Name\" TEXT, n NUMERIC)")
    var stmt = db.prepare("SELECT * FROM t")
    assert_equal(stmt.column_count(), 3)
    assert_equal(stmt.column_names(), ["id", "Name", "n"])
    assert_equal(stmt.column_index("name"), 1)
    assert_equal(stmt.column_name(2), "n")
    assert_true(stmt.column_type(2) == DataType.numeric)
    assert_equal(stmt.column_oid(0), INT4_OID)
    with assert_raises(contains="has no column named"):
        _ = stmt.column_index("nope")
    with assert_raises(contains="is out of range for a result"):
        _ = stmt.column_name(3)
    _ = stmt^
    var insert = db.prepare("INSERT INTO t VALUES (1)")
    assert_equal(insert.column_count(), 0)


def test_rows_outlive_statement_and_connection() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT g, 'row ' || g FROM generate_series(1, 3) g")
    var kept = List[Row]()
    for row in stmt.query():
        kept.append(row)
    # Running the statement again does not disturb the rows.
    assert_equal(len(stmt.query(_get_int).collect()), 3)
    stmt^.finalize()
    db^.close()
    assert_equal(kept[2].get[String](1), "row 3")
    var view = kept[0].get_ref(1)
    assert_equal(String(view.as_string_span()), "row 1")


def test_connection_is_free_while_iterating() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INTEGER)")
    var stmt = db.prepare("SELECT g FROM generate_series(1, 3) g")
    var rows = stmt.query()
    _ = stmt^
    for row in rows:
        _ = db.execute("INSERT INTO t VALUES ($1)", [row.get[Int](0)])
    assert_equal(db.one_column[Int]("SELECT sum(x) FROM t"), 6)


def test_rows_next_reset_and_break() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT g FROM generate_series(1, 3) g")
    var rows = stmt.query()
    assert_equal(rows.next().value().get[Int](0), 1)
    for row in rows:
        assert_equal(row.get[Int](0), 2)
        break
    assert_equal(rows.next().value().get[Int](0), 3)
    assert_false(rows.next())
    assert_false(rows.next())
    rows.reset()
    assert_equal(rows.next().value().get[Int](0), 1)
    rows.raise_if_error()


def test_mapped_rows_error() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT CASE WHEN g < 3 THEN g END FROM generate_series(1, 4) g")
    with assert_raises(contains="NULL"):
        _ = stmt.query(_get_int).collect()
    var mapped = stmt.query(_get_int)
    var seen = 0
    for _ in mapped:
        seen += 1
    assert_equal(seen, 2)
    with assert_raises(contains="NULL"):
        mapped.raise_if_error()
    mapped.reset()
    mapped.raise_if_error()
    assert_equal(mapped.next().value(), 1)


@fieldwise_init
struct TwoInts(Copyable):
    var a: Int
    var b: Int


def test_typed_rows_errors() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 1")
    with assert_raises(contains="Field count mismatch"):
        _ = stmt.query[TwoInts]().collect()
    _ = stmt^
    var text = db.prepare("SELECT 1 AS a, 'x' AS b")
    with assert_raises(contains="value is TEXT, expected INTEGER"):
        _ = text.query[TwoInts]().collect()


struct _Tracked(FromSQL):
    """Counts live instances in the `Int` whose address is the column's value."""

    var live: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, value: ValueRef) raises FromSQLError:
        self.live = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=Int(value))
        self.live[] += 1

    def __deinit__(deinit self):
        self.live[] -= 1


struct _TrackedRow(Movable):
    var a: _Tracked
    var name: String
    var b: _Tracked
    var n: Int
    var c: _Tracked


def test_typed_rows_destroy_fields_once() raises:
    var live = List[Int](length=1, fill=0)
    var address = Int(live.unsafe_ptr())
    var db = open_db()
    var stmt = db.prepare(
        "SELECT $1::bigint AS a, 'a name too long to be stored inline' AS name, $1 AS b, 1 AS n, $1 AS c"
        " UNION ALL SELECT $1, 'b', $1, 2, $1"
    )
    var rows = stmt.query[_TrackedRow]([address]).collect()
    assert_equal(len(rows), 2)
    assert_equal(rows[0].name, "a name too long to be stored inline")
    assert_equal(rows[1].n, 2)
    assert_equal(live[0], 6)
    _ = rows^
    assert_equal(live[0], 0)


def test_typed_rows_failed_column_destroys_only_earlier_fields() raises:
    var live = List[Int](length=1, fill=0)
    var address = Int(live.unsafe_ptr())
    var db = open_db()
    # Fails on the first, a middle and the last column. Destroying a field that was never written
    # would crash or make the count negative; skipping one that was would leave it positive.
    for sql in [
        "SELECT 'bad' AS a, 'a name too long to be stored inline' AS name, $1::bigint AS b, 1 AS n, $1 AS c",
        "SELECT $1::bigint AS a, 'a name too long to be stored inline' AS name, $1 AS b, 'bad' AS n, $1 AS c",
        "SELECT $1::bigint AS a, 'a name too long to be stored inline' AS name, $1 AS b, 1 AS n, 'bad' AS c",
    ]:
        var stmt = db.prepare(sql)
        with assert_raises(contains="value is TEXT, expected INTEGER"):
            _ = stmt.query[_TrackedRow]([address]).collect()
        assert_equal(live[0], 0)
    # Reading through `live` here keeps the counter allocated until every row is gone.
    assert_equal(len(live), 1)


struct _Name(Copyable):
    var first: String
    var last: String


struct _CaseClash(Movable):
    var x: Int
    var X: Int


def test_typed_rows_match_columns_by_name() raises:
    var db = open_db()
    db.execute_batch(
        'CREATE TABLE p ("LAST" TEXT, "First" TEXT);',
        "INSERT INTO p VALUES ('Lovelace', 'Ada'), ('Hopper', 'Grace')",
    )
    var stmt = db.prepare("SELECT * FROM p")
    var names = stmt.query[_Name]().collect()
    assert_equal(len(names), 2)
    assert_equal(names[0].first, "Ada")
    assert_equal(names[0].last, "Lovelace")
    assert_equal(names[1].first, "Grace")
    assert_equal(names[1].last, "Hopper")
    # Starting again reads the same columns.
    var rows = stmt.query[_Name]()
    assert_equal(rows.next().value().first, "Ada")
    rows.reset()
    assert_equal(rows.next().value().last, "Lovelace")


def test_typed_rows_column_mismatch_raises() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 'Ada' AS first, 'Lovelace' AS surname")
    with assert_raises(contains="No column named 'last'"):
        _ = stmt.query[_Name]().collect()
    with assert_raises(contains="first, surname"):
        _ = stmt.query[_Name]().collect()
    # A `for` loop stops at the error and keeps it.
    var rows = stmt.query[_Name]()
    for _ in rows:
        assert_true(False)
    with assert_raises(contains="No column named 'last'"):
        rows.raise_if_error()
    _ = rows^
    # A repeated column name leaves another field without a column.
    stmt = db.prepare("SELECT 'Ada' AS first, 'Bob' AS first")
    with assert_raises(contains="No column named 'last'"):
        _ = stmt.query[_Name]().collect()
    # Expressions need a name.
    stmt = db.prepare("SELECT 'Ada', 'Lovelace'")
    with assert_raises(contains="Rename a column with `AS`"):
        _ = stmt.query[_Name]().collect()
    stmt = db.prepare('SELECT 1 AS x, 2 AS "X"')
    with assert_raises(contains="matches more than one field"):
        _ = stmt.query[_CaseClash]().collect()


struct _Celsius(Copyable, FromSQL):
    """Implements `FromSQL` itself, so it is read as one value rather than by field."""

    var degrees: Float64

    def __init__(out self, value: ValueRef) raises FromSQLError:
        self.degrees = Float64(value) / 10


def test_query_single_column() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (n INTEGER, s TEXT); INSERT INTO t VALUES (1, 'a'), (2, NULL), (3, 'c')")
    var stmt = db.prepare("SELECT n FROM t WHERE n >= $1 ORDER BY n")
    assert_equal(stmt.query[Int]([2]).collect(), [2, 3])
    var total = 0
    for n in stmt.query[Int]([1]):
        total += n
    assert_equal(total, 6)
    assert_equal(stmt.query([1]).as_type[Int]().collect(), [1, 2, 3])
    assert_equal(len(stmt.query[Int]([9]).collect()), 0)

    stmt = db.prepare("SELECT s FROM t ORDER BY n")
    var names = stmt.query[Optional[String]]().collect()
    assert_equal(len(names), 3)
    assert_equal(names[0].value(), "a")
    assert_false(Bool(names[1]))
    assert_equal(names[2].value(), "c")

    # An array is one value.
    stmt = db.prepare("SELECT array_agg(n ORDER BY n) FROM t")
    assert_equal(stmt.query[List[Int]]().collect()[0], [1, 2, 3])

    # So is a struct that implements `FromSQL`, whatever the column's name.
    stmt = db.prepare("SELECT 215.0::float8 AS reading")
    assert_equal(stmt.query[_Celsius]().collect()[0].degrees, 21.5)
    stmt = db.prepare("SELECT '2024-01-31'::date AS day")
    assert_equal(stmt.query[Date]().collect()[0].year(), 2024)


def test_query_single_column_errors() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 1, 2")
    with assert_raises(contains="but the query returned 2"):
        _ = stmt.query[Int]().collect()
    stmt = db.prepare("SELECT CASE WHEN g < 2 THEN g END FROM generate_series(1, 2) g")
    with assert_raises(contains="value is NULL"):
        _ = stmt.query[Int]().collect()
    var rows = stmt.query[Int]()
    var count = 0
    for _ in rows:
        count += 1
    assert_equal(count, 1)
    with assert_raises(contains="value is NULL"):
        rows.raise_if_error()


def test_exists() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 1 WHERE $1::int = 1")
    assert_true(stmt.exists([1]))
    assert_false(stmt.exists([2]))


def test_statement_one_row_and_column() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT g FROM generate_series(1, $1::int) g")
    assert_equal(stmt.one_row(_get_int, [1]), 1)
    assert_equal(stmt.one_column[Int]([5]), 1)
    assert_false(stmt.maybe_one_row(_get_int, [0]))
    with assert_raises(contains="more than one row"):
        _ = stmt.one_row(_get_int, [2])
    with assert_raises(contains="returned no rows"):
        _ = stmt.one_column[Int]([0])


def test_row_access() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 1 AS a, 'x' AS \"B\", NULL AS c")
    for row in stmt.query():
        assert_equal(String(row), "(1, x, NULL)")
        assert_equal(row.column_count(), 3)
        assert_equal(row.get[Int]("A"), 1)
        assert_equal(row.get[String]("b"), "x")
        assert_false(row.get[Optional[Int]]("c"))
        with assert_raises(contains="is out of range for a result"):
            _ = row.get[Int](3)
        with assert_raises(contains="is out of range for a result"):
            _ = row.get[Int](-1)
        with assert_raises(contains="has no column named"):
            _ = row.get[Int]("nope")
        with assert_raises(contains='Column 1 ("B")'):
            _ = row.get[Int](1)


def test_empty_and_multiple_statements() raises:
    var db = open_db()
    for sql in ["", ";", "-- nothing", "/* nothing */ ;"]:
        with assert_raises(contains="no statement"):
            _ = db.prepare(String(sql))
        with assert_raises(contains="no statement"):
            _ = db.execute(String(sql))
    with assert_raises(contains="more than one statement"):
        _ = db.prepare("SELECT 1; SELECT 2")
    with assert_raises(contains="more than one statement"):
        _ = db.execute("CREATE TABLE a (x int); CREATE TABLE b (x int)")
    assert_false(db.table_exists("a"))
    _ = db.prepare("SELECT 1; -- done")


def test_function_body_with_semicolons_is_one_statement() raises:
    var db = open_db()
    if db.server_version() < 140000:
        return
    _ = db.execute("CREATE FUNCTION pg_temp.two() RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT 1; SELECT 2; END")
    assert_equal(db.one_column[Int]("SELECT pg_temp.two()"), 2)


def test_statements_are_closed_on_the_server() raises:
    var db = open_db()
    comptime count = "SELECT count(*) FROM pg_prepared_statements"
    for _ in range(3):
        _ = db.prepare("SELECT 1")
    assert_equal(db.one_column[Int](count), 0)
    # Closing also works inside a failed transaction, where `DEALLOCATE` would not.
    var tx = db.transaction()
    var stmt = tx.conn[].prepare("SELECT 1/$1::int")
    with assert_raises(contains="division by zero"):
        _ = stmt.query([0])
    _ = stmt^
    tx.rollback()
    _ = tx^
    assert_equal(db.one_column[Int](count), 0)


def test_repr_shows_original_sql() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT :a::int")
    assert_equal(stmt.__repr__(), "Statement(SELECT :a::int)")


def test_query_with_capturing_transform() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT 1 UNION ALL SELECT 2")
    var offset = 10

    def add(row: Row) raises {var offset} -> Int:
        return row.get[Int](0) + offset

    var total = 0
    for value in stmt.query(transform=add):
        total += value
    assert_equal(total, 23)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
