from zou.connection import Connection
from zou.row import Row


@fieldwise_init
struct Reading(Copyable, Writable):
    var id: Int
    var value: Float64


def to_reading(row: Row) raises -> Reading:
    return Reading(id=row.get[Int]("id"), value=row.get[Float64]("value"))


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.execute_batch("""
    CREATE TEMPORARY TABLE readings (id INT PRIMARY KEY, value DOUBLE PRECISION NOT NULL);
    INSERT INTO readings SELECT g, sqrt(g) FROM generate_series(1, 100000) g;
    """)

    # Only one chunk of rows is in memory at a time, however many the query returns.
    var total = 0.0
    with db.stream("SELECT id, value FROM readings", to_reading) as readings:
        for reading in readings:
            total += reading.value
    print("Total:", total)

    # A query can fail after its first rows. The loop then stops, and the end of the block raises the error.
    var count = 0
    try:
        with db.stream("SELECT 1 / (500 - id) FROM readings ORDER BY id", chunk_size=50) as rows:
            for _ in rows:
                count += 1
    except e:
        print("Failed after", count, "rows:", e)

    # The connection can be used again after the block.
    print("Rows:", db.one_column[Int]("SELECT count(*) FROM readings"))
