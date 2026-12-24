from harness import run_suite
from std.testing import TestSuite, assert_equal, assert_false, assert_true
from zou.placeholder import ParsedSql, PlaceholderStyle


def check(sql: String, expected: String, count: Int) raises:
    var parsed = ParsedSql(sql)
    assert_equal(parsed.sql, expected)
    assert_equal(parsed.parameter_count, count)


def unchanged(sql: String, count: Int = 0) raises:
    check(sql, sql, count)


def test_native_placeholders() raises:
    unchanged("SELECT $1, $2", 2)
    unchanged("SELECT $2", 2)
    unchanged("SELECT a$1 FROM t")
    # The server rejects numbers this large; the parameter list must not grow to match.
    unchanged("SELECT $99999999999999999999")


def test_question_mark_numbers() raises:
    check("SELECT ?1, ?2, ?1", "SELECT $1, $2, $1", 2)
    check("WHERE x=?1 AND y>?12", "WHERE x=$1 AND y>$12", 12)


def test_names() raises:
    check("VALUES (:id, :name, :id)", "VALUES ($1, $2, $1)", 2)
    check("SELECT :a::int + :b", "SELECT $1::int + $2", 2)
    # As in SQLite, a name takes the number after the highest one so far.
    check("SELECT ?3, :a", "SELECT $3, $4", 4)
    check("SELECT :größe", "SELECT $1", 1)
    var parsed = ParsedSql("SELECT :a, $3, :b")
    assert_equal(parsed.parameter_index(":a").value(), 1)
    assert_equal(parsed.parameter_index(":b").value(), 4)
    assert_false(parsed.parameter_index("a"))
    assert_false(parsed.names[1])


def test_operators_are_left_alone() raises:
    unchanged("SELECT j ? 'a', j ?| array['b'], j ?& array['c'], j @? '$.a'")
    unchanged("SELECT x::int, y :: text")
    unchanged("SELECT f(a := 1)")


def test_array_slices() raises:
    unchanged("SELECT a[1:n], a[lo:hi], a[f(x):n], a[b[1]:n]")
    check("SELECT ARRAY[:a, :b]", "SELECT ARRAY[$1, $2]", 2)
    check("SELECT a[:i]", "SELECT a[$1]", 1)


def test_literals_and_comments() raises:
    unchanged("SELECT ':a ?1 $1'")
    unchanged("SELECT 'it''s :a'")
    check("SELECT 'a\\', :b", "SELECT 'a\\', $1", 1)  # A backslash is an ordinary character here,
    unchanged("SELECT E'a\\', :b'")  # but not in an E'' string,
    check("SELECT E'a\\\\', :b", "SELECT E'a\\\\', $1", 1)
    check("SELECT type'a\\', :b", "SELECT type'a\\', $1", 1)  # nor after a word that ends in e.
    unchanged('SELECT ":a" FROM "x"":b"')
    unchanged("SELECT 1 -- :a ?1\n")
    unchanged("SELECT 1 /* :a /* nested */ :b */")
    check("SELECT 1 -- :a\n, :b", "SELECT 1 -- :a\n, $1", 1)
    unchanged("SELECT $$ :a ?1 $1 $$, $tag$ :a $$ :b $tag$")
    check("SELECT $x$ :a $x$, :b", "SELECT $x$ :a $x$, $1", 1)


def test_unterminated_input() raises:
    """The server reports these; the scanner only has to stop at the end."""
    unchanged("SELECT ':a")
    unchanged('SELECT ":a')
    unchanged("SELECT /* :a")
    unchanged("SELECT $$ :a")
    unchanged("SELECT E'\\")
    unchanged("SELECT :")
    unchanged("SELECT ?")
    unchanged("SELECT $")
    unchanged("")


def test_has_statement() raises:
    assert_false(ParsedSql("").has_statement)
    assert_false(ParsedSql(" \n\t; ;-- x\n/* y */").has_statement)
    assert_true(ParsedSql("-- x\nSELECT 1").has_statement)
    assert_false(ParsedSql("SELECT 1; -- x").has_text_after_semicolon)
    assert_false(ParsedSql(";SELECT 1").has_text_after_semicolon)
    assert_false(ParsedSql("SELECT ';' ").has_text_after_semicolon)
    assert_true(ParsedSql("SELECT 1; SELECT 2").has_text_after_semicolon)


