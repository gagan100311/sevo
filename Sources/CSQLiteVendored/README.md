# Vendored SQLite

The SQLite amalgamation, unmodified, compiled into OpStorage where there is no system
SQLite to link (Windows). macOS and Linux use the system library (`Sources/CSQLite3`).

| | |
| --- | --- |
| Version | 3.54.0 |
| Source id | 2026-10-09 15:46:58 be8d059e9a49089ab2dce5ed26dd87aaf598fdc5fbe0b107c0dd758464bcd5e3 |
| Upstream | https://sqlite.org/2026/sqlite-amalgamation-3540000.zip |
| Licence | Public domain (SQLite blessing); recorded in `third_party/components.json` |
| `sqlite3.c` SHA-256 | 2da161e310ef0aba3465f22a4d12b8a43723236f0942fa76e8aac523c3317243 |
| `include/sqlite3.h` SHA-256 | cd20a2877bc82b94e36c1093b727dd87cfa3c1d581aac6e240925535cbd90166 |

`scripts/check_vendored_sqlite.sh` downloads the upstream zip and checks both files
byte for byte; CI runs it. To update: change the version and zip URL in that script,
run it with `--update`, then update this table and the registry entry.

Compile options are in `Package.swift` (target `CSQLiteVendored`): no extension
loading, double-quoted strings are identifiers only (`SQLITE_DQS=0`), no shared
cache or deprecated APIs, thread-safe (serialized), math functions on.
