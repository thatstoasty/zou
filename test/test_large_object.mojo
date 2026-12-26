from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from zou import SeekFrom


def test_read_write_seek() raises:
    var db = open_db()
    var tx = db.transaction()
    var oid = tx.create_large_object()
    with tx.open_large_object(oid) as file:
        file.write("hello world".as_bytes())
        assert_equal(file.tell(), 11)
        assert_equal(file.read(10), List[Byte]())
        assert_equal(file.seek(6), 6)
        assert_equal(file.read(5), List("world".as_bytes()))
        assert_equal(file.seek(-5, SeekFrom.end), 6)
        file.write("W".as_bytes())
        assert_equal(file.seek(-2, SeekFrom.current), 5)
        assert_equal(file.read(100), List(" World".as_bytes()))
        assert_equal(file.seek(0), 0)
        assert_equal(file.size(), 11)
        assert_equal(file.tell(), 0)
        file.truncate(2)
        assert_equal(file.size(), 2)
        # Beyond the end, the gap is filled with zeros. NUL bytes and backslashes are nothing special.
        _ = file.seek(4)
        var bytes: List[Byte] = [0, 92, 255]
        file.write(bytes)
        _ = file.seek(1)
        var expected: List[Byte] = [Byte(ord("e")), 0, 0, 0, 92, 255]
        assert_equal(file.read(6), expected)
        with assert_raises(contains="negative"):
            _ = file.read(-1)
    with tx.open_large_object(oid, read_only=True) as file:
        assert_equal(file.read(1), List("h".as_bytes()))
    tx.delete_large_object(oid)
    tx.commit()


def test_larger_than_a_piece() raises:
    var db = open_db()
    var tx = db.transaction()
    var oid = tx.create_large_object()
    comptime SIZE = (16 << 20) + 12345
    var bytes = List[Byte](length=SIZE, fill_with=lambda (i: Int) -> Byte: Byte(i % 251))
    with tx.open_large_object(oid) as file:
        file.write(bytes)
        assert_equal(file.size(), SIZE)
        _ = file.seek(0)
        assert_true(file.read(SIZE + 1) == bytes)
    _ = tx^  # Rolls back.


def test_errors() raises:
    var db = open_db()
    with db.transaction() as tx:
        with assert_raises(contains="does not exist"):
            _ = tx.open_large_object(1)
        tx.rollback()
    with db.transaction() as tx:
        var oid = tx.create_large_object()
        with assert_raises(contains="not opened for writing"):
            with tx.open_large_object(oid, read_only=True) as file:
                file.write("x".as_bytes())
        tx.rollback()
    with db.transaction() as tx:
        var file = tx.open_large_object(tx.create_large_object())
        file.close()
        with assert_raises(contains="has been closed"):
            _ = file.read(1)
        # Finding that out didn't involve the server, so the transaction is fine.
        assert_equal(tx.one_column[Int]("SELECT 1"), 1)
        tx.rollback()


def test_after_the_transaction() raises:
    var db = open_db()
    var conn = Pointer(to=db)
    var tx = conn[].transaction()
    var oid = tx.create_large_object()
    var file = Pointer(to=tx)[].open_large_object(oid)
    file.write("x".as_bytes())
    Pointer(to=tx)[].commit()
    with assert_raises(contains="has ended"):
        _ = file.read(1)
    # The descriptor now belongs to another object.
    var next = conn[].transaction()
    var other = Pointer(to=next)[].open_large_object(oid)
    assert_equal(other._descriptor, file._descriptor)
    with assert_raises(contains="has ended"):
        file.write("y".as_bytes())
    assert_equal(other.read(5), List("x".as_bytes()))
    Pointer(to=next)[].delete_large_object(oid)
    Pointer(to=next)[].commit()
    _ = tx^


def test_commit_inside_the_block() raises:
    var db = open_db()
    with db.transaction() as tx:
        with tx.open_large_object(tx.create_large_object()) as file:
            file.write("x".as_bytes())
            tx.rollback()


def test_savepoint() raises:
    var db = open_db()
    with db.transaction() as tx:
        var oid = tx.create_large_object()
        with tx.savepoint() as sp:
            var file = sp.open_large_object(oid)
            file.write("x".as_bytes())
            sp.rollback()
        # Dropping the object, which the rollback had closed, did no harm.
        with tx.open_large_object(oid) as file:
            assert_equal(file.size(), 0)
        tx.rollback()


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
