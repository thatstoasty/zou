# zou

`zou` is a Mojo wrapper around libpq, the PostgreSQL C client library, providing a safe and ergonomic interface to Postgres databases. Its API follows [`slight`](https://github.com/thatstoasty/slight), the SQLite equivalent, so code moves between the two with few changes: see [Porting from slight](#porting-from-slight).

![Mojo Version](https://img.shields.io/badge/Mojo%F0%9F%94%A5-1.3.0-orange)
![Build Status](https://github.com/thatstoasty/zou/actions/workflows/build.yml/badge.svg)
![Test Status](https://github.com/thatstoasty/zou/actions/workflows/test.yml/badge.svg)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

## Features

- **Prepared Statements**: Prepare SQL once, execute it many times, with an optional statement cache
- **Parameter Binding**: Positional (`$1`, `?1`) and named (`:name`) parameters, or psycopg's `%s` and `%(name)s`
- **Type-Safe Queries**: Retrieve data with type-checked column access
- **Row Mapping**: Transform rows into your own structs, with a function or by reflection
- **Streaming**: Read results larger than memory, a chunk of rows at a time
- **COPY**: Load and export rows in bulk
- **Pipelines**: Send many statements without waiting for each reply
- **Server-Side Cursors**: Fetch rows in batches while running other statements
- **Arrays**: `List` as a parameter, e.g. for `= ANY($1)`, and as a column
- **Dates, Times, Intervals and UUIDs**: Types that hold every value Postgres does
- **LISTEN / NOTIFY**: Exchange messages between connections
- **Cancellation**: Stop a running statement
- **Connection Pool**: Share connections between threads
- **Nonblocking Queries**: Wait for many connections on one thread
- **Large Objects**: Read and write parts of files kept in the database
- **Transactions**: Isolation levels, read-only and deferrable transactions
- **Savepoints**: Nested savepoints for fine-grained rollback control
- **Notices**: Handle the server's notices and warnings
- **Functions for Any Client**: Write a function once for connections, transactions and savepoints
- **Structured Errors**: SQLSTATE codes, constraint names, and the offset of a mistake in your SQL

What is planned but not there yet, such as JSON types, is in [FUTURE.md](FUTURE.md).

## Adding the `zou` package to your project

First, enable the `pixi-build` preview by adding this to the `workspace` section of your `pixi.toml` file.

```toml
preview = ["pixi-build"]
```

Then add the channels the package and its build backend come from:

```bash
pixi workspace channel add "https://prefix.dev/pixi-build-backends"
pixi workspace channel add "https://forge.mojolang.org"
pixi workspace channel add "https://conda.modular.com/max"
pixi workspace channel add "https://conda.anaconda.org/conda-forge"
```

### Building it from source: Git

```bash
pixi add zou --git "https://github.com/thatstoasty/zou.git" --branch main
```

### Building it from source: Local

```bash
# Clone the repository to your local machine
git clone https://github.com/thatstoasty/zou.git

# Add the package to your project from the local path
pixi add zou --path ./path/to/zou
```

## Configuring the libpq Path

`zou` loads the libpq shared library at runtime. It needs version 17 or newer, which works with older servers too. The library is resolved in this order:

1. **Compilation argument**: `mojo -D LIBPQ_PATH=/usr/lib/x86_64-linux-gnu/libpq.so.5 -I . my_app.mojo`
2. **Environment variable**: `export LIBPQ_PATH=/opt/homebrew/opt/libpq/lib/libpq.dylib`
3. **Default path**: `$CONDA_PREFIX/lib/libpq.dylib` or `.so`, which `pixi run` sets up for you

### Linking libpq Statically

With `-D LIBPQ_STATIC`, libpq becomes part of your program, which then doesn't need it installed. This takes `mojo build`, as `mojo run` can't link archives:

```bash
LIB=$CONDA_PREFIX/lib
mojo build -D LIBPQ_STATIC my_app.mojo \
    -Xlinker $LIB/libpq.a -Xlinker $LIB/libpgcommon_shlib.a -Xlinker $LIB/libpgport_shlib.a \
    -Xlinker -L$LIB -Xlinker -lssl -Xlinker -lcrypto -Xlinker -lgssapi_krb5 -Xlinker -lldap
```

The archives from conda-forge still need the shared libraries of OpenSSL, Kerberos and LDAP. To do without those too, build libpq yourself without support for them, and leave out the last line.

## Quick Start

The examples use temporary tables, so you can run them against any database.

### Opening a Connection

```mojo
from zou import Connection

def main() raises:
    # Settings come from PGHOST, PGPORT, PGUSER, PGPASSWORD, PGDATABASE, ..., or libpq's defaults.
    var db = Connection.open()

    # Or give them as a URI, or as keywords and values.
    var by_uri = Connection.open("postgresql://localhost:5432/postgres?connect_timeout=5")
    var by_keyword = Connection.open("host=localhost dbname=postgres")
```

Don't put a connection string together from values that may contain spaces or quotes. `Config` quotes them, and printing it hides passwords:

```mojo
from zou import Config, Connection

def main() raises:
    var config = Config(dbname="postgres", application_name="it's mine", connect_timeout=5)
    config.set("keepalives_idle", "30")  # Any other setting of libpq.
    var db = Connection.open(config)
    print(db.one_column[String]("SELECT current_setting('application_name')"))  # it's mine
```

`Connection.start_open()`, `ConnectionPool.open()` and `ping()` take one too.

A connection closes itself after its last use; `db^.close()` closes it at a point you choose. To keep passwords out of your source, use `PGPASSWORD` or a [password file](https://www.postgresql.org/docs/current/libpq-pgpass.html).

### Creating Tables and Inserting Data

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()

    # Execute a single statement
    _ = db.execute("""
        CREATE TEMPORARY TABLE users (
            id SERIAL PRIMARY KEY,
            name TEXT NOT NULL,
            email TEXT UNIQUE
        )
    """)

    # Execute multiple statements at once. If one fails, none of them take effect.
    db.execute_batch("""
        INSERT INTO users (name, email) VALUES ('Alice', 'alice@example.com');
        INSERT INTO users (name, email) VALUES ('Bob', 'bob@example.com');
    """)
```

### Querying Data

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("""
        CREATE TEMPORARY TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
        INSERT INTO users VALUES (1, 'Alice', 30), (2, 'Bob', 25);
    """)

    var stmt = db.prepare("SELECT * FROM users ORDER BY id")
    for row in stmt.query():
        print("ID:", row.get[Int](0))
        print("Name:", row.get[String]("name"))
        print("Age:", row.get[Int](2))
```

For SQL that runs once, skip `prepare()`. That also saves a round trip:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    for row in db.query("SELECT n, n * n AS square FROM generate_series(1, $1) n", [3]):
        print(row.get[Int]("n"), row.get[Int]("square"))

    # Exactly one row, or an error.
    var row = db.one_row("SELECT 1 AS id, 'Alice' AS name")
    print(row.get[Int]("id"), row.get[String]("name"))

    # The first row, or None.
    if not db.maybe_one_row("SELECT 1 WHERE false"):
        print("no such row")
```

`query()` fetches every row into memory. Rows stay valid for as long as you keep them, even after the statement or connection is gone, and you can run other statements while iterating. For results too large for that, see [Streaming Large Results](#streaming-large-results).

### Using Parameters

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE users (id SERIAL PRIMARY KEY, name TEXT, age INTEGER)")

    # Positional parameters
    _ = db.execute("INSERT INTO users (name) VALUES ($1)", ["Alice"])

    # A tuple can mix types, and `None` is NULL
    _ = db.execute("INSERT INTO users (name, age) VALUES ($1, $2)", ("Bob", 25))
    _ = db.execute("INSERT INTO users (name, age) VALUES ($1, $2)", ("Carol", None))

    # Named parameters with a dictionary
    _ = db.execute("INSERT INTO users (name) VALUES (:name)", {":name": "Dave"})

    # Get generated values with RETURNING
    var id = db.one_column[Int]("INSERT INTO users (name) VALUES ($1) RETURNING id", ["Eve"])
    print("Inserted user", id)
```

| Written | Meaning |
|---|---|
| `$1`, `$2` | Postgres's own placeholders |
| `?1`, `?2` | The same, as in SQLite |
| `:name` | A named parameter. The name includes the colon: `{":name": ...}` |

A bare `?` is not a placeholder, because Postgres uses it as an operator (`jsonb ? 'key'`). Placeholders inside string literals, quoted identifiers and comments are left alone, and so are `::` casts and array slices.

The server works out each parameter's type from its context. Where there is none, it assumes `text`; add a cast to choose another type: `SELECT $1::int`.

#### Placeholders from psycopg

SQL written for psycopg can keep its placeholders. Turn them on for a connection:

```mojo
from zou import Connection, PlaceholderStyle

def main() raises:
    var db = Connection.open()
    db.set_placeholder_style(PlaceholderStyle.pyformat)
    print(db.one_column[Int]("SELECT %s::int + %s::int", (1, 2)))
    print(db.one_column[Int]("SELECT %(n)s::int %% 3", {"n": 5}))
```

- The key of `%(n)s` is `"n"`, whereas that of `:n` is `":n"`.
- In a statement with placeholders, write a literal `%` as `%%`, also inside string literals. In any other statement `%` is an ordinary character.
- Unlike in psycopg, a `%s` inside a string literal is not a placeholder. That includes `'%s'` written with quotes by mistake.
- `:name` and `?1` are not placeholders in this style, and `%s`, `%(name)s` and `$1` can't be mixed in one statement.
- `execute_batch()` takes no parameters, so it sends its SQL as it is.

### Transforming Rows

```mojo
from zou import Connection, Row

@fieldwise_init
struct User(Copyable, Writable):
    var id: Int
    var name: String

def main() raises:
    var db = Connection.open()
    db.execute_batch("""
        CREATE TEMPORARY TABLE users (id INTEGER PRIMARY KEY, name TEXT);
        INSERT INTO users VALUES (1, 'Alice'), (2, 'Bob');
    """)

    def to_user(row: Row) raises -> User:
        return User(id=row.get[Int](0), name=row.get[String](1))

    # Map rows to User structs with a function
    var stmt = db.prepare("SELECT id, name FROM users ORDER BY id")
    for user in stmt.query(to_user):
        print(user)

    # Or by reflection: columns are assigned to the fields with the same names
    for user in stmt.query[User]():
        print(user)

    # Collect them into a List
    var users = stmt.query(to_user).collect()
    print(len(users), "users")

    # Get exactly one row: no rows or more than one raises a `QueryError`
    print("Found:", db.one_row("SELECT id, name FROM users WHERE id = $1", to_user, [1]))

    # Get a single column from a single row
    print("Count:", db.one_column[Int]("SELECT count(*) FROM users"))

    # Get a single row that may not exist, without raising
    if not db.maybe_one_row("SELECT id, name FROM users WHERE id = $1", to_user, [99]):
        print("No user with that id")
```

A `for` loop can't raise, so a loop over mapped rows ends early if a row can't be converted. To find out, put the loop in a `with` block (`with stmt.query(to_user) as users:`), which raises the error at its end, call `raise_if_error()` on the iterator afterwards, or use `collect()`, which raises.

Pass a closure that captures variables by name, as `stmt.query(transform=f)`. Without the name, the compiler takes it for the parameters.

`query[T]()` and `stream[T]()` fill each field of the struct from the column with the same name:

- Case and column order don't matter.
- The query must return exactly one column per field. Name expressions with `AS`, for example `count(*) AS total`. A field without a column raises a `RowTransformError`.
- Every field must implement `FromSQL`. The struct doesn't need a default constructor.

Both also accept a type that implements `FromSQL` itself, such as `Int` or `Optional[String]`, if the query returns one column:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    var stmt = db.prepare("SELECT name FROM (VALUES ('Ada'), ('Grace')) AS people (name)")
    var names = stmt.query[String]().collect()  # List[String]
    print(", ".join(names))  # Ada, Grace
```

### Streaming Large Results

`stream()` takes the same arguments as `query()`, but reads the rows from the server while you use them, holding 100 at a time in memory (`chunk_size`):

```mojo
from zou import Connection, Row

def to_square(row: Row) raises -> Int:
    return row.get[Int](0) ** 2

def main() raises:
    var db = Connection.open()

    with db.stream("SELECT generate_series(1, $1::int)", [1000000]) as rows:
        for row in rows:
            if row.get[Int](0) % 250000 == 0:
                print(row.get[Int](0))

    # With a transform, on a prepared statement, or in a transaction
    var stmt = db.prepare("SELECT generate_series(1, 10)")
    with stmt.stream(to_square) as squares:
        for square in squares:
            print(square)

    with db.transaction(read_only=True) as tx:
        with tx.stream("SELECT 1", chunk_size=1000) as rows:
            for row in rows:
                print(row.get[Int](0))
```

- **Use a `with` block.** A query can fail after its first rows. The loop then stops, and the end of the block raises the error. Up to `chunk_size - 1` rows from just before the failure are lost.
- **The connection is busy** until the last row has been read or the block ends. Running anything else on it raises an error with the code `SqlState.OBJECT_IN_USE`, and the stream carries on unharmed. Use a second connection to write while reading.
- **Leaving early reads and discards the rest**, which takes a while if there is a lot left. Add a `LIMIT` if you only need the start.

### Bulk Loading and Exporting

`COPY` is the fastest way to move many rows in or out of Postgres.

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE users (id INTEGER, name TEXT)")

    # Load rows. They take effect at the end of the block.
    with db.copy_in("COPY users (id, name) FROM STDIN") as copy:
        copy.write_row((1, "Alice"))
        copy.write_row((2, None))
    print("Loaded", db.changes(), "rows")

    # Load data that is already formatted, in pieces of any size
    with db.copy_in("COPY users FROM STDIN (FORMAT csv)") as copy:
        copy.write("3,Carol\n4,Dave\n".as_bytes())

    # Export data as the server formats it
    with db.copy_out("COPY users TO STDOUT (FORMAT csv, HEADER)") as copy:
        for data in copy:
            print(String(from_utf8=Span(data)), end="")

    # Or read the values as text, with None for NULL
    with db.copy_out("COPY users TO STDOUT") as copy:
        while True:
            var row = copy.read_row()
            if not row:
                break
            print(row.value()[0].value(), row.value()[1].or_else("(no name)"))
```

- **All or nothing.** If the block raises, or the server refuses a row, nothing is loaded. The server only reports a bad row at the end; the error's `context` says which line it was. Leaving the block with `return` or `break` loads the rows written so far; call `copy.abort()` to throw them away.
- **Without a `with` block, call `finish()`.** A copy that is just dropped loads nothing.
- **`write_row()` and `read_row()` need the default text format**, so leave out `FORMAT`, `DELIMITER`, `NULL` and `ENCODING` in the SQL. For anything else use `write()`, `read()` or a loop.
- **`write_row()` takes** a tuple, a `List` or an `Array` of the types in [Writing to SQL](#writing-to-sql-tosql). Your own types can be rows by implementing `CopyRow`.
- **The connection is busy** until the copy ends, as with a stream.

Use `stream()` instead of `copy_out()` to read typed values.

### Pipelines

Normally every statement waits for the server's reply before the next one is sent. A pipeline doesn't, which makes many small statements much faster, above all over a slow network:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE users (id INTEGER, name TEXT)")

    with db.pipeline() as p:
        for i in range(1000):
            _ = p.execute("INSERT INTO users VALUES ($1, $2)", (i, "somebody"))
        # Wait for the results so far, one per statement
        var count = p.execute("SELECT count(*) FROM users")
        var results = p.sync()
        print(results[count].rows.next().value().get[Int](0))
```

- **All or nothing.** The statements up to the next `sync()`, or the end of the block, take effect together. If one fails, `sync()` or the end of the block raises its error, and `failed_statement()` returns its position, or None if only the commit failed, as with a deferred constraint. If something else makes the block raise, they are undone too. In a transaction (`tx.pipeline()`), the transaction decides instead.
- **Without a `with` block, call `finish()`.** A pipeline that is just dropped undoes what has not been synced.
- **Statements that repeat are prepared automatically**, up to 100 different ones.
- **Results take up memory until `sync()`**, so call it every few thousand statements when sending a great many.
- **The connection is busy** until the pipeline ends, as with a stream. `COPY` can't run in a pipeline.

To load many rows into one table, `copy_in()` is still faster.

### Transactions

```mojo
from zou import Connection, IsolationLevel

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE accounts (name TEXT, balance NUMERIC)")

    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO accounts VALUES ($1, $2)", ("Alice", 1000))
        _ = tx.execute("INSERT INTO accounts VALUES ($1, $2)", ("Bob", 500))
        # The end of the block commits. If the block raises, it rolls back instead.

    with db.transaction(IsolationLevel.serializable) as tx:
        _ = tx.execute("UPDATE accounts SET balance = balance - 100 WHERE name = 'Alice'")
        _ = tx.execute("UPDATE accounts SET balance = balance + 100 WHERE name = 'Bob'")

    with db.transaction(IsolationLevel.repeatable_read, read_only=True) as tx:
        print("Total:", tx.one_column[Float64]("SELECT sum(balance) FROM accounts"))

    # Call `tx.rollback()` to end a transaction without saving anything.
    with db.transaction() as tx:
        _ = tx.execute("DELETE FROM accounts")
        tx.rollback()
```

- **A `with` block commits when it ends**, also by `return` or `break`. If it raises, the transaction is rolled back and the error carries on.
- **A commit that fails raises its error** at the end of the block, and nothing is saved. That includes a block that caught the error of a failed statement and carried on: Postgres can only roll such a transaction back, so the end of the block raises `TransactionRolledBackError`. Call `tx.rollback()` if that is what you want, or use a savepoint.
- **Without `with`**, a transaction is rolled back when dropped unless you call `commit()`.
- **In a function that returns a value**, Mojo requires a `return` after the `with` block even if the block always returns, because it assumes a `with` block can swallow errors. This one never does.

`set_transaction_options()` changes the defaults for a connection. `Transaction` and `Savepoint` forward the common `Connection` methods; reach the others through `tx.conn[]`.

A function that takes a `Client` works with a connection, a transaction and a savepoint, so its caller decides what is in one transaction:

```mojo
from zou import Client, Connection

def add_user[C: Client](mut db: C, name: String) raises -> Int:
    return db.one_column[Int]("INSERT INTO users (name) VALUES ($1) RETURNING id", (name,))

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE users (id SERIAL, name TEXT)")
    print(add_user(db, "Alice"))
    with db.transaction() as tx:
        print(add_user(tx, "Bob"))
        print(add_user(tx, "Carol"))
```

`Client` has the methods whose results don't borrow the connection: `execute`, `execute_batch`, `query`, `one_row`, `maybe_one_row`, `one_column`, `notify` and `changes`.

After an error, Postgres refuses every further command in the transaction until it is rolled back. To carry on after an expected failure, run the risky part in a savepoint.

### Server-Side Cursors

A cursor fetches rows in batches. Unlike with `stream()`, you can run other statements in between. It needs a transaction:

```mojo
from zou import Connection, Row

def id(row: Row) raises -> Int:
    return row.get[Int](0)

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE done (id INTEGER)")
    with db.transaction() as tx:
        with tx.cursor("SELECT generate_series(1, $1::int)", (1000,)) as cursor:
            while True:
                var batch = cursor.fetch(100).map(id).collect()
                if len(batch) == 0:
                    break
                _ = tx.execute("INSERT INTO done SELECT unnest($1::int[])", (batch^,))
```

With `scroll=True` it can also go back: `fetch()` and `move()` take negative counts, and `seek()` goes to a row by number. Every batch is a round trip, so prefer `stream()` if nothing else has to run on the connection.

### Savepoints

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE users (name TEXT UNIQUE)")

    with db.transaction() as tx:
        _ = tx.execute("INSERT INTO users VALUES ($1)", ["Alice"])

        with tx.savepoint() as sp:
            try:
                _ = sp.execute("INSERT INTO users VALUES ($1)", ["Alice"])
            except e:
                print("skipped a duplicate:", e)
                # Undoes the savepoint, which also makes the transaction usable again.
                sp.rollback()

        _ = tx.execute("INSERT INTO users VALUES ($1)", ["Bob"])
```

Savepoints follow the same rules as transactions, but `sp.rollback()` leaves the savepoint open: changes made after it are kept when the block ends.

### Handling Errors

Most methods raise `ZouError`, which groups errors by what failed. Each group is a smaller union you can match on by itself:

| Case | Group | Covers |
|---|---|---|
| `postgres` | `PostgresError` | An error from the server or libpq, such as a violated constraint or a lost connection |
| `prepare` | `PrepareError` | `postgres`, `sql_input` (with the offset), `multiple_statements`, `no_statement` |
| `bind` | `BindError` | `parameter_count` (with `given` and `expected`), `index`, `to_sql` |
| `column` | `ColumnError` | `invalid_index`, `invalid_name`, `conversion` |
| `query` | `QueryError` | `no_rows`, `more_than_one_row`, `execute_returned_results` |
| `transform` | `RowTransformError` | A row transform raised |
| `transaction` | `TransactionError` | `rolled_back` |
| `from_sql` | `FromSQLError` | A value couldn't be converted to the requested type |

`code()` returns the [SQLSTATE](https://www.postgresql.org/docs/current/errcodes-appendix.html) wherever it is nested, and `postgres_error()` the whole server error: its message, detail, hint, table, column and constraint.

```mojo
from zou import Connection, SqlState

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE t (x INTEGER UNIQUE)")
    _ = db.execute("INSERT INTO t VALUES ($1)", [1])

    try:
        _ = db.execute("INSERT INTO t VALUES ($1)", [1])
    except e:
        if e.code() == SqlState.UNIQUE_VIOLATION:
            print("already inserted")

    try:
        _ = db.execute("SELCT 1")
    except e:
        # Match on the group, and on the case within it.
        match e:
            case .prepare(.sql_input(input)):
                print("syntax error at byte", input.offset)
            case .bind(_):
                print("bad parameters")
            case _:
                print(e)
```

Printing an error gives only its message, such as `the query returned no rows`. `repr(e)` also names the cases around it.

Committing a transaction in which a statement failed raises `rolled_back`, because Postgres rolls it back instead and reports success.

### Handling Notices

The server sends notices and warnings along with its results, e.g. from `RAISE NOTICE` or `DROP TABLE IF EXISTS`. They are printed to stderr unless you register a handler:

```mojo
from std.memory import ArcPointer
from zou import Connection, Notice

def main() raises:
    var db = Connection.open()
    var messages = ArcPointer(List[String]())

    def keep(notice: Notice) {var messages}:
        messages[].append(String(notice))

    db.register_notice_handler(keep)
    db.execute_batch("DROP TABLE IF EXISTS nothing_here")
    print(messages[])  # [NOTICE: table "nothing_here" does not exist, skipping]

    db.silence_notices()  # Ignore them,
    db.clear_notice_handler()  # or print them to stderr again.
```

A handler can't raise and must not use the connection. A closure must own what it captures (`{var x}`), so share state through an `ArcPointer`; capturing a reference is a compile error.

### Listening for Notifications

Connections can send each other messages through the server:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.listen("jobs")

    var other = Connection.open()
    other.notify("jobs", "42")

    for message in db.notifications(timeout=5.0):  # Seconds; None waits for as long as it takes
        print(message.channel, message.payload, message.pid)
```

`notifications()` returns as soon as there is at least one, and an empty list if the time runs out. Without a timeout it doesn't wait. The server holds messages back while a transaction is open, on the sender's side until it commits and on the listener's until it ends. Channel names keep their case here, whereas `NOTIFY Jobs` in SQL sends to `jobs`.

### Cancelling a Statement

For a time limit, let the server do it: `SET statement_timeout = '5s'`. To stop a statement for another reason, use a handle from another thread, or while reading a stream:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    var handle = db.cancel_handle()
    try:
        with db.stream("SELECT generate_series(1, 2000000000)") as rows:
            print(rows.next().value().get[Int](0))
            handle.cancel()  # Otherwise, the end of the block would read all the rows.
    except e:
        print(e)  # query_canceled
```

The statement fails with `SqlState.QUERY_CANCELED`, which aborts a transaction like any other error. A request that arrives too late does nothing, or hits the next statement.

### Sharing Connections between Threads

Opening a connection takes much longer than a query, and a connection can only be used by one thread at a time. A pool keeps connections open for whoever needs one next:

```mojo
from zou import ConnectionPool

def main() raises:
    var pool = ConnectionPool.open("postgresql://localhost:5432/postgres", size=5)
    with pool.connection() as db:
        print(db.one_column[Int]("SELECT 1"))
    print(pool.idle_count())  # 1
```

`connection()` returns a normal `Connection`, which goes back to the pool when it is dropped. If all are in use, it waits, by default for up to 30 seconds. Copies of a pool are the same pool, so give each thread one.

When a connection comes back, a transaction that is still open is rolled back. Settings made with `SET`, temporary tables and `LISTEN` stay; open the pool with `discard_all=True` to clear them each time, at the cost of a round trip and the cached statements. Connections that the server has closed are replaced.

### Queries that Don't Block

`start_query()` returns before the server has answered, so one thread can wait for several connections at once:

```mojo
from zou import Connection, PendingQuery, wait_any

def main() raises:
    var connections: List[Connection] = [Connection.open(), Connection.open()]
    var queries = List[PendingQuery[origin_of(connections[0])]]()
    for i in range(len(connections)):
        queries.append(connections[i].start_query("SELECT $1::int, pg_sleep(0.1)", (i,)))

    while case .some(i) = wait_any(queries):
        var result = queries.pop(i).result()  # Raises the error if the query failed
        print(result.rows.next().value().get[Int](0))
```

- **For a single query**, `query.wait(timeout=1.0)` returns whether it is done, and `query.is_ready()` checks without waiting. Its connection is busy until then.
- **Dropping a query waits for it** and ignores its result. Use a `CancelHandle` to stop it.
- **`Connection.start_open()`** opens a connection in the same way. Looking up a host name still blocks.
- **With your own event loop**, watch `socket()` for what `wants_read()` and `wants_write()` say, and call `is_ready()` when it happens.

### Large Objects

A `bytea` column is the simplest place for files up to a few hundred megabytes. Larger ones can be stored as large objects, which are read and written in parts, within a transaction:

```mojo
from zou import Connection, SeekFrom

def main() raises:
    var db = Connection.open()
    with db.transaction() as tx:
        var oid = tx.create_large_object()  # Store this in a table
        with tx.open_large_object(oid) as file:
            file.write("hello world".as_bytes())
            _ = file.seek(-5, SeekFrom.end)
            print(String(from_utf8=file.read(5)))  # world
        tx.delete_large_object(oid)
```

### Column Metadata

A prepared statement knows its columns before it runs, and can ask the server where they come from:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE items (id SERIAL PRIMARY KEY, price NUMERIC(10, 2))")
    var stmt = db.prepare("SELECT price AS cost FROM items")
    print(stmt.column_name(0), stmt.column_decltype(0))  # cost numeric(10,2)
    print(stmt.column_source(0).value().column)  # price
    _ = stmt^
    print(db.column_metadata("items", "id").primary_key)  # True
```

### Connection Poolers

Behind PgBouncer in transaction mode, each transaction can run on a different server connection. What outlives a transaction then doesn't work: `LISTEN`, temporary tables and `SET`.

Prepared statements work with PgBouncer 1.21 and later if its `max_prepared_statements` is not 0. For others, call `db.set_prepared_statements_enabled(False)`: `prepare()` and `prepare_cached()` then send the SQL along each time, and don't know a statement's columns before it runs. zou's tests check that nothing is prepared then, but don't run against PgBouncer itself.

### Lost Connections

`db.is_closed()` tells whether the connection is known to be lost, which is noticed when a statement on it fails. `db.is_valid()` asks the server, by default for up to 5 seconds; if no answer comes in that time, the connection is given up. `db.reset()` connects again with the same options. The new session starts afresh: temporary tables, settings made with `SET`, and `LISTEN` are gone, and prepared statements too, except that cached ones are prepared again when needed.

`ping("host=...")` returns whether a server accepts connections, without logging in.

### Cached Statements

`prepare` costs two round trips to the server. `prepare_cached` keeps the prepared statement for the next call with the same SQL, in a least-recently-used cache on the connection:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE t (value INTEGER)")
    for i in range(100):
        var stmt = db.prepare_cached("INSERT INTO t (value) VALUES ($1)")
        _ = stmt.execute((i,))
```

The cache holds 16 statements by default; change that with `set_prepared_statement_cache_capacity` (0 disables caching) and empty it with `flush_prepared_statement_cache`. Call `stmt^.discard()` to close a cached statement instead of returning it to the cache. If a schema change makes Postgres reject a cached statement ("cached plan must not change result type"), zou prepares it again. Inside a transaction that is impossible: the error is raised, and the statement leaves the cache.

Prepared statements also read some results faster. If all columns are integers other than `oid`, `double precision`, `boolean`, `bytea`, `json` or strings, zou asks for them in binary, which more than halves the time for `bytea`. The values are the same either way.

To run SQL just once, prefer `execute`, `one_row`, `maybe_one_row` and `one_column` on the connection. They take a single round trip.

## Supported Types

### Reading from SQL (FromSQL)

| Postgres Type | Mojo Type |
|---|---|
| `smallint`, `integer`, `bigint`, `oid` | `Int`, `UInt`, and every fixed-size integer type. Raises if the value doesn't fit. |
| `real`, `double precision` | `Float16`, `Float32`, `Float64` |
| `numeric` | `Float64` etc. (rounded), `String` (exact), or an integer type if the value is a whole number |
| `boolean` | `Bool` |
| `bytea` | `List[Byte]` |
| `text`, `varchar`, `char` | `String` |
| Arrays of built-in types | `List[T]` of any type in this table, `List[Optional[T]]` if elements can be NULL, `List[List[T]]` if it has two dimensions, or `String` |
| `uuid` | `Uuid` |
| `date`, `time`, `timestamp`, `timestamptz`, `interval` | `Date`, `Time`, `Timestamp`, `TimestampTz`, `Interval` |
| Any other type (`jsonb`, `timetz`, `inet`, ...), and those in the two rows above | `String`, as Postgres prints it |
| A nullable column | `Optional[T]` |

Cast arrays of types made in the database, such as enums: `SELECT moods::text[]`. zou can't recognize them.

`Bool` also reads integers, as 0 for false and anything else for true. For other conversions, cast in the SQL: `SELECT id::text`.

### Writing to SQL (ToSQL)

| Mojo Type | Sent as |
|---|---|
| Integers, up to `Int128` and `UInt128` | Decimal text |
| `Float16`, `Float32`, `Float64` | Text that reads back as the same value |
| `Bool` | `true` or `false` |
| `String`, `StringLiteral`, `StringSpan` | Text. Also works for `uuid`, `date`, `jsonb` and other types with a text form |
| `Uuid`, `Date`, `Time`, `Timestamp`, `TimestampTz`, `Interval` | Their text form |
| `List[Byte]`, `Span[Byte]` | `bytea` |
| `List`, `Array` or `Span` of any other type in this table | An array |
| `None` | NULL |
| `Optional[T]` | `T` or NULL |

A list that is all the parameters is not an array, but one parameter per element. For an array, put it in a tuple:

```mojo
from zou import Connection

def main() raises:
    var db = Connection.open()
    print(db.one_column[Int]("SELECT $1::int + $2::int", [1, 2]))  # Two parameters
    print(db.one_column[Bool]("SELECT 2 = ANY($1)", ([1, 2],)))  # One array
    print(db.one_column[List[Int]]("SELECT array_agg(g) FROM generate_series(1, 3) g"))
```

Your own types can be parameters too, by implementing `ToSQL` in an extension that returns a `Value`:

```mojo
from zou import Connection, ToSQL, Value
from zou.types.to_sql import ToSQLOutput

@fieldwise_init
struct Point(Copyable):
    var x: Float64
    var y: Float64

__extension Point(ToSQL):
    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        return Value.text(String("(", self.x, ",", self.y, ")"))

def main() raises:
    var db = Connection.open()
    print(db.one_column[Float64]("SELECT $1::point <-> '(0,0)'::point", (Point(3, 4),)))
```

### Dates, Times, Intervals and UUIDs

```mojo
from zou import Connection, Date, Interval, Time, TimestampTz, Uuid

def main() raises:
    var db = Connection.open()
    db.execute_batch("CREATE TEMPORARY TABLE events (id UUID DEFAULT gen_random_uuid(), at TIMESTAMPTZ)")
    var at = TimestampTz(Date(2024, 1, 31), Time(9, 30))  # In UTC
    var id = db.one_column[Uuid]("INSERT INTO events (at) VALUES ($1) RETURNING id", (at,))

    var later = db.one_column[TimestampTz](
        "SELECT at + $1 FROM events WHERE id = $2", (Interval(months=1, days=-1), id)
    )
    print(later)  # 2024-02-28 09:30:00+00
    print(later.date().year(), later.time().hour(), later.to_unix())
```

- `Timestamp` has no time zone, and `TimestampTz` is a moment in UTC, whatever the session's `TimeZone` is. Reading one as the other raises. Writing doesn't, because Postgres converts them: a `TimestampTz` in a `timestamp` column becomes the date and time in UTC, and a `Timestamp` in a `timestamptz` column is taken to be in the session's time zone.
- `infinity`, years BC and years after 9999 all work. As in Postgres, the year -1 is 1 BC. Check `is_finite()` before asking an infinite value for its parts, which raises.
- Two `Interval`s are equal if their months, days and microseconds are. Postgres also takes 1 month for equal to 30 days.
- Reading needs the default settings of `DateStyle` (`ISO`) and `IntervalStyle` (`postgres`), and raises with others. Writing works with all of them.

### Parameter Binding (Params)

| Mojo Type | Binding Style | Can mix types? |
|---|---|---|
| `Tuple` | Positional | Yes |
| `List`, `Array` | Positional | No |
| `Dict` with `String` keys | Named | No |
| `Dict` with `Int` keys | By number, starting at 1 | No |

## Porting from slight

Change the imports from `slight` to `zou`, and `Connection.open_in_memory()` to `Connection.open(...)`. Then check these differences. Most come from Postgres itself.

| | slight | zou |
|---|---|---|
| Bare `?`, `@name`, `$name` placeholders | Supported | Use `$1`, `?1` or `:name`, or [psycopg's placeholders](#placeholders-from-psycopg) |
| Inserted row IDs | `last_insert_row_id()`, `stmt.insert()` | `one_column[Int64]("INSERT ... RETURNING id")` |
| Transaction modes | `TransactionBehavior.immediate` etc. | `IsolationLevel`, `read_only`, `deferrable` |
| An error inside a transaction | You can carry on | The transaction must be rolled back, or the savepoint around the failure |
| `execute_batch` that fails halfway | Earlier statements stay | Everything in the batch is undone |
| `execute` on SQL that returns rows | Raises before running it | The same for a prepared statement. `Connection.execute` raises afterwards, so the statement has taken effect |
| Reading rows | Steps through them; a row is only valid until the next one | `query()` fetches all at once; rows stay valid. `stream()` reads them bit by bit, like slight, but keeps the connection busy |
| `query()`, and `one_row()` without a function | Only on a statement; `one_row()` needs a function | Also on a connection, transaction and savepoint; `one_row()` can return the `Row` |
| `Row` in signatures | `Row[conn, stmt]` | `Row` |
| Errors | `SlightError`, `SqliteResult`, `sqlite_error()` | `ZouError`, `SqlState`, `postgres_error()` |
| Stopping a statement | `db.interrupt()` | `db.cancel_handle().cancel()` |
| `List[T]` as a value | Only `List[Byte]` | Also arrays |
| `stmt.column_decltype()` | None for an expression | Every column has a type |
| `stmt.column_source()` | `database`, `table`, `column` | `schema`, `table`, `column` |
| `db.column_metadata()` | Takes a database | Takes a schema |
| Incremental BLOB I/O | `Blob` | `LargeObject`, which is not a column's value but an object of its own |
| Static linking | `-D SQLITE_STATIC` | `-D LIBPQ_STATIC` |
| `close()` | Returns a result code | Returns nothing |
| Column types | A column can hold values of any type | Every value has the column's type |
| Booleans | Stored as 0 and 1 | `boolean`, though `Bool` reads integers too |
| Unquoted names | Keep their case | Become lowercase; reading columns by name ignores case in both |
| 128-bit integers | 16-byte blobs | `numeric` |

SQLite's own features (pragmas, custom functions, hooks, virtual tables, backups and so on) have no counterpart.

## Development

`pixi run all_tests` runs everything but `pixi run test_static`, the tests with libpq linked statically. The tests start a throwaway server in a temporary directory and never touch one you already run. To test against another server, set `ZOU_TEST_DATABASE_URL`.

`pixi run benchmarks` measures common operations.

See `examples/` for longer programs; `pixi run examples` runs them against a throwaway server.

## Attributions

The API comes from [slight](https://github.com/thatstoasty/slight), and so from the [rusqlite](https://github.com/rusqlite/rusqlite) Rust crate.
