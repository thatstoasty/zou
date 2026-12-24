from zou.connection import Connection


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.

    # Execute statements to create table and insert data.
    # Executed statements should not return any results, the function returns the number of affected rows.
    _ = db.execute("""
    CREATE TEMPORARY TABLE COMPANY(
        ID INT PRIMARY KEY,
        NAME TEXT NOT NULL,
        AGE INT NOT NULL,
        ADDRESS TEXT,
        SALARY DOUBLE PRECISION,
        IS_ACTIVE BOOLEAN NOT NULL
    );
    """)

    _ = db.execute("""
    INSERT INTO COMPANY (ID, NAME, AGE, ADDRESS, SALARY, IS_ACTIVE) VALUES
    (1, 'Bob', 30, null, 45000.0, False),
    (2, 'Alice', 30, '123 Main St', 50000.0, True);
    """)

    # Query is used to retrieve data, returning rows that can be iterated over.
    var stmt = db.prepare("SELECT * FROM COMPANY;")
    for row in stmt.query():
        # Rows are printable, but still require column level access or mapping to structs.
        print(row)

        # Accessing individual columns works as expected.
        print("Row ID:", row.get[Int](0))
        print("Name:", row.get[String](1))
        print("Age:", row.get[Int](2))
        print("Address:", row.get[Optional[String]](3))
        print("Salary:", row.get[Float64](4))
        print("Active:", row.get[Bool](5))
        print("---")

    # Postgres has no last insert row ID. Return generated values with RETURNING instead.
    var id = db.one_column[Int]("INSERT INTO COMPANY VALUES ($1, $2, 41, $3, $4, $5) RETURNING ID", (3, "Eve", None, 1.5, True))
    print("Inserted row:", id)

    # The connection is closed automatically when the object is destroyed, but we can close it explicitly.
    db^.close()
