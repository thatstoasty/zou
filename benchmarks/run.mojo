"""Measures how long zou takes, against a server on the same machine.

Run with `pixi run benchmarks`. Every time includes the server's. To judge zou itself, compare benchmarks that differ in
one respect: `round_trip` is the least any statement takes, and the server does the same for `rows_buffered` as for
`rows_as_struct`.
"""
from std.benchmark import Bench, BenchConfig, Bencher, BenchId

from zou import Connection, Row


comptime ConnectionPointer = Pointer[Connection, MutUntrackedOrigin]
comptime ROWS = "SELECT id, name, value FROM bench"
comptime INSERT = "INSERT INTO target VALUES ($1, $2, $3)"


struct BenchRow(Defaultable, Movable):
    var id: Int
    var name: String
    var value: Float64

    def __init__(out self):
        self.id = 0
        self.name = String()
        self.value = 0


def _to_bench_row(row: Row) raises -> BenchRow:
    var result = BenchRow()
    result.id = row.get[Int](0)
    result.name = row.get[String](1)
    result.value = row.get[Float64](2)
    return result^


# ===----------------------------------------------------------------------=== #
# Statements
# ===----------------------------------------------------------------------=== #


def bench_connect(mut b: Bencher, db: ConnectionPointer) raises:
    """Open and close a connection."""

    def do() raises:
        _ = Connection.open()

    b.iter(do)


def bench_round_trip(mut b: Bencher, db: ConnectionPointer) raises:
    """The simplest statement."""

    def do() raises {imm db}:
        db[].execute_batch("SELECT 1")

    b.iter(do)


def bench_one_column(mut b: Bencher, db: ConnectionPointer) raises:
    """A one-shot statement with a parameter."""

    def do() raises {imm db}:
        _ = db[].one_column[Int]("SELECT $1::int", (1,))

    b.iter(do)


def bench_prepare(mut b: Bencher, db: ConnectionPointer) raises:
    """The same, prepared each time: four round trips, with the one that closes it."""

    def do() raises {imm db}:
        var stmt = db[].prepare("SELECT $1::int")
        _ = stmt.one_column[Int]((1,))

    b.iter(do)


def bench_prepare_cached(mut b: Bencher, db: ConnectionPointer) raises:
    """The same, prepared once."""

    def do() raises {imm db}:
        var stmt = db[].prepare_cached("SELECT $1::int")
        _ = stmt.one_column[Int]((1,))

    b.iter(do)


# ===----------------------------------------------------------------------=== #
# Reading 10,000 rows
# ===----------------------------------------------------------------------=== #


def bench_rows_buffered(mut b: Bencher, db: ConnectionPointer) raises:
    """`query()`, with binary results."""

    def do() raises {imm db}:
        var stmt = db[].prepare_cached(ROWS)
        for row in stmt.query():
            _ = row.get[Int](0)
            _ = row.get[String](1)
            _ = row.get[Float64](2)

    b.iter(do)


def bench_rows_streamed(mut b: Bencher, db: ConnectionPointer) raises:
    """`stream()`, with binary results."""

    def do() raises {imm db}:
        var stmt = db[].prepare_cached(ROWS)
        with stmt.stream() as rows:
            for row in rows:
                _ = row.get[Int](0)
                _ = row.get[String](1)
                _ = row.get[Float64](2)

    b.iter(do)


def bench_rows_streamed_as_text(mut b: Bencher, db: ConnectionPointer) raises:
    """`stream()` without preparing, so with text results."""

    def do() raises {imm db}:
        with db[].stream(ROWS) as rows:
            for row in rows:
                _ = row.get[Int](0)
                _ = row.get[String](1)
                _ = row.get[Float64](2)

    b.iter(do)


def bench_rows_mapped(mut b: Bencher, db: ConnectionPointer) raises:
    """`query()` with a function that makes structs."""

    def do() raises {imm db}:
        var stmt = db[].prepare_cached(ROWS)
        for _ in stmt.query(_to_bench_row):
            pass

    b.iter(do)


