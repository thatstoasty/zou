from zou import Connection, SeekFrom


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.execute_batch("CREATE TEMPORARY TABLE files (name TEXT, content OID)")

    with db.transaction() as tx:
        var oid = tx.create_large_object()
        _ = tx.execute("INSERT INTO files VALUES ($1, $2)", ("log.txt", oid))
        with tx.open_large_object(oid) as file:
            for i in range(1000):
                file.write(String(t"line {i}\n").as_bytes())
        tx.commit()

    with db.transaction() as tx:
        var oid = tx.one_column[UInt32]("SELECT content FROM files WHERE name = $1", ("log.txt",))
        with tx.open_large_object(oid, read_only=True) as file:
            print("Size:", file.size())
            # Read only the end.
            _ = file.seek(-18, SeekFrom.end)
            print(String(from_utf8=file.read(18)), end="")
        # Nothing else deletes it.
        tx.delete_large_object(oid)
        tx.commit()
