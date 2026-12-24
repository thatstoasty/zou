#!/usr/bin/env python3
"""Run a command against a throwaway PostgreSQL server.

Creates a database cluster in a temporary directory, starts a server on a Unix socket there (no TCP
port, so it can't clash with a server you already run), and runs the command with `PGHOST`, `PGUSER`
and `PGDATABASE` pointing at it. libpq reads those, so `Connection.open()` connects without arguments.
The server is stopped and its files deleted afterwards. Exits with the command's exit code.

If `ZOU_TEST_DATABASE_URL` is set, nothing is started: the command runs with the environment
variables unchanged, and the tests connect to that URL.

Usage:
    python3 scripts/with_postgres.py COMMAND [ARG ...]
"""

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

# A socket path has to fit in `sockaddr_un.sun_path`: 104 bytes on macOS, 108 on Linux.
MAX_SOCKET_DIR = 80


def run_quiet(args: list[str]) -> None:
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise SystemExit(f"{args[0]} failed:\n{result.stdout}")


def main() -> int:
    command = sys.argv[1:]
    if not command:
        print(__doc__, file=sys.stderr)
        return 2
    if os.environ.get("ZOU_TEST_DATABASE_URL"):
        return subprocess.run(command).returncode

    base = Path(tempfile.mkdtemp(prefix="zou-pg-"))
    if len(str(base)) > MAX_SOCKET_DIR:
        base.rmdir()
        base = Path(tempfile.mkdtemp(prefix="zou-pg-", dir="/tmp"))
    data, log = base / "data", base / "log"
    try:
        run_quiet(["initdb", "-D", str(data), "-U", "postgres", "-A", "trust", "-E", "UTF8", "--no-locale", "--no-sync"])
        options = f"-c listen_addresses='' -c unix_socket_directories='{base}' -c fsync=off"
        # `-l` keeps the server from holding on to our stdout.
        start = ["pg_ctl", "-D", str(data), "-l", str(log), "-o", options, "-w", "start"]
        if subprocess.run(start, stdout=subprocess.DEVNULL).returncode:
            print(log.read_text() if log.exists() else "the server did not start", file=sys.stderr)
            return 1
        # Drop inherited PG* settings, such as PGPORT or PGSERVICE, that would point elsewhere.
        env = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
        env.update(PGHOST=str(base), PGUSER="postgres", PGDATABASE="postgres")
        try:
            return subprocess.run(command, env=env).returncode
        finally:
            run_quiet(["pg_ctl", "-D", str(data), "-m", "immediate", "-w", "stop"])
    finally:
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