def bench_rows_as_struct(mut b: Bencher, db: ConnectionPointer) raises:
    """`query[T]()`, which makes structs by reflection."""

    def do() raises {imm db}:
        var stmt = db[].prepare_cached(ROWS)
        for _ in stmt.query[BenchRow]():
            pass

    b.iter(do)


def _read_blobs(db: ConnectionPointer, *, prepared: Bool) raises:
    db[].set_prepared_statements_enabled(prepared)
    var stmt = db[].prepare_cached("SELECT data FROM blobs")
    for row in stmt.query():
        _ = row.get[List[Byte]](0)


def bench_bytea_binary(mut b: Bencher, db: ConnectionPointer) raises:
    """1,000 values of 1 kB, in binary."""

    def do() raises {imm db}:
        _read_blobs(db, prepared=True)

    b.iter(do)


def bench_bytea_text(mut b: Bencher, db: ConnectionPointer) raises:
    """The same as text, i.e. hex."""

    def do() raises {imm db}:
        _read_blobs(db, prepared=False)

    b.iter(do)
    db[].set_prepared_statements_enabled(True)


# ===----------------------------------------------------------------------=== #
# Inserting 1,000 rows in a transaction
# ===----------------------------------------------------------------------=== #


def bench_insert_prepared(mut b: Bencher, db: ConnectionPointer) raises:
    """One round trip per row."""

    def do() raises {imm db}:
        var tx = db[].transaction()
        var stmt = tx.prepare(INSERT)
        for i in range(1000):
            _ = stmt.execute((i, "some name", 0.5))

    b.iter(do)


def bench_insert_pipeline(mut b: Bencher, db: ConnectionPointer) raises:
    """Without waiting for each reply."""

    def do() raises {imm db}:
        var tx = db[].transaction()
        with tx.pipeline() as p:
            for i in range(1000):
                _ = p.execute(INSERT, (i, "some name", 0.5))

    b.iter(do)


def bench_insert_copy(mut b: Bencher, db: ConnectionPointer) raises:
    """With `COPY`."""

    def do() raises {imm db}:
        var tx = db[].transaction()
        with tx.copy_in("COPY target FROM STDIN") as copy:
            for i in range(1000):
                copy.write_row((i, "some name", 0.5))

    b.iter(do)


def main() raises:
    var db = Connection.open()
    db.execute_batch(
        "CREATE TEMP TABLE bench AS SELECT g AS id, 'name ' || g AS name, g / 7.0::float8 AS value",
        " FROM generate_series(1, 10000) g;",
        "CREATE TEMP TABLE blobs AS SELECT decode(repeat(md5(g::text), 64), 'hex') AS data",
        " FROM generate_series(1, 1000) g;",
        "CREATE TEMP TABLE target (id INT, name TEXT, value FLOAT8);",
        "ANALYZE",
    )
    # Benchmarks get their input read-only, so they receive a pointer to use the connection through.
    var pointer = Pointer(to=db).unsafe_origin_cast[MutUntrackedOrigin]()

    var bench = Bench(BenchConfig(max_runtime_secs=0.5))

    def run[F: def(mut Bencher, ConnectionPointer) raises -> None](func: F, name: String) raises {mut bench, imm pointer}:
        bench.bench_with_input(func, BenchId(name), pointer)

    run(bench_connect, "connect")
    run(bench_round_trip, "round_trip")
    run(bench_one_column, "one_column")
    run(bench_prepare, "prepare")
    run(bench_prepare_cached, "prepare_cached")
    run(bench_rows_buffered, "rows_buffered")
    run(bench_rows_streamed, "rows_streamed")
    run(bench_rows_streamed_as_text, "rows_streamed_as_text")
    run(bench_rows_mapped, "rows_mapped")
    run(bench_rows_as_struct, "rows_as_struct")
    run(bench_bytea_binary, "bytea_binary")
    run(bench_bytea_text, "bytea_text")
    run(bench_insert_prepared, "insert_prepared")
    run(bench_insert_pipeline, "insert_pipeline")
    run(bench_insert_copy, "insert_copy")
    bench.dump_report()
    _ = db^  # `pointer` is untracked.
