#!/usr/bin/env bash
set -euo pipefail
. /work/toolchain.env
printf 'Verified Linux architecture: %s\n' "$(uname -m)"
grep -Fq "$(uname -m)" /work/docs/Release-Review.md
test "$(ghc --numeric-version)" = "$GHC_VERSION"
test "$(cabal --numeric-version)" = "$CABAL_VERSION"
test "$(pkg-config --modversion sqlite3)" = "$SQLITE_VERSION"
test "$(sqlite3 --version | cut -d' ' -f1)" = "$SQLITE_VERSION"
cp -a /work/app /work/src /work/test .
cabal build all
cabal test all
cabal run auditor -- --help | tee /tmp/main-help
cabal run auditor -- scan --help | tee /tmp/scan-help
cabal run auditor -- export --help | tee /tmp/export-help
grep -w scan /tmp/main-help
grep -w export /tmp/main-help
grep -F -- '--config' /tmp/scan-help
grep -F -- '--config' /tmp/export-help
cabal build exe:auditor --disable-executable-dynamic
install -Dm755 "$(cabal list-bin exe:auditor --disable-executable-dynamic)" "$HOME/.local/bin/auditor"
export PATH="$HOME/.local/bin:$PATH"
install -m755 "$HOME/.local/bin/auditor" /release/auditor-linux
ln -s "$HOME/.local/bin/auditor" /tmp/auditor
ldd /release/auditor-linux | tee /tmp/runtime-libs
if grep -E 'libHS|not found' /tmp/runtime-libs; then exit 1; fi
/release/auditor-linux --help
umask 077
mkdir /tmp/preservation
cd /tmp/preservation
cp /work/examples/auditor.json auditor.json
mkdir -p data repos/main
for args in 'unknown' 'scan --unknown-option' 'export --unknown-option' 'scan --config'; do
  if auditor $args >invalid.log 2>&1; then echo "Accepted invalid arguments $args"; exit 1; fi
  test -s invalid.log
done
git init -q -b main repos/main
cd repos/main
git config user.name 'Casey Example'
git config user.email casey@example.test
printf 'x = 1\ny = 2\n' > sample.py
git add sample.py
GIT_AUTHOR_DATE=2024-02-29T12:00:00Z GIT_COMMITTER_DATE=2024-02-29T12:00:00Z git commit -qm root
printf 'x = 1\n' > sample.py
git add sample.py
GIT_AUTHOR_DATE=2024-03-02T12:00:00Z GIT_COMMITTER_DATE=2024-03-02T12:00:00Z git commit -qm deletion
git log --root --numstat --format= -- sample.py | awk 'NF==3 {a+=$1; d+=$2} END {print a "|" d}' > ../../expected
cd ../..
test "$(cat expected)" = '2|1'
git clone -q repos/main repos/copy
auditor scan --config auditor.json
for pass in first repeat; do
  if [ "$pass" = repeat ]; then auditor scan; fi
  test "$(sqlite3 -readonly data/ledger.sqlite "SELECT sum(additions),sum(deletions) FROM language_counts WHERE language='Python';")" = "$(cat expected)"
  test "$(sqlite3 -readonly data/ledger.sqlite 'SELECT count(*) FROM commits;')" = 2
done
auditor export
mkdir transfer restored
cp snapshot.sqlite summary.json transfer/
for file in snapshot.sqlite summary.json; do cmp "$file" "transfer/$file"; done
mv repos disconnected
cp transfer/snapshot.sqlite restored/recovered.db
cmp transfer/snapshot.sqlite restored/recovered.db
cd restored
test "$(sqlite3 -readonly recovered.db 'PRAGMA integrity_check; PRAGMA foreign_key_check;')" = ok
test "$(sqlite3 -readonly recovered.db 'SELECT sum(additions),sum(deletions) FROM language_counts;')" = "$(cat ../expected)"
sed 's|data/ledger.sqlite|recovered.db|g' ../auditor.json > auditor.json
auditor export
test -s summary.json
test -s snapshot.sqlite
test "$(sqlite3 -readonly snapshot.sqlite 'SELECT count(*) FROM commits;')" = 2
