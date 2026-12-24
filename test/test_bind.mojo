from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises
from zou.bind import BindIndex  # Brings the BindIndex extensions (`.bind_idx()`) for Int and String into scope.


def test_bind_index() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT :id::int, :name::text")
    assert_equal(Int(2).bind_idx(stmt), UInt(2))
    assert_equal(String(":id").bind_idx(stmt), UInt(1))
    assert_equal(StringSpan(":name").bind_idx(stmt), UInt(2))
    with assert_raises(contains="invalid parameter name"):
        _ = String(":nonexistent").bind_idx(stmt)
    with assert_raises(contains="invalid parameter name"):
        _ = StringSpan("id").bind_idx(stmt)


def test_index_out_of_range() raises:
    var db = open_db()
    var stmt = db.prepare("SELECT $1::int")
    with assert_raises(contains="index 0 is out of range"):
        _ = stmt.query({0: 1})
    with assert_raises(contains="index 2 is out of range"):
        _ = stmt.query({2: 1})
    with assert_raises(contains="out of range"):
        _ = stmt.query({-1: 1})


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
