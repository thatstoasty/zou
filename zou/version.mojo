"""Version of the loaded libpq."""
from zou.libpq.connection import PQlibVersion


def version_number() -> Int:
    """Returns the version of the loaded libpq as a number.

    Returns:
        The version, e.g. `180004` for 18.4.
    """
    return Int(PQlibVersion())


def version() -> String:
    """Returns the version of the loaded libpq, e.g. `18.4`.

    Returns:
        The version.
    """
    var number = version_number()
    return String(number // 10000, ".", number % 10000)
