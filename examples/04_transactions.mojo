"""Transaction and Savepoint Examples.

This example demonstrates how to use transactions and savepoints in zou
for atomic database operations with rollback capabilities.
"""

from zou.connection import Connection
from zou.transaction import IsolationLevel


def print_account_balances(mut db: Connection) raises:
    """Helper function to print all account balances."""
    print("Current account balances:")
    var stmt = db.prepare("SELECT name, balance FROM accounts ORDER BY name")
    for row in stmt.query():
        print("  ", row.get[String](0), ":", row.get[Float64](1))


def example_basic_transaction() raises:
    """Demonstrates a transaction that commits when its block ends."""
    print("=== Basic Transaction Example ===")
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.
    db.execute_batch("""
        CREATE TEMPORARY TABLE accounts (name TEXT, balance DOUBLE PRECISION);
        INSERT INTO accounts VALUES ('Alice', 1000.0);
        INSERT INTO accounts VALUES ('Bob', 500.0);
    """)

    print("Before transaction:")
    print_account_balances(db)

    # Use a transaction to transfer money atomically
    with db.transaction() as tx:
        # Deduct from Alice
        _ = tx.execute(
            "UPDATE accounts SET balance = balance - $1 WHERE name = $2",
            (200.0, "Alice")
        )
        # Add to Bob
        _ = tx.execute(
            "UPDATE accounts SET balance = balance + $1 WHERE name = $2",
            (200.0, "Bob")
        )

    print("After committed transaction (transferred $200 from Alice to Bob):")
    print_account_balances(db)


def example_transaction_rollback() raises:
    """Demonstrates transaction rollback - changes are discarded."""
    print("=== Transaction Rollback Example ===")
    var db = Connection.open()
    db.execute_batch("""
        CREATE TEMPORARY TABLE accounts (name TEXT, balance DOUBLE PRECISION);
        INSERT INTO accounts VALUES ('Alice', 1000.0);
    """)

    print("Before transaction:")
    print_account_balances(db)

    # Without `rollback()`, the end of the block would commit.
    with db.transaction() as tx:
        _ = tx.execute(
            "UPDATE accounts SET balance = balance + $1 WHERE name = $2",
            (9999.0, "Alice")
        )
        print("Inside transaction (before rollback):")
        print_account_balances(tx.conn[])
        tx.rollback()

    print("After rolled back transaction (changes discarded):")
    print_account_balances(db)


def example_savepoints() raises:
    """Demonstrates nested savepoints for partial rollbacks."""
    print("=== Savepoints Example ===")
    var db = Connection.open()
    db.execute_batch("""
        CREATE TEMPORARY TABLE inventory (item TEXT, quantity INTEGER);
        INSERT INTO inventory VALUES ('Apples', 100);
    """)

    def print_inventory(mut conn: Connection) raises:
        var stmt = conn.prepare("SELECT item, quantity FROM inventory")
        for row in stmt.query():
            print("  ", row.get[String](0), ":", row.get[Int](1))

    print("Initial inventory:")
    print_inventory(db)

    with db.transaction() as tx:
        # First operation: Add oranges
        _ = tx.execute("INSERT INTO inventory VALUES ($1, $2)", ("Oranges", 50))
        print("\nAfter adding Oranges:")
        print_inventory(tx.conn[])

        # Savepoint for a risky operation
        with tx.savepoint() as sp:
            _ = sp.execute("UPDATE inventory SET quantity = $1 WHERE item = $2", (0, "Apples"))
            print("\nInside savepoint (set Apples to 0):")
            print_inventory(sp.conn[])
            # Oops! We don't want to zero out apples, rollback this savepoint
            sp.rollback()

            # Try again with a smaller reduction
            _ = sp.execute("UPDATE inventory SET quantity = quantity - $1 WHERE item = $2", (10, "Apples"))
            # The end of the block keeps what was done since the rollback

        print("\nAfter savepoint (Apples reduced by 10 instead of zeroed):")
        print_inventory(tx.conn[])

    print("\nFinal inventory after transaction:")
    print_inventory(db)


def example_nested_savepoints() raises:
    """Demonstrates deeply nested savepoints."""
    print("=== Nested Savepoints Example ===")
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE log (id SERIAL, level INTEGER, message TEXT)")

    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO log (level, message) VALUES ($1, $2)", (1, "Transaction started"))

        with tx.savepoint() as sp1:
            _ = sp1.conn[].execute("INSERT INTO log (level, message) VALUES ($1, $2)", (2, "Savepoint 1"))

            with sp1.savepoint() as sp2:
                _ = sp2.conn[].execute("INSERT INTO log (level, message) VALUES ($1, $2)", (3, "Savepoint 2"))

                with sp2.savepoint() as sp3:
                    _ = sp3.conn[].execute("INSERT INTO log (level, message) VALUES ($1, $2)", (4, "Savepoint 3 - will rollback"))
                    # Rollback sp3 only
                    sp3.rollback()
                    _ = sp3.conn[].execute("INSERT INTO log (level, message) VALUES ($1, $2)", (4, "Savepoint 3 - after rollback"))

    print("Log entries (notice level 4 'will rollback' is gone):")
    var stmt = db.prepare("SELECT level, message FROM log ORDER BY id")
    for row in stmt.query():
        print("  Level", row.get[Int](0), ":", row.get[String](1))


def example_isolation_levels() raises:
    """Demonstrates isolation levels and read-only transactions."""
    print("\n=== Isolation Levels Example ===")
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE data (value INTEGER)")

    with db.transaction(IsolationLevel.serializable) as tx:
        _ = tx.execute("INSERT INTO data VALUES ($1)", [1])
        print("Isolation level:", tx.one_column[String]("SHOW transaction_isolation"))

    with db.transaction(IsolationLevel.repeatable_read, read_only=True) as tx:
        print("Total sum:", tx.one_column[Int]("SELECT SUM(value) FROM data"))


def example_errors_and_with_blocks() raises:
    """Demonstrates how a transaction ends when its block raises, and without a block."""
    print("\n=== Errors Example ===")
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE items (name TEXT NOT NULL)")

    # A block that raises is rolled back, and the error carries on
    try:
        with db.transaction() as tx:
            _ = tx.execute("INSERT INTO items VALUES ($1)", ["rolled_back"])
            tx.execute_batch("INSERT INTO items VALUES (NULL)")
    except e:
        print("Rolled back:", e)

    # Without a `with` block, a transaction is rolled back when dropped unless it was committed
    var tx = db.transaction()
    _ = tx.execute("INSERT INTO items VALUES ($1)", ["dropped"])
    _ = tx^

    tx = db.transaction()
    _ = tx.execute("INSERT INTO items VALUES ($1)", ["committed"])
    tx.commit()

    print("Items in table (only 'committed' should appear):")
    var stmt = db.prepare("SELECT name FROM items")
    for row in stmt.query():
        print("  ", row.get[String](0))


def main() raises:
    example_basic_transaction()
    example_transaction_rollback()
    example_savepoints()
    example_nested_savepoints()
    example_isolation_levels()
    example_errors_and_with_blocks()
