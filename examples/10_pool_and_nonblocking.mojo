from zou import Connection, ConnectionPool, PendingQuery, wait_any


def main() raises:
    # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    var pool = ConnectionPool.open(size=3)

    # A connection goes back to the pool at the end of the block. Usually, several threads share the pool.
    with pool.connection() as db:
        print("Connected to", db.db_name())
    print("Idle connections:", pool.idle_count())

    # Three queries at once on one thread. The one that takes the least time is done first.
    var connections: List[Connection] = [pool.connection(), pool.connection(), pool.connection()]
    var queries = List[PendingQuery[origin_of(connections[0])]]()
    for i in range(3):
        queries.append(connections[i].start_query("SELECT $1::int, pg_sleep(0.3 - 0.1 * $1)", (i,)))
    while case .some(i) = wait_any(queries):
        var result = queries.pop(i).result()
        print("Done: query", result.rows.next().value().get[Int](0))

    # Do something else while waiting.
    var query = connections[0].start_query("SELECT count(*) FROM generate_series(1, 3000000)")
    var turns = 0
    while not query.wait(timeout=0.01):
        turns += 1
    var result = query^.result()
    print("Counted", result.rows.next().value().get[Int](0), "rows; did something else meanwhile:", turns > 0)
