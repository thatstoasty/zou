# Changelog

All notable changes to `zou` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the version is below 1.0.0, minor releases may contain breaking changes;
these are listed under **Breaking** in each release.

## [0.1.0] - Unreleased

Requires Mojo 1.3.0 and libpq 17.

### Added

- `Connection`, `Statement`, `Row` and the row iterators, with the same API as `slight` where Postgres allows it.
- `$1`, `?1` and `:name` placeholders.
- Transactions with isolation levels, and nested savepoints.
- A prepared statement cache.
- `stream()`, for results larger than memory.
- `copy_in()` and `copy_out()`, for bulk loading and exporting.
- `ZouError` and `SqlState`.
