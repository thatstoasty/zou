"""Asking whether a server is there."""
from std.ffi import c_char
from zou.config import Config
from zou.libpq.connection import PQpingParams
from zou.libpq.types import PQPING_NO_RESPONSE, PQPING_OK, PQPING_REJECT


enum ServerStatus(Equatable, ImplicitlyCopyable, Writable):
    """Whether a server accepts connections."""

    case accepting
    """It accepts connections."""
    case rejecting
    """It is running but rejects connections, e.g. because it is starting up or shutting down."""
    case no_response
    """It can't be reached."""
    case not_attempted
    """Nothing was sent, e.g. because the connection string is invalid."""


def ping(var conninfo: String = "") -> ServerStatus:
    """Asks a server whether it accepts connections. This doesn't log in, so it needs no valid user or password.

    Args:
        conninfo: A connection string or URI, as for `Connection.open()`. Set `connect_timeout` in it to limit how
            long this waits.

    Returns:
        The server's status.
    """
    var key = String("dbname")
    comptime Text = Optional[Pointer[c_char, ImmUntrackedOrigin]]
    var keys: List[Text] = [key.as_c_string_span().ptr().unsafe_origin_cast[ImmUntrackedOrigin](), None]
    var values: List[Text] = [conninfo.as_c_string_span().ptr().unsafe_origin_cast[ImmUntrackedOrigin](), None]
    var status = PQpingParams(keys.unsafe_ptr(), values.unsafe_ptr(), 1)
    # The arrays hold untracked pointers, so keep the strings alive until here.
    _ = (key^, conninfo^)
    if status == PQPING_OK:
        return ServerStatus.accepting
    if status == PQPING_REJECT:
        return ServerStatus.rejecting
    if status == PQPING_NO_RESPONSE:
        return ServerStatus.no_response
    return ServerStatus.not_attempted


def ping(config: Config) -> ServerStatus:
    """Asks a server whether it accepts connections. This doesn't log in, so it needs no valid user or password.

    Args:
        config: The settings. Set `connect_timeout` to limit how long this waits.

    Returns:
        The server's status.
    """
    return ping(config.conninfo())
