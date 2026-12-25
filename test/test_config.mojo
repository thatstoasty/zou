from harness import run_suite
from std import os
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from zou import Config, Connection, ConnectionPool, ServerStatus, String, ping


def _connects_to_test_server() -> Bool:
    """These tests rely on PGHOST etc., which aren't set if the tests use another server."""
    return os.getenv("ZOU_TEST_DATABASE_URL") == ""


def test_conninfo() raises:
    assert_equal(Config().conninfo(), "")
    var config = Config(host="localhost", port=5433, dbname="a b", password=r"it's \ me", connect_timeout=5)
    assert_equal(
        config.conninfo(),
        r"host='localhost' port='5433' password='it\'s \\ me' dbname='a b' connect_timeout='5'",
    )
    # Setting something again replaces it.
    config.set("port", "1")
    config.set("keepalives_idle", "")
    assert_equal(
        config.conninfo(),
        r"host='localhost' port='1' password='it\'s \\ me' dbname='a b' connect_timeout='5' keepalives_idle=''",
    )


def test_secrets_are_not_printed() raises:
    var config = Config(user="me", password="hunter2")
    for keyword in ["sslpassword", "oauth_client_secret", "scram_client_key"]:
        config.set(keyword, "hunter2")
    assert_false("hunter2" in String(config))
    assert_false("hunter2" in repr(config))
    assert_true(String(config).startswith("user='me' password='***'"))
    assert_true("hunter2" in config.conninfo())


def test_keywords_are_checked() raises:
    var config = Config()
    for keyword in ["", "host=evil port", "Host", "a'b", "a b"]:
        with assert_raises(contains="is not the name of a connection setting"):
            config.set(keyword, "x")
    config.set("nope", "x")
    with assert_raises(contains='invalid connection option "nope"'):
        _ = Connection.open(config)


def test_values_arrive_unchanged() raises:
    if not _connects_to_test_server():
        return
    for name in ["x dbname=template1", "it's", "back\\slash", "\\'", "' dbname='template1", "", "a=b"]:
        var db = Connection.open(Config(application_name=name))
        assert_equal(db.db_name(), "postgres")
        assert_equal(db.one_column[String]("SELECT current_setting('application_name')"), name)
    # Not even as the name of a database, which libpq can expand.
    with assert_raises(contains='database "postgres user=nobody" does not exist'):
        _ = Connection.open(Config(dbname="postgres user=nobody"))
    with assert_raises():
        _ = Connection.open(Config(application_name="a\0b"))


def test_everywhere() raises:
    if not _connects_to_test_server():
        return
    var config = Config(application_name="everywhere")
    comptime sql = "SELECT current_setting('application_name')"
    var pending = Connection.start_open(config)
    var db = pending^.result()
    assert_equal(db.one_column[String](sql), "everywhere")
    var pool = ConnectionPool.open(config, size=1)
    with pool.connection() as pooled:
        assert_equal(pooled.one_column[String](sql), "everywhere")
    assert_true(ping(config) == ServerStatus.accepting)


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
