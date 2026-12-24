"""Messages that connections send each other with `NOTIFY`."""
from zou.libpq.types import MutExternalPointer, PGnotify
from zou.util import _c_string


struct Notification(Copyable, Writable):
    """A message sent with `Connection.notify()`, or with `NOTIFY` in SQL."""

    var channel: String
    """The channel it was sent to."""
    var payload: String
    """The message; empty if there is none."""
    var pid: Int
    """The process ID of the server process that sent it. A connection's own is `SELECT pg_backend_pid()`."""

    def __init__(out self, notify: MutExternalPointer[PGnotify]):
        """Copies a notification.

        Args:
            notify: The notification from libpq.
        """
        self.channel = String(_c_string(notify[].relname))
        self.payload = String(_c_string(notify[].extra))
        self.pid = Int(notify[].be_pid)
