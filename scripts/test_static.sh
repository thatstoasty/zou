#!/bin/sh
# Build tests with libpq linked statically (`-D LIBPQ_STATIC`) and run them. Run it through scripts/with_postgres.py.
#
# `mojo run` can't link an archive, so each test is built first. The programs run without CONDA_PREFIX and LIBPQ_PATH:
# a call that still loaded libpq at runtime would abort.
#
# Usage: scripts/test_static.sh [test/test_x.mojo ...]     (default: every test)
#
# LIBPQ_STATIC_LIBS replaces the archives and what they need. By default, that is conda-forge's libpq, which needs the
# shared libraries of OpenSSL, Kerberos and LDAP. A libpq configured without these needs only its own three archives.
# JOBS is how many tests to build and run at once, 4 by default.
set -eu

out=build/test-static
mkdir -p "$out"
if [ -z "${LIBPQ_STATIC_LIBS:-}" ]; then
    lib="${CONDA_PREFIX:?run this through pixi, or set LIBPQ_STATIC_LIBS}/lib"
    LIBPQ_STATIC_LIBS="$lib/libpq.a $lib/libpgcommon_shlib.a $lib/libpgport_shlib.a -L$lib -lssl -lcrypto -lgssapi_krb5 -lldap"
    [ "$(uname -s)" = Linux ] && LIBPQ_STATIC_LIBS="$LIBPQ_STATIC_LIBS -lm -lpthread"
fi
flags=""
for word in $LIBPQ_STATIC_LIBS; do
    flags="$flags -Xlinker $word"
done
export out flags

[ $# -gt 0 ] || set -- test/test_*.mojo
printf '%s\n' "$@" | xargs -P "${JOBS:-4}" -n 1 sh -c '
    name="$(basename "$1" .mojo)"
    if mojo build -D LIBPQ_STATIC -D ASSERT=all -I . -I test "$1" -o "$out/$name" $flags >"$out/$name.log" 2>&1 &&
        env -u CONDA_PREFIX -u LIBPQ_PATH "$out/$name" >>"$out/$name.log" 2>&1
    then
        echo "passed: $name"
    else
        echo "FAILED: $name"
        cat "$out/$name.log"
        exit 1
    fi
' sh
