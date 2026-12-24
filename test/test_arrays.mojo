from db import open_db
from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import DataType, Int, List, Optional, Row, String


struct Tagged(Copyable, Defaultable):
    var id: Int
    var tags: List[String]

    def __init__(out self):
        self.id = 0
        self.tags = List[String]()


def test_numbers() raises:
    var db = open_db()
    var ints: List[Int] = [3, -1, Int.max]
    assert_equal(db.one_column[List[Int]]("SELECT $1::bigint[]", (ints.copy(),)), ints)
    assert_equal(db.one_column[List[Int32]]("SELECT '{1,2}'::smallint[]"), [1, 2])
    assert_equal(db.one_column[String]("SELECT $1::int[]", ([1, 2, 3],)), "{1,2,3}")
    var floats: List[Float64] = [0.1, -1e300]
    assert_equal(db.one_column[List[Float64]]("SELECT $1::float8[]", (floats.copy(),)), floats)
    var special: List[Float64] = [Float64("inf"), Float64("nan")]
    assert_equal(db.one_column[String]("SELECT $1::float8[]", (special^,)), "{Infinity,NaN}")
    assert_equal(db.one_column[List[Bool]]("SELECT $1::bool[]", ([True, False],)), [True, False])
    assert_equal(db.one_column[List[String]]("SELECT '{1.50,NaN}'::numeric[]"), ["1.50", "NaN"])
    var big: List[UInt64] = [UInt64.max]
    assert_equal(db.one_column[List[UInt64]]("SELECT $1::numeric[]", (big.copy(),)), big)


def test_any() raises:
    var db = open_db()
    comptime sql = "SELECT count(*) FROM generate_series(1, 10) g WHERE g = ANY($1)"
    assert_equal(db.one_column[Int](sql, ([2, 3, 99],)), 2)
    var ids: List[Int] = [5]
    assert_equal(db.one_column[Int](sql, (ids.copy(),)), 1)
    # One parameter that is a list, in a list of parameters.
    assert_equal(db.one_column[Int](sql, [ids^]), 1)
    assert_equal(db.one_column[Int](sql, (List[Int](),)), 0)


def test_text() raises:
    var db = open_db()
    var words: List[String] = [
        "a", "", "NULL", "null", "a b", " ", "a,b", "{x}", '"', "\\", "é\n\t", "[1:2]={}", '\\"', "'",
    ]
    var sent = db.one_column[List[String]]("SELECT $1::text[]", (words.copy(),))
    assert_equal(sent, words)
    # The server sees the same elements.
    for i in range(len(words)):
        assert_equal(db.one_column[String]("SELECT ($1::text[])[$2]", (words.copy(), i + 1)), words[i])
    assert_equal(db.one_column[List[String]]("SELECT ARRAY['a', 'b']::varchar(5)[]"), ["a", "b"])
    var nul: List[String] = ["a\0b"]
    with assert_raises(contains="nul_byte"):
        _ = db.one_column[String]("SELECT $1::text[]", (nul^,))


def test_nulls_and_empty() raises:
    var db = open_db()
    var values: List[Optional[Int]] = [1, None, 3]
    var read = db.one_column[List[Optional[Int]]]("SELECT $1::int[]", (values^,))
    assert_equal(len(read), 3)
    assert_false(read[1])
    assert_equal(read[2].value(), 3)
    with assert_raises(contains="value is NULL"):
        _ = db.one_column[List[Int]]("SELECT '{1,NULL}'::int[]")
    var texts = db.one_column[List[Optional[String]]]("SELECT ARRAY['NULL', NULL]")
    assert_equal(texts[0].value(), "NULL")
    assert_false(texts[1])
    assert_equal(len(db.one_column[List[Int]]("SELECT '{}'::int[]")), 0)
    assert_false(db.one_column[Optional[List[Int]]]("SELECT NULL::int[]"))
    with assert_raises(contains="expected ARRAY"):
        _ = db.one_column[List[Int]]("SELECT NULL::int[]")


