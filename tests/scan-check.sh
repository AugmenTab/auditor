#!/usr/bin/env bash
set -euo pipefail
cd /build
cp -a /work/app /work/src /work/test /work/tests .
cabal build --offline all
cabal test --offline all
cabal exec --offline -- ghc -dynamic -isrc -outputdir /tmp/scan-obj "$1" -o /tmp/scan-test
scanner=$(cabal list-bin exe:auditor)
mkdir /tmp/scan-fixture
cd /tmp/scan-fixture
export HOME=$PWD GIT_CONFIG_NOSYSTEM=1
repo=PRIVATE-repo
git init -q -b main "$repo"
g() { git -C "$repo" "$@"; }
g config user.name PRIVATE-person
g config user.email PRIVATE-mail@example.org
commit_fixture() {
  g add -A
  GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" g commit -qm PRIVATE-message
  g rev-parse HEAD
}
printf 'PRIVATE-content-root\n' > "$repo/root.hs"
root=$(commit_fixture 2022-01-01T12:00:00Z)
printf 'PRIVATE-content-edit\n' > "$repo/edit.hs"
edit=$(commit_fixture 2022-01-02T12:00:00Z)
blob=$(g rev-parse HEAD:edit.hs)
g branch duplicate
printf 'other\n' > "$repo/other.hs"
g add .
g commit -qm PRIVATE-message --author='Other <other@example.org>'
g checkout -qb hidden "$root"
printf 'old\n' > "$repo/old.hs"
old=$(commit_fixture 2001-02-03T12:00:00Z)
g checkout -q main
g branch -D hidden >/dev/null
config() {
  db=$1
  printf '{"ledger":"%s","emails":["PRIVATE-mail@example.org"],"sources":[{"id":"PRIVATE-source","paths":[%s]}%s]}' "$db" "${2:-\"$repo\"}" "${3:-}" > config.json
}
query() { sqlite3 "$db" "$1"; }
dump() {
  query 'SELECT * FROM commits ORDER BY source,token; SELECT * FROM language_counts ORDER BY source,token,language; SELECT * FROM technology_evidence ORDER BY source,token,technology,kind;'
}
check_calls() {
  printf '%s\n' "$@" | sed '/^$/d' | sort > expected
  sort calls > actual
  diff -u expected actual
}
run() {
  : > calls
  timeout 45 /tmp/scan-test "$1" "${2:-$edit}" >log 2>&1 || { cat log; exit 1; }
}
reject() {
  : > calls
  local rc=0
  timeout 15 /tmp/scan-test "$1" "${2:-$edit}" >log 2>&1 || rc=$?
  test "$rc" = 1
  test -s log
  test "$(wc -c <log)" -le 4096
  grep -Eiq 'incomplete|unavailable|missing|fail|busy|cannot|unable|detector|retry' log
  if grep -Eiq "PRIVATE|$root|$edit|$old|$blob" log; then echo 'private diagnostic leaked'; exit 1; fi
}
absent() {
  for table in commits language_counts technology_evidence; do
    test "$(query "SELECT count(*) FROM $table WHERE token='$1'")" = 0
  done
}
size() {
  for table in commits language_counts technology_evidence; do
    test "$(query "SELECT count(*) FROM $table")" = "$1"
  done
}
compare() { dump > recovered; diff -u reference recovered; }
config incremental.db
run normal
check_calls "$root" "$edit"
size 2
run normal
check_calls
g update-ref refs/remotes/origin/old "$old"
run normal
check_calls "$old"
size 3
test "$(query "SELECT day FROM commits WHERE token='$old'")" = 2001-02-03
test "$(query "SELECT count(*) FROM language_counts WHERE language='Haskell' AND additions=3 AND deletions=1")" = 3
test "$(query "SELECT count(*) FROM technology_evidence WHERE technology='Orville' AND kind='direct'")" = 3
config reference.db
run normal
check_calls "$root" "$edit" "$old"
dump > reference
config incremental.db
compare
config interrupted.db
run interrupt
size 1
first=$(query 'SELECT token FROM commits')
run normal
test "$(wc -l < calls)" = 2
if grep -Fxq "$first" calls; then exit 1; fi
compare
config write.db
# Initialize an empty schema through the existing export lock API.
run export
query "CREATE TRIGGER reject_evidence BEFORE INSERT ON technology_evidence WHEN NEW.token='$edit' BEGIN SELECT RAISE(ABORT,'PRIVATE-ERROR'); END;"
reject normal
absent "$edit"
size 2
query 'DROP TRIGGER reject_evidence'
run normal
check_calls "$edit"
compare
for mode in language technology error; do
  config "$mode.db"
  reject "$mode"
  absent "$edit"
  size 2
  run normal
  check_calls "$edit"
  compare
