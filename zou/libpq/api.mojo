"""The process-global libpq handle."""
from std.ffi import _get_global
from std.memory.alloc import unsafe_alloc
from zou.libpq.handle import libpq_handle
from zou.libpq.types import LIBPQ_LINK_STATIC, MutExternalPointer


def _init_global() -> Optional[MutExternalPointer[NoneType]]:
    var ptr = unsafe_alloc[libpq_handle](1)
    ptr.unsafe_write(libpq_handle())
    return ptr.unsafe_bitcast[NoneType]()


def _destroy_global(lib: Optional[MutExternalPointer[NoneType]]):
    if lib:
        var p = lib.value().unsafe_bitcast[libpq_handle]()
        p.unsafe_deinit_pointee()
        p.unsafe_free()


@always_inline
def libpq() -> ref[MutUntrackedOrigin] libpq_handle:
    """Returns the global libpq handle, loading the library on first use.

    DO NOT FREE THE POINTER MANUALLY. It will be freed automatically on program exit.

    Returns:
        A reference to the global handle.
    """
    comptime assert (
        not LIBPQ_LINK_STATIC
    ), "libpq() loads the library at runtime and must not be used with -D LIBPQ_STATIC; use external_call instead"
    return _get_global["zou_libpq", _init_global, _destroy_global]().value().unsafe_bitcast[libpq_handle]()[]
