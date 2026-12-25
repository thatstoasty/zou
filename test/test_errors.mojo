from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true
from zou.params import Params

from zou import Connection, Int, Row, SqlState, String, ZouError


def _error[P: AnyType](mut db: Connection, sql: String, params: P = ()) raises -> ZouError:
    try:
        _ = db.execute(sql, params)
    except e:
        return e^
    raise Error("expected an error: ", sql)


def _prepare_error(mut db: Connection, sql: String) raises -> ZouError:
    try:
        _ = db.prepare(sql)
    except e:
        return e^
    raise Error("expected an error: ", sql)


def test_syntax_error_offset() raises:
    var db = open_db()
    for prepare in [False, True]:
        comptime sql = "SELECT 'é', :a::int, :a::int, FROM"
        var error = _prepare_error(db, sql) if prepare else _error(db, sql, (1,))
        match error:
            case .prepare(.sql_input(e)):
                # The offset refers to the SQL as written, not to what was sent.
                assert_equal(e.offset, String(sql).find("FROM").value())
                assert_equal(e.sql, sql)
            case _:
                raise Error("unexpected error: ", error)
        assert_true(error.code().value() == SqlState.SYNTAX_ERROR)
    match _error(db, "SELECT :a::int, oops", (1,)):
        case .prepare(.sql_input(e)):
            assert_equal(e.offset, 16)
            assert_true(e.error.code.value() == SqlState.UNDEFINED_COLUMN)
            assert_true(String(e).endswith(": oops"), String(e))
        case other:
            raise Error("unexpected error: ", other)


def test_constraint_violation_details() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INTEGER CONSTRAINT x_unique UNIQUE, y INTEGER NOT NULL)")
    _ = db.execute("INSERT INTO t VALUES (1, 1)")
    var error = _error(db, "INSERT INTO t VALUES ($1, 1)", [1])
    assert_true(error.code().value() == SqlState.UNIQUE_VIOLATION)
    var e = error.postgres_error().value().copy()
    assert_equal(e.constraint.value(), "x_unique")
    assert_equal(e.table.value(), "t")
    assert_equal(e.severity.value(), "ERROR")
    assert_true("(x)=(1)" in e.detail.value())
    assert_true(String(error).find("23505, unique_violation"), String(error))
    e = _error(db, "INSERT INTO t VALUES (2)").postgres_error().value().copy()
    assert_true(e.code.value() == SqlState.NOT_NULL_VIOLATION)
    assert_equal(e.column.value(), "y")


def test_error_groups() raises:
    var db = open_db()
    match _error(db, "SELECT $1::int", (1, 2)):
        case .bind(.parameter_count(e)):
            assert_equal(e.given, 2)
            assert_equal(e.expected, 1)
        case other:
            raise Error("unexpected error: ", other)
    match _prepare_error(db, "SELECT 1; SELECT 2"):
        case .prepare(.multiple_statements(_)):
            pass
        case other:
            raise Error("unexpected error: ", other)
    match _prepare_error(db, ""):
        case .prepare(.no_statement(_)):
            pass
        case other:
            raise Error("unexpected error: ", other)
    # An error without a position in the SQL is a plain Postgres error.
    match _error(db, "SELECT 1/$1::int", [0]):
        case .postgres(e):
            assert_true(e.code.value() == SqlState.DIVISION_BY_ZERO)
        case other:
            raise Error("unexpected error: ", other)


def test_nul_byte_in_sql() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1), (2)")
    # Without the check, only the part before the NUL would run and delete everything.
    with assert_raises(contains="NUL byte"):
        db.execute_batch("DELETE FROM t\0 WHERE x = 1")
    with assert_raises(contains="NUL byte"):
        _ = db.execute("DELETE FROM t\0 WHERE x = 1")
    with assert_raises(contains="NUL byte"):
        _ = db.prepare("DELETE FROM t\0 WHERE x = 1")
    assert_equal(db.one_column[Int]("SELECT count(*) FROM t"), 2)


def test_sqlstate() raises:
    var code = SqlState("23505")
    assert_true(code == SqlState.UNIQUE_VIOLATION)
    assert_equal(String(code), "23505")
    assert_equal(code.class_code(), "23")
    assert_equal(code.name().value(), "unique_violation")
    assert_equal(String(SqlState("P0001")), "P0001")
    assert_false(SqlState("55000").name())


def test_messages() raises:
    """Messages say what went wrong, without the names of the cases around it. `repr()` has those."""
    var db = open_db()

    def message(mut db: Connection, sql: String) raises -> Tuple[String, String]:
        try:
            _ = db.one_column[UInt8](sql)
        except e:
            return (String(e), repr(e))
        raise Error("expected an error: ", sql)

    var text, full = message(db, "SELECT nope")
    assert_equal(text, 'column "nope" does not exist at offset 7: nope')
    assert_true(full.startswith("ZouError.prepare(PrepareError.sql_input("), full)
    text = message(db, "SELECT 1/0")[0]
    assert_equal(text, "Postgres Error (22012, division_by_zero): division by zero")
    text, full = message(db, "SELECT 1 WHERE false")
    assert_equal(text, "the query returned no rows")
    assert_true("QueryReturnedNoRowsError" in full, full)
    text = message(db, "SELECT 'x'")[0]
    assert_equal(text, 'Column 0 ("?column?"): value is TEXT, expected INTEGER or NUMERIC')
    text, full = message(db, "SELECT 300 AS n")
    assert_equal(text, 'Column 0 ("n"): 300 is out of range for the requested type')
    assert_true("out_of_range" in full, full)
    text = message(db, " ")[0]
    assert_equal(text, "the SQL contains no statement")

    def fail(row: Row) raises -> Int:
        raise Error("my own")

    try:
        _ = db.one_row("SELECT 1", fail)
        raise Error("expected an error")
    except e:
        assert_equal(String(e), "my own")


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
