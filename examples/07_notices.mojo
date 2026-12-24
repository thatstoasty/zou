from std.memory import ArcPointer

from zou import Connection, Notice, PlaceholderStyle


def main() raises:
    var db = Connection.open()  # Uses the PGHOST, PGUSER, PGDATABASE, ... environment variables.

    # Collect the server's messages. The closure must own what it captures.
    var messages = ArcPointer(List[String]())

    def keep(notice: Notice) {var messages}:
        messages[].append(String(notice))

    db.register_notice_handler(keep)
    db.execute_batch("DROP TABLE IF EXISTS nothing_here")
    db.execute_batch("DO $$ BEGIN RAISE WARNING 'disk almost full' USING HINT = 'Delete something.'; END $$")
    for message in messages[]:
        print(message)

    # Or ignore them.
    db.silence_notices()
    db.execute_batch("DROP TABLE IF EXISTS nothing_here")

    # SQL written for psycopg runs unchanged.
    db.set_placeholder_style(PlaceholderStyle.pyformat)
    print(db.one_column[Int]("SELECT %s::int + %s::int", (1, 2)))
    print(db.one_column[Int]("SELECT %(n)s::int %% 3", {"n": 5}))
