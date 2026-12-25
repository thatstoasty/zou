# Future enhancements

Features left out of the first version, written so that Claude (or anyone) can turn an entry into a plan without rediscovering the background. Read [CLAUDE.md](CLAUDE.md) first for the architecture.

**How to use this file**

- Each entry has the same fields. *Goal*: what a user gains. *API*: a starting point, not a commitment. *libpq*: functions to bind; none are bound yet unless noted. *Touches*: files likely to change. *Pitfalls*: what is easy to get wrong. *Tests*: what proves it works. *Depends on*: other entries by ID.
- Sizes: S is a few hours for a person, M a day or two, L more.
- Entries marked **Decide** have an open question for the maintainer. Ask before building.
- Signatures here were not compiled. libpq facts come from its documentation; check them against the [libpq manual](https://www.postgresql.org/docs/current/libpq.html) when planning.
- When a feature ships, delete its entry and add it to CHANGELOG.md and README.md.

## Index

| ID | Feature | Size | Priority | Depends on |
|---|---|---|---|---|
| [types-json](#types-json) | `json` and `jsonb` with EmberJson | S | Medium | |

---

## types-json

- **Goal**: read and write `json` and `jsonb` as an EmberJson `Value` or a struct, instead of a `String`.
- **API**: `Json[T]`, a struct with a `value: T` field that conforms to `FromSQL` and `ToSQL` with `emberjson.from_json[T]` and `to_json`. A prototype of it worked with structs, `emberjson.Value` and arrays of `Json[Value]`.
- **libpq**: none.
- **Touches**: a new package, or a new module and `pixi.toml`.
- **Decide**: where it lives. A module inside zou makes EmberJson a dependency for everyone: once zou is precompiled, `from zou import Connection` fails without it. A separate `zou_json` package in this repository avoids that, and worked precompiled. EmberJson 0.5.3 also requires exactly Mojo 1.3.0, so zou could only move to a new Mojo after it.
- **Pitfalls**:
  - Extensions don't work here: with Mojo 1.3.0, making `emberjson.Value` conform to `FromSQL` in an `__extension` doesn't compile. Hence the wrapper.
  - EmberJson reads numbers that don't fit in 64-bit integers as `Float64`, which rounds them, and raises for `1e400`. `jsonb` has arbitrary precision.
  - It raises for duplicate keys, which `json` allows.
  - A struct with fields that have a destructor, such as `String`, must be `Defaultable`.
  - JSON `null` is not SQL NULL, which needs `Optional[Json[T]]`.
  - `json` keeps the text exactly; `jsonb` normalizes it.
  - Reading these as `String` works today and must keep working.
- **Tests**: round trips, the edge cases above, and the precompiled package.
