from zou.connection import Connection


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.

    # Execute batch can be used to execute multiple statements at once.
    # Postgres runs them as a single transaction: if one fails, none of them take effect.
    db.execute_batch("""
    CREATE TEMPORARY TABLE COMPANY(
        ID INT PRIMARY KEY,
        NAME TEXT NOT NULL,
        AGE INT NOT NULL,
        ADDRESS TEXT,
        SALARY DOUBLE PRECISION,
        IS_ACTIVE BOOLEAN NOT NULL
    );
    INSERT INTO COMPANY (ID, NAME, AGE, ADDRESS, SALARY, IS_ACTIVE) VALUES
    (1, 'Bob', 30, '123 Main St', 45000.0, False),
    (2, 'Alice', 30, '123 Main St', 50000.0, True);
    """)

    var stmt = db.prepare("SELECT * FROM COMPANY;")
    for row in stmt.query():
        print("Row ID:", row.get[Int](0))
        print("Name:", row.get[String](1))
        print("Age:", row.get[Int](2))
        print("Salary:", row.get[Float64](4))
        print("Active:", row.get[Bool](5))
        print("---")
