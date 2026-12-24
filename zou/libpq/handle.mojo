"""Loads libpq at runtime and caches its functions."""
from std import os
from std.ffi import RTLD, CompilationTarget, OwnedDLHandle, _DLCallable, c_char, c_int
from std.sys.defines import get_defined_string, is_defined
from zou.libpq.types import ImmExternalPointer, MutExternalPointer, Oid, PGcancelConn, PGconn, PGnotify, PGresult


def _find_libpq() raises -> String:
    """Locates libpq at runtime, when the path was not fixed at compile time with ``-D LIBPQ_PATH=...``.

    Checks, in order:

    1. The ``LIBPQ_PATH`` environment variable.
    2. ``$CONDA_PREFIX/lib/libpq.{dylib,so}``. ``pixi run`` sets ``CONDA_PREFIX`` to the project
       environment (``.pixi/envs/default``), so this finds the bundled library when running through pixi.

    Returns:
        The path to libpq.

    Raises:
        Error: If neither variable is set.
    """
    var path = os.getenv("LIBPQ_PATH")
    if path != "":
        return path

    var prefix = os.getenv("CONDA_PREFIX", "")
    if prefix != "":
        comptime if CompilationTarget.is_macos():
            return String(t"{prefix}/lib/libpq.dylib")
        else:
            return String(t"{prefix}/lib/libpq.so")
    raise Error(
        "The path to libpq is not set. Set it with the compilation variable `-D LIBPQ_PATH=/path/to/libpq.so` or the"
        " `LIBPQ_PATH` environment variable, or run through `pixi run` (or an activated conda environment with libpq"
        " installed) so that `$CONDA_PREFIX/lib` contains it."
    )


def _resolve[
    T: RegisterPassable
](ref lib: OwnedDLHandle, name: StaticString) raises -> _DLCallable[T, ImmUntrackedOrigin]:
    """Looks up a C function in libpq.

    The returned callable is tied to `lib` by origin. `libpq_handle` stores both the handle and every
    callable in the process-global binding, which is only freed at exit, so the callables can never
    outlive the handle; the origin is widened to untracked so they can be stored as fields.

    Parameters:
        T: The function's C return type.

    Args:
        lib: The loaded library.
        name: The C symbol name.

    Returns:
        A callable for the function.

    Raises:
        Error: If the library does not export the symbol.
    """
    return rebind[_DLCallable[T, ImmUntrackedOrigin]](lib.get_function[T](String(name)))