def test_original_offset() raises:
    #                        0         1         2
    #                        0123456789012345678901234567
    var parsed = ParsedSql("SELECT :first, 'é', :b, oops")
    assert_equal(parsed.sql, "SELECT $1, 'é', $2, oops")
    assert_equal(parsed.original_offset(1), 0)
    assert_equal(parsed.original_offset(8), 7)  # at $1
    assert_equal(parsed.original_offset(9), 7)  # inside $1
    # `oops` is character 21 of the rewritten SQL, and é is two bytes.
    assert_equal(parsed.original_offset(21), parsed.original.find("oops").value())


def check_pyformat(sql: String, expected: String, count: Int) raises:
    var parsed = ParsedSql(sql, PlaceholderStyle.pyformat)
    assert_false(parsed.error)
    assert_equal(parsed.sql, expected)
    assert_equal(parsed.parameter_count, count)


def pyformat_error(sql: String, message: String, offset: Int) raises:
    var parsed = ParsedSql(sql, PlaceholderStyle.pyformat)
    assert_true(parsed.error, sql)
    assert_true(message in parsed.error.value().message, parsed.error.value().message)
    assert_equal(parsed.error.value().offset, offset)


def test_pyformat() raises:
    check_pyformat("VALUES (%s, %s)", "VALUES ($1, $2)", 2)
    check_pyformat("VALUES (%(a)s, %(b c)s, %(a)s)", "VALUES ($1, $2, $1)", 2)
    check_pyformat("SELECT %b, %t, %s::int", "SELECT $1, $2, $3::int", 3)
    check_pyformat("SELECT %s%s", "SELECT $1$2", 2)
    # These placeholders belong to the other style.
    check_pyformat("SELECT a[1:n], :x, ?1", "SELECT a[1:n], :x, ?1", 0)
    check_pyformat("SELECT $2", "SELECT $2", 2)
    # And the other way around.
    unchanged("SELECT a %s, %(b)s, 5 %% 2, '%%'")
    var parsed = ParsedSql("SELECT %(a)s, %(größe)s", PlaceholderStyle.pyformat)
    assert_equal(parsed.parameter_index("größe").value(), 2)
    assert_false(parsed.parameter_index(":a"))


def test_pyformat_percent_signs() raises:
    # With placeholders, `%%` is a percent sign everywhere, as in psycopg.
    check_pyformat("SELECT %s %% 2, a %%s", "SELECT $1 % 2, a %s", 1)
    check_pyformat("SELECT 'a%%', '%%%%', E'\\'%%', $$%%$$ AS \"%%\", %s", "SELECT 'a%', '%%', E'\\'%', $$%$$ AS \"%\", $1", 1)
    # A `%` alone in a literal does no harm. A `%s` there is not a placeholder.
    check_pyformat("SELECT 'a%', '%s', %s", "SELECT 'a%', '%s', $1", 1)
    check_pyformat("SELECT %s -- %s 100%%\n/* % */", "SELECT $1 -- %s 100%%\n/* % */", 1)
    # Without placeholders, nothing is special.
    check_pyformat("SELECT 5 % 2, 'a%%', 5 %% 2", "SELECT 5 % 2, 'a%%', 5 %% 2", 0)


def test_pyformat_errors() raises:
    pyformat_error("SELECT %s, 5 % 2", "literal %", 13)
    pyformat_error("SELECT 'é', %d, %s", "literal %", 13)
    pyformat_error("SELECT %s, %(a)d", "literal %", 11)
    pyformat_error("SELECT %s, %()s", "literal %", 11)
    pyformat_error("SELECT %s, %(a", "literal %", 11)
    pyformat_error("SELECT %s %", "literal %", 10)
    pyformat_error("SELECT %s, %(a)s", "can't be mixed", 11)
    pyformat_error("SELECT %s, $1", "can't be mixed", 11)


def test_pyformat_offsets() raises:
    var sql = String("SELECT 'é%%%%', %(first)s, %(b)s, oops")
    var parsed = ParsedSql(sql, PlaceholderStyle.pyformat)
    assert_equal(parsed.sql, "SELECT 'é%%', $1, $2, oops")
    # The server counts characters from 1.
    assert_equal(parsed.original_offset(23), sql.find("oops").value())
    assert_equal(parsed.original_offset(15), sql.find("%(first)s").value())


def main() raises:
    run_suite(TestSuite.discover_tests[__functions_in_module()]())
