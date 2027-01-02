#!/usr/bin/env bash
# Export must work where SQLite leaves URI filenames off. This library is built
# with them on, so a preloaded constructor restores the upstream default.
set -euo pipefail
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
gcc -shared -fPIC -x c -o plain.so - -lsqlite3 <<'C'
#include <sqlite3.h>
__attribute__((constructor)) static void plain(void) { sqlite3_config(SQLITE_CONFIG_URI, 0); }
C
# Without the setting, SQLite takes the whole URI as an ordinary filename.
LD_PRELOAD=$PWD/plain.so python3 -c "import sqlite3; sqlite3.connect('file:probe?mode=ro').execute('create table t (x)')"
test -f 'file:probe?mode=ro'
plain() { LD_PRELOAD=$dir/plain.so /tmp/auditor "$@"; }
config() { printf '{"ledger":"%s","names":["Fixture"],"sources":[]}' "$1" > auditor.json; }
for ledger in ledger.db 'odd %?#&=.db'; do
  config "$ledger"
  plain scan
  before=$(sha256sum < "$ledger")
  plain export
  test "$(sqlite3 snapshot.sqlite 'PRAGMA integrity_check')" = ok
  test -s summary.json
  test "$(sha256sum < "$ledger")" = "$before"
  rm snapshot.sqlite summary.json
done
# Export still never creates a ledger.
config missing.db
if plain export 2>error; then exit 1; fi
test ! -e missing.db && test ! -e snapshot.sqlite && test ! -e summary.json
test "$(find . -name '*mode=*' | wc -l)" = 1
