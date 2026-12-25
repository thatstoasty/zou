"""Building connection strings."""
from zou.error import PostgresError
from zou.sqlstate import SqlState


struct Config(Copyable, Defaultable, Writable):
    """The settings of a connection.

    Use this rather than putting a connection string together, which goes wrong if a value contains spaces or quotes. A
    value from elsewhere could even add settings of its own.

    ```mojo
    from zou import Config, Connection

    def main() raises:
        var config = Config(dbname="postgres", application_name="it's mine", connect_timeout=5)
        config.set("keepalives_idle", "30")
        var db = Connection.open(config)
    ```

    Settings left out come from the environment or libpq's defaults, as with `Connection.open()`. Printing a `Config`
    hides its passwords.
    """

    var _settings: List[Tuple[String, String]]
    """Keywords and values. No keyword is in it twice."""

    def __init__(
        out self,
        *,
        host: Optional[String] = None,
        port: Optional[Int] = None,
        user: Optional[String] = None,
        password: Optional[String] = None,
        dbname: Optional[String] = None,
        application_name: Optional[String] = None,
        connect_timeout: Optional[Int] = None,
        sslmode: Optional[String] = None,
        options: Optional[String] = None,
    ):
        """Creates the settings. libpq checks them when connecting.

        Args:
            host: The server's name or address, or the directory of its Unix socket.
            port: The server's port.
            user: The user to connect as.
            password: The user's password.
            dbname: The name of the database.
            application_name: A name for the server's logs and `pg_stat_activity`.
            connect_timeout: How many seconds to wait for the server.
            sslmode: Whether to encrypt, e.g. `require` or `verify-full`.
            options: Command-line options for the server session, e.g. `-c statement_timeout=5s`.
        """
        self._settings = []
        self._set("host", host)
        if port:
            self._set("port", String(port.value()))
        self._set("user", user)
        self._set("password", password)
        self._set("dbname", dbname)
        self._set("application_name", application_name)
        if connect_timeout:
            self._set("connect_timeout", String(connect_timeout.value()))
        self._set("sslmode", sslmode)
        self._set("options", options)

    def __init__(out self):
        """Creates settings that are all left out."""
        self._settings = []

    def set(mut self, keyword: String, value: String) raises PostgresError:
        """Changes any setting libpq has.

        See [Parameter Key Words](https://www.postgresql.org/docs/current/libpq-connect.html#LIBPQ-PARAMKEYWORDS).

        Args:
            keyword: The setting's name. libpq checks whether it exists when connecting.
            value: The value.

        Raises:
            PostgresError: If the keyword contains anything but lowercase letters, digits and underscores.
        """
        var is_valid = keyword.byte_length() > 0
        for byte in keyword.as_bytes():
            var is_letter = Byte(ord("a")) <= byte <= Byte(ord("z"))
            var is_digit = Byte(ord("0")) <= byte <= Byte(ord("9"))
            is_valid = is_valid and (is_letter or is_digit or byte == Byte(ord("_")))
        if not is_valid:
            raise PostgresError(
                String(t"'{keyword}' is not the name of a connection setting"), SqlState.INVALID_PARAMETER_VALUE
            )
        self._set(keyword, value)

    def _set(mut self, keyword: String, value: Optional[String]):
        guard case .some(new) = value else:
            return
        for ref setting in self._settings:
            if setting[0] == keyword:
                setting[1] = new
                return
        self._settings.append((keyword, new))

    def conninfo(self) -> String:
        """Returns the connection string, including passwords.

        Returns:
            The string, such as `host='localhost' port='5432'`.
        """
        var result = String()
        self._write(result, hide_passwords=False)
        return result^

    def write_to(self, mut writer: Some[Writer]):
        """Writes the connection string with `***` instead of passwords and other secrets.

        Args:
            writer: The writer to write to.
        """
        self._write(writer, hide_passwords=True)

    def write_repr_to(self, mut writer: Some[Writer]):
        """Writes the same as `write_to()`, so that `repr()` hides passwords as well.

        Args:
            writer: The writer to write to.
        """
        writer.write("Config(")
        self.write_to(writer)
        writer.write(")")

    def _write(self, mut writer: Some[Writer], *, hide_passwords: Bool):
        var separator = ""
        for setting in self._settings:
            var value = setting[1].replace("\\", "\\\\").replace("'", "\\'")
            if hide_passwords and _is_secret(setting[0]):
                value = "***"
            writer.write(separator, setting[0], "='", value, "'")
            separator = " "


def _is_secret(keyword: String) -> Bool:
    # Such as `password`, `sslpassword`, `oauth_client_secret`, `scram_client_key` and `scram_server_key`.
    return "password" in keyword or "secret" in keyword or keyword.startswith("scram_")
