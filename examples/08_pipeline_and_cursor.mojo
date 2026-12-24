from zou import Connection, Row


def _id(row: Row) raises -> Int:
    return row.get[Int](0)


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.execute_batch("CREATE TEMPORARY TABLE jobs (id INT PRIMARY KEY, done BOOL DEFAULT false)")

    # Send all statements without waiting for each reply.
    with db.pipeline() as p:
        for i in range(1000):
            _ = p.execute("INSERT INTO jobs (id) VALUES ($1)", (i,))
    print("Inserted", db.changes(), "jobs")

    # If one fails, all of them are undone.
    var p = db.pipeline()
    _ = p.execute("INSERT INTO jobs (id) VALUES (1000)")
    _ = p.execute("INSERT INTO jobs (id) VALUES (1)")
    try:
        p.finish()
    except e:
        print("Statement", p.failed_statement().value(), "failed:", e)
    _ = p^
    print(db.one_column[Int]("SELECT count(*) FROM jobs"), "jobs")

    # Update rows while going through them, a batch at a time. The ids are sent as an array.
    with db.transaction() as tx:
        with tx.cursor("SELECT id FROM jobs ORDER BY id") as cursor:
            while True:
                var ids = cursor.fetch(300).map(_id).collect()
                if len(ids) == 0:
                    break
                print("Updated", tx.execute("UPDATE jobs SET done = true WHERE id = ANY($1)", (ids^,)))
        tx.commit()

    var first = db.one_column[List[Int]]("SELECT array_agg(id ORDER BY id) FROM jobs WHERE done AND id < $1", (5,))
    print(first)
