# Plan: COPY in, COPY out

Covers the `copy-in` and `copy-out` entries of [FUTURE.md](../FUTURE.md). Two steps, each its own pull request.

Facts marked **[tested]** were checked with small programs against libpq and Postgres 18.4 and Mojo 1.3. The rest is design.

## What users will write

```mojo
# COPY in: finishes at the end of the block. If the block raises, nothing is loaded.
with db.copy_in("COPY users (id, name) FROM STDIN") as copy:
    copy.write_row((1, "Alice"))
    copy.write_row((2, None))
print(db.changes())

# COPY out
with db.copy_out("COPY users TO STDOUT") as copy:
    for data in copy:                    # List[Byte], one row as the server sent it
        file.write_bytes(data)
    # or: copy.read_row() -> Optional[List[Optional[String]]]
```

`Transaction` and `Savepoint` get `copy_in` and `copy_out` too. `execute()` and `execute_batch()` keep refusing COPY, with a message that names the new methods.

## Decisions to confirm

The plan assumes the first option in each.

1. **A `copy_in` block finishes by itself when it ends normally**, as in psycopg. The alternative is an explicit `copy.finish()`, like `tx.commit()`. That is more consistent within zou, but forgetting it silently loads nothing. Note that `return` or `break` inside the block also counts as ending normally.
2. **COPY rows are untyped.** `read_row()` returns text, because COPY doesn't send column types. For typed rows, `stream()` is the better tool.

## Findings that shape the design

| Finding | Consequence |
|---|---|
| Running another command during COPY in aborts the COPY, while the other command succeeds. **[tested]** | `check_idle()` must refuse it. |
| `PQtransactionStatus` is `ACTIVE` during COPY and until the last result has been read. **[tested for COPY]** | The guard needs no state of its own that could go stale. |
| A `for` loop can't raise. | The `with` block must report the error, so `__exit__` calls the check. |
| `__exit__` runs on normal exit, `break`, `return` and errors, and can raise. It needs `__enter__` to return a copyable handle, not `self`. **[tested]** | The shape of both APIs. The one for errors must be `__exit__[E: AnyType](mut self, error: E) -> Bool`: with another bound on `E`, the compiler silently calls the one without arguments, so an aborted copy would be *finished* **[tested]**. |
| Mojo destroys values after their last use, and an origin doesn't keep alive what its value points to. **[tested]** | A copy from `tx` must carry the origins of both `tx` and the connection: `origin_of(self, self.conn[])`. With only the first, the connection was closed while in use. |
| One `PQputCopyData` per row is as fast as batches of 8 KB, because libpq buffers. **[tested]** | No buffering layer in zou. |
| `PQgetResult` returns `COPY_OUT` forever until the data has been read. **[tested]** | Ending a copy out must read `PQgetCopyData` to the end first, or it loops endlessly. |
| A bad row in COPY in is only reported at the end; 3 million more rows were accepted after it. **[tested]** | Document it. `PostgresError.context` has the line number. |

## Groundwork that exists

Built with `stream()`; use it as it is.

- `InnerConnection`: `check_idle()`, `next_result()`, `end_results()`, `discard_results()`, `interrupt()`, and closing dropped statements afterwards (`_pending_close`). `is_busy()` is also true during COPY.
- `discard_results()` would loop forever during COPY OUT (see the findings), and `interrupt()` calls it. Teach it about COPY first.
- `zou/stream.mojo` is the pattern to follow: comparing `interruptions`, the destructor, and `_rebind_origin`.
- `PostgresError.context`, for the line number of a bad COPY row.
- Reword the message of `check_idle()`, which only mentions streams.

## Step 1: bindings and COPY in

**Bindings**: `PQputCopyData`, `PQputCopyEnd`, `PQgetCopyData`, `PQbinaryTuples`.

**`zou/copy.mojo`**: `CopyIn[origin]`.

