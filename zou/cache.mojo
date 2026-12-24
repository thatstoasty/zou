"""Prepared statement cache used by `Connection.prepare_cached()`."""
from zou.inner_connection import InnerConnection
from zou.placeholder import PlaceholderStyle
from zou.raw_statement import RawStatement


comptime DEFAULT_STATEMENT_CACHE_CAPACITY = 16
"""The number of statements a new connection's cache holds before evicting the least recently used one."""


struct _CacheEntry(not Deinitable else "_CacheEntry must be explicitly destroyed. Use finalize()."):
    """A cached statement and the SQL text it was prepared from."""

    var key: String
    """The trimmed SQL text the statement was prepared from."""
    var stmt: RawStatement
    """The cached statement, with its bindings cleared."""

    def __init__(out self, var key: String, var stmt: RawStatement):
        """Creates a cache entry.

        Args:
            key: The trimmed SQL text the statement was prepared from.
            stmt: The statement to cache.
        """
        self.key = key^
        self.stmt = stmt^

    def into_statement(deinit self) -> RawStatement:
        """Consumes the entry and returns its statement.

        Returns:
            The cached statement.
        """
        return self.stmt^

    def finalize(deinit self, mut conn: InnerConnection):
        """Closes the cached statement on the server. An error means the connection is gone, and is ignored.

        Args:
            conn: The connection the statement belongs to.
        """
        _finalize_quietly(self.stmt^, conn)

    def forget(deinit self):
        """Drops the cached statement without telling the server."""
        self.stmt^.forget()


def _finalize_quietly(var stmt: RawStatement, mut conn: InnerConnection):
    try:
        stmt^.finalize(conn)
    except:
        pass


def _forget_entry(var entry: _CacheEntry):
    """Forgets a cache entry. Passed to `List.deinit_with()`.

    Args:
        entry: The entry to forget.
    """
    entry^.forget()


struct StatementCache(not Deinitable else "StatementCache must be explicitly destroyed. Use forget().", Sized):
    """A least-recently-used cache of prepared statements, keyed by SQL text.

    Statements are taken out of the cache while in use and put back when the
    `Statement` that owns them is dropped, so the cache only ever holds idle
    statements. Lookup is a linear scan, which is fast at the small capacities
    a statement cache is meant for.
    """

    var entries: List[_CacheEntry]
    """Idle cached statements, least recently used first."""
    var capacity: Int
    """The maximum number of statements to keep. Zero disables caching."""

    def __init__(out self, capacity: Int = DEFAULT_STATEMENT_CACHE_CAPACITY):
        """Creates an empty cache.

        Args:
            capacity: The maximum number of statements to keep.
        """
        self.entries = List[_CacheEntry]()
        self.capacity = max(capacity, 0)

    def __len__(self) -> Int:
        """Returns the number of idle statements in the cache.

        Returns:
            The number of cached statements.
        """
        return len(self.entries)

    def find(self, key: StringSpan, style: PlaceholderStyle) -> Optional[Int]:
        """Returns the position of the cached statement for `key`, if there is one.

        Args:
            key: The trimmed SQL text to look up.
            style: How its placeholders are written, which can change what the text means.

        Returns:
            The entry's index, or `None` on a cache miss.
        """
        # Search from the back: recently used statements are the most likely to be reused.
        for i in reversed(range(len(self.entries))):
            if self.entries[i].key == key and self.entries[i].stmt.parsed.style == style:
                return i
        return None

    def take(mut self, index: Int) -> RawStatement:
        """Removes the entry at `index` (from `find()`) and returns its statement.

        Args:
            index: The entry's index.

        Returns:
            The cached statement.
        """
        return self.entries.pop(index).into_statement()

    def put(mut self, var key: String, var stmt: RawStatement, mut conn: InnerConnection):
        """Clears the bindings of `stmt` and stores it as the most recently used entry.

        If a statement with the same key is already cached (because two copies of
        the same SQL were in use at once), the older one is finalized. If the cache
        is over capacity afterwards, the least recently used statements are finalized.

        Args:
            key: The trimmed SQL text the statement was prepared from.
            stmt: The statement to cache.
            conn: The connection the statements belong to.
        """
        if self.capacity == 0:
            _finalize_quietly(stmt^, conn)
            return

        stmt.clear_bindings()

        for i in range(len(self.entries)):
            if self.entries[i].key == key and self.entries[i].stmt.parsed.style == stmt.parsed.style:
                self.entries.pop(i).finalize(conn)
                break

        self.entries.append(_CacheEntry(key^, stmt^))
        self._evict(conn)

    def set_capacity(mut self, capacity: Int, mut conn: InnerConnection):
        """Changes the maximum number of cached statements, evicting the least recently used ones if needed.

        Args:
            capacity: The new capacity. Zero disables caching.
            conn: The connection the statements belong to.
        """
        self.capacity = max(capacity, 0)
        self._evict(conn)

    def flush(mut self, mut conn: InnerConnection):
        """Finalizes every cached statement, leaving the cache empty but usable.

        Args:
            conn: The connection the statements belong to.
        """
        while len(self.entries) > 0:
            self.entries.pop().finalize(conn)

    def clear(mut self):
        """Empties the cache without closing its statements on the server, where they no longer exist."""
        while len(self.entries) > 0:
            self.entries.pop().forget()

    def forget(deinit self):
        """Destroys the cache without closing its statements on the server, which does so when the connection ends."""
        self.entries^.deinit_with(_forget_entry)

    def _evict(mut self, mut conn: InnerConnection):
        """Finalizes least recently used statements until the cache is within capacity."""
        while len(self.entries) > self.capacity:
            self.entries.pop(0).finalize(conn)
