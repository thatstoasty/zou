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
| [types-datetime-uuid-json](#types-datetime-uuid-json) | Date, time, uuid and json types | M | High | |

---

## types-datetime-uuid-json

- **Goal**: read and write `date`, `time`, `timestamp`, `timestamptz`, `interval`, `uuid`, `json` and `jsonb` as something better than `String`.
- **API**: **Decide** which Mojo types to use: new structs in `zou/types/`, or a third-party package. `FromSQL`/`ToSQL` extensions are enough to plug them in.
- **libpq**: none.
- **Touches**: `zou/oid.mojo`, `zou/enums.mojo`, `zou/types/`.
- **Pitfalls**:
  - The text form depends on the `DateStyle` and `IntervalStyle` settings. Either parse only ISO and set it when connecting, or raise on anything else.
  - `timestamptz` is printed in the session's `TimeZone` with an offset that can include minutes and seconds.
  - Timestamps can be `infinity`, `-infinity` or BC; years can exceed 9999.
  - `json` keeps the text exactly; `jsonb` normalizes it.
  - Reading these as `String` works today and must keep working.
- **Tests**: round trips, the edge cases above, and a session with a different time zone.