done
config unknown.db
run unknown
test "$(query 'SELECT count(*) FROM commits')" = 3
test "$(query "SELECT count(*) FROM language_counts WHERE token='$edit'")" = 0
test "$(query "SELECT count(*) FROM technology_evidence WHERE token='$edit'")" = 0
run normal
check_calls
config production.db
run production
grep -Fq "Skipped binary entries: 0; excluded changed file sides: 0" log
test "$(query 'SELECT count(*) FROM commits')" = 3
test "$(query "SELECT count(*) FROM language_counts WHERE language='Haskell' AND additions=1 AND deletions=0")" = 3
test "$(query 'SELECT count(*) FROM technology_evidence')" = 0
config blob.db
obj="$repo/.git/objects/${blob:0:2}/${blob:2}"
mv "$obj" /tmp/scan-blob
reject normal
absent "$edit"
size 2
test "$(query "SELECT status FROM sources WHERE id='PRIVATE-source'")" = incomplete
mv /tmp/scan-blob "$obj"
run normal
check_calls "$edit"
compare
run normal
check_calls
compare
test "$(query "SELECT status FROM sources WHERE id='PRIVATE-source'")" = complete
config locked.db
mkfifo gate
exec 3<>gate
: > calls
timeout 60 /tmp/scan-test hold "$edit" <gate >active-log 2>&1 &
active=$!
for i in {1..200}; do if test -f ready; then break; fi; sleep 0.05; done
test -f ready
reject normal
grep -iq busy log
rc=0
timeout 5 /tmp/scan-test export "$edit" >export-log 2>&1 || rc=$?
test "$rc" = 1
grep -Eiq 'busy|locked' export-log
printf 'continue\n' >&3
wait "$active"
compare
run normal
check_calls
config mixed.db '"PRIVATE-repo"' ',{"id":"PRIVATE-missing","paths":["PRIVATE-absent"]}'
reject normal
compare
test "$(query "SELECT status FROM sources WHERE id='PRIVATE-missing'")" = incomplete
test "$(query "SELECT status FROM sources WHERE id='PRIVATE-source'")" = complete
mv "$repo" PRIVATE-moved
reject normal
compare
repo=PRIVATE-moved
config mixed.db
run normal
check_calls
compare
cp -a "$repo" PRIVATE-copy
config mixed.db '"PRIVATE-moved","PRIVATE-copy"'
run normal
check_calls
compare
g update-ref -d refs/remotes/origin/old
g branch -D duplicate >/dev/null
g reset -q --hard "$root"
config mixed.db
run normal
check_calls
compare
printf 'replacement\n' > "$repo/replacement.hs"
replacement=$(commit_fixture 2000-01-01T12:00:00Z)
run normal
check_calls "$replacement"
size 4
dump > retained
git init -q -b main empty
config mixed.db '"empty"'
run normal
check_calls
dump > after-empty
diff -u retained after-empty
if grep -aEq 'PRIVATE-content|PRIVATE-message|PRIVATE-mail|PRIVATE-person|PRIVATE-ERROR|PRIVATE-repo' mixed.db error.db; then echo 'private data retained'; exit 1; fi

# A shallow log presents the merge tip as a root. Repair must converge
# without retaining a completion marker for that apparent root.
g merge -q --no-ff -m PRIVATE-merge "$edit"
merge=$(g rev-parse HEAD)
config full-merge.db
run production
absent "$merge"
dump > reference
git clone -q --depth=1 "file://$PWD/$repo" shallow-merge
config shallow-merge.db '"shallow-merge"'
rc=0
"$scanner" scan --config config.json >log 2>&1 || rc=$?
test "$rc" = 1
grep -iq shallow log
absent "$merge"
git -C shallow-merge fetch -q --unshallow
run production
compare