struct libpq_handle(Movable):
    """The loaded library and its function pointers.

    The functions are resolved once, in `__init__`: a `dlsym` lookup costs far more than most of the calls.
    """

    var lib: OwnedDLHandle
    """Handle to the dynamically loaded library."""
    var _PQconnectdbParams: _DLCallable[Optional[MutExternalPointer[PGconn]], ImmUntrackedOrigin]
    """Cached `PQconnectdbParams`."""
    var _PQfinish: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQfinish`."""
    var _PQstatus: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQstatus`."""
    var _PQtransactionStatus: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQtransactionStatus`."""
    var _PQerrorMessage: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQerrorMessage`."""
    var _PQserverVersion: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQserverVersion`."""
    var _PQlibVersion: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQlibVersion`."""
    var _PQdb: _DLCallable[Optional[ImmExternalPointer[c_char]], ImmUntrackedOrigin]
    """Cached `PQdb`."""
    var _PQsetNoticeReceiver: _DLCallable[Optional[MutExternalPointer[NoneType]], ImmUntrackedOrigin]
    """Cached `PQsetNoticeReceiver`."""
    var _PQexec: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQexec`."""
    var _PQexecParams: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQexecParams`."""
    var _PQprepare: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQprepare`."""
    var _PQexecPrepared: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQexecPrepared`."""
    var _PQdescribePrepared: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQdescribePrepared`."""
    var _PQclosePrepared: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQclosePrepared`."""
    var _PQsendQueryParams: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsendQueryParams`."""
    var _PQsendQueryPrepared: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsendQueryPrepared`."""
    var _PQsetChunkedRowsMode: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsetChunkedRowsMode`."""
    var _PQgetResult: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQgetResult`."""
    var _PQputCopyData: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQputCopyData`."""
    var _PQputCopyEnd: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQputCopyEnd`."""
    var _PQgetCopyData: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQgetCopyData`."""
    var _PQbinaryTuples: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQbinaryTuples`."""
    var _PQclear: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQclear`."""
    var _PQresultStatus: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQresultStatus`."""
    var _PQresultErrorMessage: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQresultErrorMessage`."""
    var _PQresultErrorField: _DLCallable[Optional[ImmExternalPointer[c_char]], ImmUntrackedOrigin]
    """Cached `PQresultErrorField`."""
    var _PQntuples: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQntuples`."""
    var _PQnfields: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQnfields`."""
    var _PQfname: _DLCallable[Optional[ImmExternalPointer[c_char]], ImmUntrackedOrigin]
    """Cached `PQfname`."""
    var _PQftype: _DLCallable[Oid, ImmUntrackedOrigin]
    """Cached `PQftype`."""
    var _PQgetvalue: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQgetvalue`."""
    var _PQgetisnull: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQgetisnull`."""
    var _PQgetlength: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQgetlength`."""
    var _PQcmdStatus: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQcmdStatus`."""
    var _PQcmdTuples: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQcmdTuples`."""
    var _PQunescapeBytea: _DLCallable[Optional[MutExternalPointer[Byte]], ImmUntrackedOrigin]
    """Cached `PQunescapeBytea`."""
    var _PQfreemem: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQfreemem`."""
    var _PQreset: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQreset`."""
    var _PQpingParams: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQpingParams`."""
    var _PQsocket: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsocket`."""
    var _PQconsumeInput: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQconsumeInput`."""
    var _PQnotifies: _DLCallable[Optional[MutExternalPointer[PGnotify]], ImmUntrackedOrigin]
    """Cached `PQnotifies`."""
    var _PQsocketPoll: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsocketPoll`."""
    var _PQgetCurrentTimeUSec: _DLCallable[Int64, ImmUntrackedOrigin]
    """Cached `PQgetCurrentTimeUSec`."""
    var _PQcancelCreate: _DLCallable[Optional[MutExternalPointer[PGcancelConn]], ImmUntrackedOrigin]
    """Cached `PQcancelCreate`."""
    var _PQcancelBlocking: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQcancelBlocking`."""
    var _PQcancelStatus: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQcancelStatus`."""
    var _PQcancelErrorMessage: _DLCallable[ImmExternalPointer[c_char], ImmUntrackedOrigin]
    """Cached `PQcancelErrorMessage`."""
    var _PQcancelReset: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQcancelReset`."""
    var _PQcancelFinish: _DLCallable[NoneType, ImmUntrackedOrigin]
    """Cached `PQcancelFinish`."""
    var _PQclosePortal: _DLCallable[Optional[MutExternalPointer[PGresult]], ImmUntrackedOrigin]
    """Cached `PQclosePortal`."""
    var _PQsendPrepare: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsendPrepare`."""
    var _PQenterPipelineMode: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQenterPipelineMode`."""
    var _PQexitPipelineMode: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQexitPipelineMode`."""
    var _PQpipelineSync: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQpipelineSync`."""
    var _PQpipelineStatus: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQpipelineStatus`."""
    var _PQconnectStartParams: _DLCallable[Optional[MutExternalPointer[PGconn]], ImmUntrackedOrigin]
    """Cached `PQconnectStartParams`."""
    var _PQconnectPoll: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQconnectPoll`."""
    var _PQisBusy: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQisBusy`."""
    var _PQflush: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQflush`."""
    var _PQsetnonblocking: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQsetnonblocking`."""
    var _PQftable: _DLCallable[Oid, ImmUntrackedOrigin]
    """Cached `PQftable`."""
    var _PQftablecol: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQftablecol`."""
    var _PQfmod: _DLCallable[c_int, ImmUntrackedOrigin]
    """Cached `PQfmod`."""

    def __init__(out self):
        """Loads libpq and resolves every function, aborting if that fails."""
        try:
            comptime if is_defined["LIBPQ_PATH"]():
                self.lib = OwnedDLHandle(get_defined_string["LIBPQ_PATH"](), RTLD.LAZY)
            else:
                self.lib = OwnedDLHandle(_find_libpq(), RTLD.LAZY)

            self._PQconnectdbParams = _resolve[Optional[MutExternalPointer[PGconn]]](self.lib, "PQconnectdbParams")
            self._PQfinish = _resolve[NoneType](self.lib, "PQfinish")
            self._PQstatus = _resolve[c_int](self.lib, "PQstatus")
            self._PQtransactionStatus = _resolve[c_int](self.lib, "PQtransactionStatus")
            self._PQerrorMessage = _resolve[ImmExternalPointer[c_char]](self.lib, "PQerrorMessage")
            self._PQserverVersion = _resolve[c_int](self.lib, "PQserverVersion")
            self._PQlibVersion = _resolve[c_int](self.lib, "PQlibVersion")
            self._PQdb = _resolve[Optional[ImmExternalPointer[c_char]]](self.lib, "PQdb")
            self._PQsetNoticeReceiver = _resolve[Optional[MutExternalPointer[NoneType]]](
                self.lib, "PQsetNoticeReceiver"
            )
            self._PQexec = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQexec")
            self._PQexecParams = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQexecParams")
            self._PQprepare = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQprepare")
            self._PQexecPrepared = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQexecPrepared")
            self._PQdescribePrepared = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQdescribePrepared")
            self._PQclosePrepared = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQclosePrepared")
            self._PQsendQueryParams = _resolve[c_int](self.lib, "PQsendQueryParams")
            self._PQsendQueryPrepared = _resolve[c_int](self.lib, "PQsendQueryPrepared")
            self._PQsetChunkedRowsMode = _resolve[c_int](self.lib, "PQsetChunkedRowsMode")
            self._PQgetResult = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQgetResult")
            self._PQputCopyData = _resolve[c_int](self.lib, "PQputCopyData")
            self._PQputCopyEnd = _resolve[c_int](self.lib, "PQputCopyEnd")
            self._PQgetCopyData = _resolve[c_int](self.lib, "PQgetCopyData")
            self._PQbinaryTuples = _resolve[c_int](self.lib, "PQbinaryTuples")
            self._PQclear = _resolve[NoneType](self.lib, "PQclear")
            self._PQresultStatus = _resolve[c_int](self.lib, "PQresultStatus")
            self._PQresultErrorMessage = _resolve[ImmExternalPointer[c_char]](self.lib, "PQresultErrorMessage")
            self._PQresultErrorField = _resolve[Optional[ImmExternalPointer[c_char]]](self.lib, "PQresultErrorField")
            self._PQntuples = _resolve[c_int](self.lib, "PQntuples")
            self._PQnfields = _resolve[c_int](self.lib, "PQnfields")
            self._PQfname = _resolve[Optional[ImmExternalPointer[c_char]]](self.lib, "PQfname")
            self._PQftype = _resolve[Oid](self.lib, "PQftype")
            self._PQgetvalue = _resolve[ImmExternalPointer[c_char]](self.lib, "PQgetvalue")
            self._PQgetisnull = _resolve[c_int](self.lib, "PQgetisnull")
            self._PQgetlength = _resolve[c_int](self.lib, "PQgetlength")
            self._PQcmdStatus = _resolve[ImmExternalPointer[c_char]](self.lib, "PQcmdStatus")
            self._PQcmdTuples = _resolve[ImmExternalPointer[c_char]](self.lib, "PQcmdTuples")
            self._PQunescapeBytea = _resolve[Optional[MutExternalPointer[Byte]]](self.lib, "PQunescapeBytea")
            self._PQfreemem = _resolve[NoneType](self.lib, "PQfreemem")
            self._PQreset = _resolve[NoneType](self.lib, "PQreset")
            self._PQpingParams = _resolve[c_int](self.lib, "PQpingParams")
            self._PQsocket = _resolve[c_int](self.lib, "PQsocket")
            self._PQconsumeInput = _resolve[c_int](self.lib, "PQconsumeInput")
            self._PQnotifies = _resolve[Optional[MutExternalPointer[PGnotify]]](self.lib, "PQnotifies")
            self._PQsocketPoll = _resolve[c_int](self.lib, "PQsocketPoll")
            self._PQgetCurrentTimeUSec = _resolve[Int64](self.lib, "PQgetCurrentTimeUSec")
            self._PQcancelCreate = _resolve[Optional[MutExternalPointer[PGcancelConn]]](self.lib, "PQcancelCreate")
            self._PQcancelBlocking = _resolve[c_int](self.lib, "PQcancelBlocking")
            self._PQcancelStatus = _resolve[c_int](self.lib, "PQcancelStatus")
            self._PQcancelErrorMessage = _resolve[ImmExternalPointer[c_char]](self.lib, "PQcancelErrorMessage")
            self._PQcancelReset = _resolve[NoneType](self.lib, "PQcancelReset")
            self._PQcancelFinish = _resolve[NoneType](self.lib, "PQcancelFinish")
            self._PQclosePortal = _resolve[Optional[MutExternalPointer[PGresult]]](self.lib, "PQclosePortal")
            self._PQsendPrepare = _resolve[c_int](self.lib, "PQsendPrepare")
            self._PQenterPipelineMode = _resolve[c_int](self.lib, "PQenterPipelineMode")
            self._PQexitPipelineMode = _resolve[c_int](self.lib, "PQexitPipelineMode")
            self._PQpipelineSync = _resolve[c_int](self.lib, "PQpipelineSync")
            self._PQpipelineStatus = _resolve[c_int](self.lib, "PQpipelineStatus")
            self._PQconnectStartParams = _resolve[Optional[MutExternalPointer[PGconn]]](
                self.lib, "PQconnectStartParams"
            )
            self._PQconnectPoll = _resolve[c_int](self.lib, "PQconnectPoll")
            self._PQisBusy = _resolve[c_int](self.lib, "PQisBusy")
            self._PQflush = _resolve[c_int](self.lib, "PQflush")
            self._PQsetnonblocking = _resolve[c_int](self.lib, "PQsetnonblocking")
            self._PQftable = _resolve[Oid](self.lib, "PQftable")
            self._PQftablecol = _resolve[c_int](self.lib, "PQftablecol")
            self._PQfmod = _resolve[c_int](self.lib, "PQfmod")
        except e:
            os.abort(String(t"Failed to load libpq (17 or newer is required): {e}"))
