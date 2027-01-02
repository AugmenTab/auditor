#!/usr/bin/env bash
set -euo pipefail
cabal run auditor -- scan --help > /tmp/help
grep -F -- '--config' /tmp/help
bin=/tmp/auditor
mkdir -p /tmp/prod/tools
cd /tmp/prod
export HOME=$PWD GIT_CONFIG_NOSYSTEM=1
repo=PRIVATE-repo
git init -q -b main "$repo"
g() { git -c core.hooksPath=/dev/null -C "$repo" "$@"; }
g config user.name PRIVATE-person
g config user.email PRIVATE-one@example.org
commit() {
  g add -A
  GIT_AUTHOR_DATE="$1T12:00:00Z" GIT_COMMITTER_DATE="$1T12:00:00Z" g commit -qm 'PRIVATE-message PRIVATE-one@example.org'
  g rev-parse HEAD
}
odd=$'PRIVATE odd\tname\nfile.m'
printf ':- module sample.\n:- interface.\n' > "$repo/$odd"
printf '#!/usr/bin/env python3\nprint(1)\n' > "$repo/tool"
printf '# -*- mode: python -*-\npass\n' > "$repo/editor"
mkdir "$repo/ignored"
printf 'ignored = 1\n' > "$repo/ignored/code.hs"
printf '\0binary\n' > "$repo/data.hs"
root=$(commit 2022-01-01)
g config user.email PRIVATE-two@example.org
mv "$repo/$odd" "$repo/renamed.m"
rename=$(commit 2022-01-02)
rm "$repo/renamed.m"
deleted=$(commit 2022-01-03)
printf '@interface Sample : NSObject\n@end\n' > "$repo/PRIVATE-object.m"
printf 'privateValue = 1\n' > "$repo/also.hs"
edit=$(commit 2022-01-04)
blob=$(g rev-parse HEAD:PRIVATE-object.m)
printf '/* PRIVATE-uncertain */\n/* neutral */\n/* unknown */\n' > "$repo/unknown.m"
ambiguous=$(commit 2022-01-05)
g branch duplicate
g checkout -qb side "$root"
printf 'side = 1\n' > "$repo/side.hs"
side=$(commit 2022-01-06)
g checkout -q main
g merge --no-ff --no-commit side
printf 'mergeOnly = 1\n' > "$repo/merge.hs"
merge=$(commit 2022-01-07)
g config user.email unrelated@example.org
printf 'unrelated = 1\n' > "$repo/foreign.hs"
foreign=$(commit 2022-01-08)
g config user.email PRIVATE-one@example.org
g checkout -qb hidden "$root"
printf 'older = 1\n' > "$repo/old.hs"
old=$(commit 2001-02-03)
g checkout -q main
g branch -D hidden >/dev/null
printf ':- module decoy.\n' > "$repo/PRIVATE-object.m"
for hook in post-checkout post-merge reference-transaction pre-auto-gc; do
  printf '#!/bin/sh\ntouch /tmp/prod/hook-called\n' > "$repo/.git/hooks/$hook"
  chmod +x "$repo/.git/hooks/$hook"
done
realgit=$(command -v git)
cat > tools/git <<'SH'
#!/bin/bash
for arg in "$@"; do
  case "$arg" in
    fetch|pull|checkout|switch|update-ref|reset|clone) touch /tmp/prod/unsafe; exit 1;;
    diff-tree|diff|show)
      echo "$*" >> /tmp/prod/diffs
      if [[ -e /tmp/prod/pause && $(wc -l </tmp/prod/diffs) -eq 2 ]]; then
        touch /tmp/prod/paused
        while [[ -e /tmp/prod/pause ]]; do sleep .05; done
      fi;;
  esac
