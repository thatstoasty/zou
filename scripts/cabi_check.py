#!/usr/bin/env python3
"""Check the constants in zou/libpq/types.mojo against the installed libpq headers.

Turns every integer `comptime NAME: c_int = VALUE` in that file into a C `_Static_assert` on the header's value for
NAME, and compiles the result. The size of `Oid` and the layout of `PGnotify` are checked too, as is `PQclosePrepared`, the newest function zou calls.

Usage:
    pixi run cabi_check
    python3 scripts/cabi_check.py --include /usr/include/postgresql

Exits 1 if anything differs.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TYPES = ROOT / "zou" / "libpq" / "types.mojo"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    default = Path(os.environ.get("CONDA_PREFIX", ROOT / ".pixi/envs/default")) / "include"
    parser.add_argument("--include", type=Path, default=default, help="directory of libpq-fe.h (default: %(default)s)")
    args = parser.parse_args()
    if not (args.include / "libpq-fe.h").exists():
        print(f"no libpq-fe.h in {args.include}", file=sys.stderr)
        return 1

    constants = re.findall(r"^comptime (\w+): c_int = (-?\d+)", TYPES.read_text(), re.MULTILINE)
    if not constants:
        print(f"no constants found in {TYPES}", file=sys.stderr)
        return 1
    source = ["#include <stddef.h>", "#include <libpq-fe.h>", '_Static_assert(sizeof(Oid) == 4, "sizeof(Oid)");']
    # The layout Mojo gives the struct `PGnotify` in that file.
    for field, offset in ("relname", 0), ("be_pid", 8), ("extra", 16):
        source.append(f'_Static_assert(offsetof(PGnotify, {field}) == {offset}, "offsetof(PGnotify, {field})");')
    source += [f'_Static_assert({name} == {value}, "{name} is not {value}");' for name, value in constants]
    source.append("void *newest_function(void) { return (void *)PQclosePrepared; }")

    cc = os.environ.get("CC") or shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
    if cc is None:
        print("no C compiler found; set CC", file=sys.stderr)
        return 1
    command = [cc, "-std=c11", "-fsyntax-only", "-Werror=implicit-function-declaration", "-I", str(args.include), "-x", "c", "-"]
    result = subprocess.run(command, input="\n".join(source), text=True, capture_output=True)
    if result.returncode != 0:
        print(result.stderr, file=sys.stderr)
        return 1
    print(f"{len(constants)} constants match {args.include / 'libpq-fe.h'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
