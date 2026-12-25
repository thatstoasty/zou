from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import Dict, List, Optional, String, Uuid


comptime TEXT = "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"


def test_round_trip() raises:
    var db = open_db()
    for text in [TEXT, "00000000-0000-0000-0000-000000000000", "ffffffff-ffff-ffff-ffff-ffffffffffff"]:
        var uuid = Uuid.parse(text)
        assert_equal(String(uuid), text)
        assert_equal(db.one_column[Uuid]("SELECT $1::uuid", (uuid,)), uuid)
        assert_equal(db.one_column[String]("SELECT $1::uuid", (uuid,)), text)
    assert_equal(Uuid.parse(TEXT).value, 0xA0EEBC999C0B4EF8BB6D6BB9BD380A11)
    assert_equal(Uuid.parse(String(TEXT).upper()), Uuid.parse(TEXT))


def test_null_and_arrays() raises:
    var db = open_db()
    assert_true(not db.one_column[Optional[Uuid]]("SELECT NULL::uuid"))
    var uuids: List[Uuid] = [Uuid.parse(TEXT), Uuid(value=1)]
    assert_equal(db.one_column[List[Uuid]]("SELECT $1::uuid[]", (uuids.copy(),)), uuids)
    with assert_raises(contains="value is NULL, expected UUID"):
        _ = db.one_column[Uuid]("SELECT NULL::uuid")
    with assert_raises(contains="value is INTEGER, expected UUID"):
        _ = db.one_column[Uuid]("SELECT 1")


def test_sorts_like_postgres() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (id UUID); INSERT INTO t SELECT gen_random_uuid() FROM generate_series(1, 50)")
    var previous = Uuid(value=0)
    var stmt = db.prepare("SELECT id FROM t ORDER BY id")
    for row in stmt.query():
        var id = row.get[Uuid](0)
        assert_true(previous < id)
        previous = id


def test_as_key() raises:
    var names = Dict[Uuid, String]()
    names[Uuid.parse(TEXT)] = "a"
    assert_equal(names[Uuid.parse(TEXT)], "a")


def test_malformed() raises:
    for text in [
        "",
        "a0eebc99",
        "a0eebc999c0b4ef8bb6d6bb9bd380a11",
        "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a1",
        "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a111",
        "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a1g",
        "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a1@",
        "a0eebc99-9c0b-4ef8-bb6d06bb9bd380a11",
        "a0eebc99-9c0b-4ef8-bb6d-6bb9-d380a11",
    ]:
        with assert_raises(contains="is not a UUID"):
            _ = Uuid.parse(text)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
