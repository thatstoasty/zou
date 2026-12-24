from zou.connection import Connection
from zou.row import Row


@fieldwise_init
struct Employee(Defaultable, Writable):
    var id: Int
    var name: String
    var age: Int8
    var address: String
    var salary: Float64
    var is_active: Bool

    def __init__(out self):
        self.id = 0
        self.name = ""
        self.age = 0
        self.address = ""
        self.salary = 0
        self.is_active = False


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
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

    def transform_row(row: Row) raises -> Employee:
        return Employee(
            id=row.get[Int](0),
            name=row.get[String](1),
            age=row.get[Int8](2),
            address=row.get[String](3),
            salary=row.get[Float64](4),
            is_active=row.get[Bool](5)
        )

    # one_row returns a single row transformed into an Employee struct.
    print("Employee:", db.one_row("SELECT * FROM COMPANY LIMIT 1;", transform_row))

    # query returns an iterator which transforms rows into Employee structs.
    var stmt = db.prepare("SELECT * FROM COMPANY;")
    print("\nAll employees mapped by transform function:")
    for row in stmt.query(transform_row):
        print(row)

    # Alternatively, we can call `.map` on the Rows iterator returned by `query`.
    # This will return a `MappedRows` iterator which applies the transform function on each row.
    for row in stmt.query().map(transform_row):
        print(row)

    # Finally, we can use `as_type` to directly map rows to Employee structs.
    print("\nAll employees mapped by type:")
    for employee in stmt.query[Employee]():
        print(employee)

    # Same as with `query`, we can also call `as_type` on the `Rows` iterator returned by `query`.
    for employee in stmt.query().as_type[Employee]():
        print(employee)