**Starting**: send through `exec_params` without parameters, which makes the server reject multiple statements. The status must be `COPY_IN`; keep the column count (`PQnfields`) **[tested]** and whether the format is binary.
- Before sending, check that the first keyword is `COPY`, skipping comments with the scanner in `zou/placeholder.mojo`. Otherwise `copy_in("DELETE FROM t")` would run before failing.
- Send the SQL as written. COPY takes no parameters, so placeholders aren't rewritten.

**Writing**
- `write(data: Span[Byte])` sends data that is already formatted, in any COPY format.
- `write_row(row)` takes a tuple (mixed types, `None` allowed), `List` or `Array`, and writes the default text format.
  - Compare the number of values with the column count, and raise `InvalidParameterCountError` right away.
  - Values go through `ToSQL`. Move the conversion to text out of `Statement.bind_*` into one shared function, so COPY and parameters can't drift apart.
  - Escape backslash, tab, newline and carriage return. NULL is `\N`; an empty string is empty. `bytea` is `\x` plus hex, with its backslash escaped too. Refuse NUL bytes.
  - Build each row in a reused buffer and send it only when complete, so a value that fails to convert never sends half a row.
  - Raise if the format is binary. CSV or a custom delimiter can't be detected, so document that `write_row` needs the default format.

**Ending**
- Normal exit or `finish() -> Int64`: `PQputCopyEnd(NULL)`, read results to NULL, raise any error, set `changes()`. Calling it twice is harmless.
- Exception, `abort(reason)` or destructor: `PQputCopyEnd(reason)`. The server then answers with 57014 **[tested]**: expected, so ignore it, but raise anything else from `abort()`.

**Tests** (`test/test_copy.mojo`)
- Round trips: tab, newline, carriage return, backslash, the text `\N`, the text `\.`, empty string versus NULL, non-ASCII, `bytea`, every `ToSQL` type. Compare with the same values inserted through `execute`.
- An exception in the block loads nothing and reaches the caller unchanged; a value that fails to convert loads nothing.
- A bad row: raised at the end, with its line in `context`.
- Wrong number of values, zero rows, 100,000 rows, CSV through `write()`.
- Not a COPY, `TO STDOUT`, and two statements: refused, and nothing has run.
- Inside a transaction and a savepoint: a failed COPY in a savepoint can be rolled back.
- Another command during COPY raises 55006, and the COPY still completes.

## Step 2: COPY out

**`CopyOut[origin]`** in `zou/copy.mojo`. Starts like `CopyIn`, but the status must be `COPY_OUT`.

- `read() -> Optional[List[Byte]]` wraps `PQgetCopyData` and frees its buffer with `PQfreemem`. Iterating uses the same. In text format each buffer is one row; CSV and binary data also arrive in pieces that must be written out in order.
- `read_row()` splits a line at tabs, then undoes the escapes: `\N` for the whole field is NULL, and `\b`, `\f`, `\n`, `\r`, `\t`, `\v` and `\\` as documented. Default text format only, with the same limits as `write_row`.
- End of data: -1 means read results to NULL, which is where a server error appears **[tested]**; -2 is an error on the connection.
- Leaving early: read `PQgetCopyData` to the end, *then* `PQgetResult`. The order matters, see the findings.

**Tests**
- `copy_out` into `copy_in` through a second connection gives an identical table, using the difficult values from step 1.
- An error halfway (`COPY (SELECT 1/(5-g) ...) TO STDOUT`) is raised at the end of the block.
- `break` after one row of 100,000: finishes, and the connection works.
- CSV and binary through `read()`; `read_row()` refuses binary.
- Another command during the copy raises 55006, and the copy is still complete.

## For every step

- Export the new types in `zou/__init__.mojo`. Add the new test file to `test_package`: imports can behave differently in a precompiled package.
- README: a section per feature with a runnable example. An example in `examples/06_copy.mojo`; CHANGELOG; delete the entry from FUTURE.md; update the COPY line in CLAUDE.md.
- Run `pixi run all_tests`, `pixi run examples`, `pixi run lint_docs` and `pixi run -e lint check_imports`.

## Still uncertain

Mojo's cost per copied row. The timings above are from C.
