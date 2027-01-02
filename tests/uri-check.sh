#!/usr/bin/env bash
# Export must not depend on SQLite's URI filename setting. This library is built
# with it on, so preloaded constructors turn it off, in one case for good.
set -euo pipefail
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
config() { printf '{"ledger":"%s","names":["Fixture"],"sources":[]}' "$1" > auditor.json; }
for initialize in '' 'sqlite3_initialize();'; do
  gcc -shared -fPIC -x c -o plain.so - -lsqlite3 <<C
#include <sqlite3.h>
__attribute__((constructor)) static void plain(void) { sqlite3_config(SQLITE_CONFIG_URI, 0); $initialize }
C
  plain() { LD_PRELOAD=$dir/plain.so "$@"; }
  # Without the setting, SQLite takes the whole URI as an ordinary filename.
  plain python3 -c "import sqlite3; sqlite3.connect('file:probe?mode=ro').execute('create table t (x)')"
  rm 'file:probe?mode=ro'
  # Such a name could then be created for real, since its folders exist.
  mkdir -p "file:$dir"
  for ledger in ledger.db 'odd %?#&=.db' 'Zλ雪.db'; do
    config "$ledger"
    plain /tmp/auditor scan
    before=$(sha256sum < "$ledger")
    plain /tmp/auditor export
    test "$(sqlite3 snapshot.sqlite 'PRAGMA integrity_check')" = ok
    test -s summary.json
    test "$(sha256sum < "$ledger")" = "$before"
  done
  # Write-ahead logging opens a second connection.
  sqlite3 "$ledger" 'PRAGMA journal_mode=wal'
  plain /tmp/auditor export
  # A missing ledger is never created, and the last export survives.
  outputs=$(sha256sum snapshot.sqlite summary.json)
  config missing.db
  if plain /tmp/auditor export 2>error; then exit 1; fi
  test -s error && test ! -e missing.db
  test "$(sha256sum snapshot.sqlite summary.json)" = "$outputs"
  test -z "$(find . -name '*mode=*')"
  test -z "$(find "file:$dir" -type f)"
  rm -rf -- *
done