def test_nested_and_bounds() raises:
    var db = open_db()
    var matrix: List[List[Int]] = [[1, 2], [3, 4], [5, 6]]
    var read = db.one_column[List[List[Int]]]("SELECT $1::int[]", (matrix.copy(),))
    assert_equal(len(read), 3)
    assert_equal(read[2], [5, 6])
    var texts: List[List[String]] = [["}", '"'], ["{", "\\"]]
    var back = db.one_column[List[List[String]]]("SELECT $1::text[]", (texts.copy(),))
    assert_equal(back[0], texts[0])
    assert_equal(back[1], texts[1])
    assert_equal(db.one_column[List[Int]]("SELECT '[0:2]={1,2,3}'::int[]"), [1, 2, 3])
    assert_equal(db.one_column[List[List[Int]]]("SELECT '[0:0][-1:0]={{1,2}}'::int[]")[0], [1, 2])
    with assert_raises(contains="value is ARRAY, expected INTEGER"):
        _ = db.one_column[List[Int]]("SELECT '{{1}}'::int[]")
    with assert_raises(contains="value is INTEGER, expected ARRAY"):
        _ = db.one_column[List[List[Int]]]("SELECT '{1}'::int[]")


def test_bytes() raises:
    var db = open_db()
    # A list of bytes is still a `bytea`, not an array.
    var bytes: List[Byte] = [0, 255, 92]
    assert_equal(db.one_column[List[Byte]]("SELECT $1::bytea", (bytes.copy(),)), bytes)
    var several: List[List[Byte]] = [bytes.copy(), []]
    for format in ["hex", "escape"]:
        db.execute_batch("SET bytea_output = ", format)
        var read = db.one_column[List[List[Byte]]]("SELECT $1::bytea[]", (several.copy(),))
        assert_equal(len(read), 2)
        assert_equal(read[0], bytes)
        assert_equal(len(read[1]), 0)


def test_columns_and_structs() raises:
    var db = open_db()
    db.execute_batch("CREATE TABLE t (id INT, tags TEXT[])")
    var tags: List[String] = ["x", "y z"]
    _ = db.execute("INSERT INTO t VALUES ($1, $2)", (1, tags.copy()))
    with db.copy_in("COPY t FROM STDIN") as copy:
        copy.write_row((2, tags.copy()))
    var stmt = db.prepare("SELECT id, tags FROM t ORDER BY id")
    assert_true(stmt.column_type(1) == DataType.array)
    var rows = stmt.query[Tagged]()
    for row in rows.collect():
        assert_equal(row.tags, tags)
    # As text, arrays read as before.
    assert_equal(db.one_column[String]("SELECT tags FROM t LIMIT 1"), '{x,"y z"}')


def test_other_types() raises:
    var db = open_db()
    assert_equal(db.one_column[List[String]]("SELECT ARRAY['2024-01-02'::date]"), ["2024-01-02"])
    # The OIDs of types made in the database aren't known, so cast their arrays.
    db.execute_batch("CREATE TYPE pg_temp.mood AS ENUM ('sad', 'ok')")
    with assert_raises(contains="value is TEXT, expected ARRAY"):
        _ = db.one_column[List[String]]("SELECT '{sad,ok}'::pg_temp.mood[]")
    assert_equal(db.one_column[List[String]]("SELECT '{sad,ok}'::pg_temp.mood[]::text[]"), ["sad", "ok"])


def test_oids() raises:
    var db = open_db()

    def check(row: Row) raises -> Bool:
        var array = row.get[UInt32](1)
        var element = DataType.of_elements(array)
        assert_true(element, row.get[String](0))
        assert_true(element.value() == DataType.from_oid(row.get[UInt32](2)), row.get[String](0))
        return True

    var stmt = db.prepare(
        "SELECT typname::text, typarray, oid FROM pg_type WHERE typname IN ('bool', 'bytea', 'char', 'name', 'int2',"
        " 'int4', 'text', 'bpchar', 'varchar', 'int8', 'float4', 'float8', 'oid', 'inet', 'cidr', 'xml', 'json',"
        " 'timestamp', 'date', 'time', 'timestamptz', 'interval', 'numeric', 'timetz', 'uuid', 'jsonb')"
        " AND typnamespace = 'pg_catalog'::regnamespace"
    )
    assert_equal(len(stmt.query(check).collect()), 26)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
