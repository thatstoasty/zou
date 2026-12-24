"""Connects tests to the server that `scripts/with_postgres.py` provides."""
from std import os
from zou.connection import Connection


def open_db() raises -> Connection:
    """Opens a connection on which `CREATE TABLE` makes temporary tables.

    Test files run in parallel against one database, and temporary tables are only visible to the
    connection that made them, so tests can use any table name.
    """
    var db = Connection.open(os.getenv("ZOU_TEST_DATABASE_URL"))
    db.execute_batch("SET search_path = pg_temp, public; SET client_min_messages = error")
    return db^
