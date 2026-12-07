#!/usr/bin/env bash
# Checks that the vendored SQLite (Sources/CSQLiteVendored) is byte for byte the
# upstream amalgamation. With --update, copies the upstream files in instead.
set -euo pipefail
cd "$(dirname "$0")/.."
year=2026
version=3540000
url="https://sqlite.org/$year/sqlite-amalgamation-$version.zip"
dir="Sources/CSQLiteVendored"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
curl -fsSL --retry 3 -o "$scratch/sqlite.zip" "$url"
python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$scratch/sqlite.zip" "$scratch"
src="$scratch/sqlite-amalgamation-$version"

if [[ "${1:-}" == "--update" ]]; then
  cp "$src/sqlite3.c" "$dir/sqlite3.c"
  cp "$src/sqlite3.h" "$dir/include/sqlite3.h"
  sha256sum "$dir/sqlite3.c" "$dir/include/sqlite3.h"
  exit 0
fi

status=0
for pair in "sqlite3.c:$dir/sqlite3.c" "sqlite3.h:$dir/include/sqlite3.h"; do
  if cmp -s "$src/${pair%%:*}" "${pair#*:}"; then
    echo "vendored ${pair#*:} matches $url"
  else
    echo "vendored ${pair#*:} differs from $url"
    status=1
  fi
done
exit $status
