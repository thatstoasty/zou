from zou import Connection


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.listen("jobs")

    # Usually another program. The messages are sent when the transaction commits.
    var other = Connection.open()
    with other.transaction() as tx:
        tx.notify("jobs", "resize image 1")
        tx.notify("jobs", "resize image 2")
        tx.commit()

    var received = 0
    while received < 2:
        var messages = db.notifications(timeout=5.0)
        if len(messages) == 0:
            raise Error("no message within 5 seconds")
        for message in messages:
            print(message.channel, "->", message.payload)
            received += 1

    # Stop a query that takes too long. Usually from another thread.
    var handle = db.cancel_handle()
    try:
        with db.stream("SELECT generate_series(1, 2000000000)") as rows:
            print("First row:", rows.next().value().get[Int](0))
            handle.cancel()
    except e:
        print(e)
