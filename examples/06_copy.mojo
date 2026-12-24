from zou.connection import Connection


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.execute_batch("CREATE TEMPORARY TABLE cities (name TEXT NOT NULL, population INT)")

    # All rows are loaded at the end of the block.
    with db.copy_in("COPY cities (name, population) FROM STDIN") as copy:
        copy.write_row(("Lisbon", 545796))
        copy.write_row(("Porto", 231800))
        copy.write_row(("Atlantis", None))
    print("Loaded", db.changes(), "rows")

    # If the server refuses a row, none are loaded.
    try:
        with db.copy_in("COPY cities (name, population) FROM STDIN") as copy:
            copy.write_row(("Braga", 193349))
            copy.write_row(("Faro", "unknown"))
    except e:
        print(e)
        if case .some(error) = e.postgres_error():
            print("Where:", error.context.or_else("?"))

    # Export as CSV...
    with db.copy_out("COPY cities TO STDOUT (FORMAT csv, HEADER)") as copy:
        for data in copy:
            print(String(from_utf8=Span(data)), end="")

    # ...or read the values.
    with db.copy_out("COPY (SELECT * FROM cities ORDER BY name) TO STDOUT") as copy:
        while True:
            var row = copy.read_row()
            if not row:
                break
            ref values = row.value()
            print(values[0].value(), "has", values[1].or_else("an unknown number of"), "people")