done
SH
printf 'exec "%s" "$@"\n' "$realgit" >> tools/git
chmod +x tools/git
config() {
  db=$1
  printf '{"ledger":"%s","emails":["PRIVATE-one@example.org","PRIVATE-two@example.org"],"exclusions":["ignored"],"sources":[{"id":"PRIVATE-source","paths":[%s]}%s]}\n' "$db" "${2:-\"$repo\"}" "${3:-}" > config.json
}
query() { sqlite3 "$db" "$1"; }
dump() { query 'SELECT source,token,day FROM commits ORDER BY source,token; SELECT source,token,language,additions,deletions FROM language_counts ORDER BY source,token,language;'; }
compare() { dump > actual; diff -u reference actual; }
snapshot() { find "$repo" -type f -print0 | sort -z | xargs -0 sha256sum -z; }
scan() {
  snapshot > before
  : > diffs
  rc=0
  PATH="$PWD/tools:$PATH" timeout 60 "$bin" scan --config config.json > log 2>&1 || rc=$?
  snapshot > after
  cmp before after
  test ! -e unsafe && test ! -e hook-called || exit 1
  if [[ ! -s $db ]]; then echo 'Production scan did not create the configured ledger'; cat log; exit 1; fi
  if [[ $1 == ok ]]; then [[ $rc == 0 ]] || { cat log; exit 1; }; else [[ $rc -gt 0 && $rc -lt 124 ]]; grep -Eiq 'incomplete|fail|unavailable|missing|retry' log; fi
  test -s log
  test "$(wc -c < log)" -le 4096
  if grep -Eiq "PRIVATE|privateValue|$blob|$root|$edit|$ambiguous|$old|$side|$deleted|$foreign|$merge|$rename" log; then echo 'Private diagnostic'; exit 1; fi
  test "$(query 'SELECT count(*) FROM technology_evidence')" = 0
}
status() { test "$(query "SELECT status FROM sources WHERE id='PRIVATE-source'")" = "$1"; }
absent() {
  for table in commits language_counts; do test "$(query "SELECT count(*) FROM $table WHERE token='$edit'")" = 0; done
  status incomplete
  test "$(query "SELECT count(*) FROM commits WHERE token='$root'")" = 1
}
config initial.db
scan ok
status complete
test -s diffs
grep -Eiq 'unresolved|unclassified|unknown' log
grep -Eiq '(unresolved|unclassified|unknown)[^0-9]*3([^0-9]|$)|(^|[^0-9])3[^0-9]*(unresolved|unclassified|unknown)' log
grep -Eiq 'skip|excluded' log
grep -F 'auditor-3/' log
grep -Ei 'local' log
grep -Ei 'merge' log
cat > expected <<'ROWS'
2022-01-01|Mercury|2|0
2022-01-01|Python|4|0
2022-01-03|Mercury|0|2
2022-01-04|Haskell|1|0
2022-01-04|Objective-C|2|0
2022-01-06|Haskell|1|0
ROWS
counts() { query 'SELECT day,language,additions,deletions FROM commits JOIN language_counts USING(source,token) ORDER BY day,language;'; }
counts > actual
diff -u expected actual
test "$(query 'SELECT count(DISTINCT day) FROM commits JOIN language_counts USING(source,token)')" = 4
test "$(query "SELECT count(*) FROM commits WHERE token='$ambiguous'")" = 1
test "$(query "SELECT count(*) FROM commits WHERE token IN ('$foreign','$merge','$old')")" = 0
dump > first
scan ok
test ! -s diffs
dump > actual
diff -u first actual
g update-ref refs/remotes/origin/old "$old"
scan ok
test ! -s diffs
g merge -q --no-ff -m PRIVATE-message refs/remotes/origin/old
scan ok
grep -F "$old" diffs
if grep -Eq "$root|$ambiguous|$edit" diffs; then exit 1; fi
{ echo '2001-02-03|Haskell|1|0'; cat expected; } > allcounts
counts > actual
diff -u allcounts actual
dump > reference
config fresh.db
scan ok
compare
config interrupted.db
: > diffs
touch pause
PATH="$PWD/tools:$PATH" "$bin" scan --config config.json > interrupt.log 2>&1 &
pid=$!
for _ in {1..400}; do if test -e paused; then break; fi; sleep .05; done
test -e paused
kill -KILL "$pid"
wait "$pid" && exit 1
rm pause
test "$(query 'SELECT count(*) FROM commits')" -gt 0
status incomplete
completed=$(query 'SELECT token FROM commits LIMIT 1')
scan ok
if grep -Fq "$completed" diffs; then exit 1; fi
compare
config damaged.db
object="$repo/.git/objects/${blob:0:2}/${blob:2}"
mv "$object" saved-blob
scan bad
grep -Eiq 'blob|object|historical content' log
absent
mv saved-blob "$object"
scan ok
status complete
compare
scan ok
test ! -s diffs
compare
config aborted.db
mkdir empty
git init -q -b main empty
git -C empty -c user.name=Other -c user.email=other@example.org commit -q --allow-empty -m other
config aborted.db '"empty"'
scan ok
query "CREATE TRIGGER abort_language BEFORE INSERT ON language_counts WHEN NEW.token='$edit' AND NEW.language='Objective-C' BEGIN SELECT RAISE(ABORT,'PRIVATE-write'); END;"
config aborted.db
scan bad
absent
query 'DROP TRIGGER abort_language'
scan ok
compare
config mixed.db '"PRIVATE-repo"' ',{"id":"PRIVATE-missing","paths":["PRIVATE-absent"]}'
scan bad
grep -Eiq 'source|repositor|path' log
status complete
test "$(query "SELECT status FROM sources WHERE id='PRIVATE-missing'")" = incomplete
compare
mv "$repo" PRIVATE-moved
repo=PRIVATE-moved
scan bad
status incomplete
compare
cp -a "$repo" PRIVATE-copy
config mixed.db '"PRIVATE-moved","PRIVATE-copy"'
scan ok
test ! -s diffs
compare
g update-ref -d refs/remotes/origin/old
g branch -D duplicate side >/dev/null
g reset -q --hard "$root"
config mixed.db
scan ok
test ! -s diffs
compare
printf 'replacement = 1\n' > "$repo/replacement.hs"
replacement=$(commit 2000-01-01)
scan ok
test "$(query "SELECT count(*) FROM commits WHERE token='$replacement'")" = 1
dump | grep -v "$replacement" > actual
diff -u reference actual
git clone -q --depth=1 "file://$PWD/$repo" shallow
config shallow.db '"shallow"'
scan bad
status incomplete
grep -Eiq 'shallow|truncat' log
if grep -aE 'PRIVATE-message|PRIVATE-person|PRIVATE-one@|PRIVATE-two@|PRIVATE-uncertain|PRIVATE-object|privateValue|PRIVATE-write|PRIVATE-repo' fresh.db damaged.db aborted.db; then echo 'Private material persisted'; exit 1; fi
