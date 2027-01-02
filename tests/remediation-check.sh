#!/usr/bin/env bash
set -euo pipefail
mkdir /tmp/remediation
cd /tmp/remediation
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=user@example.test
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=user@example.test
g() { git -C repo "$@"; }
commit() { g commit -qm fixture; }
config() {
  printf '{"ledger":"%s","names":["Fixture"],"sources":[{"id":"one","paths":[%s]}]}' "$1" "$2" > auditor.json
}
sql() { sqlite3 "$db" "$1"; }
repeat_scan() {
  /tmp/auditor scan
  sql .dump > first
  /tmp/auditor scan
  sql .dump | cmp - first
  test "$(sql 'pragma integrity_check; pragma foreign_key_check;')" = ok
}
db=links.db
config "$db" '"repo"'
git init -qb main repo
for id in a b; do
  echo "$id" >>repo/real.py
  g add real.py
  g update-index --add --cacheinfo "160000,$(printf "$id%.0s" {1..40}),link.blk"
  commit
done
g update-index --force-remove link.blk
commit
printf 'one\ntwo\n' >repo/link.blk
g add link.blk
commit
g update-index --cacheinfo "160000,$(printf 'c%.0s' {1..40}),link.blk"
commit
printf 'three\nfour\nfive\n' >repo/link.blk
g add link.blk
commit
repeat_scan
test "$(sql 'select count(*) from commits')" = 6
test "$(sql 'select language,sum(additions),sum(deletions) from language_counts group by language order by language')" = $'Black|5|2\nPython|2|0'
test "$(sql 'select count(*) from classifications')" = 5

# Split two required objects in a single commit across aliases.
mv repo links
git init -qb main repo
printf 'alpha\n' >repo/a.py
printf 'beta\n' >repo/b.py
g add .
commit
cp -a repo other
object() {
  local oid
  oid=$(g rev-parse "HEAD:$1")
  printf '.git/objects/%s/%s' "${oid:0:2}" "${oid:2}"
}
a=$(object a.py)
b=$(object b.py)
mv "repo/$a" saved-a
for phase in complete split; do
  if [[ $phase == split ]]; then mv "other/$b" saved-b; fi
  for order in '"repo","other"' '"other","repo"'; do
    db="$phase-${order:1:2}.db"
    config "$db" "$order"
    repeat_scan
    test "$(sql 'select count(*) from commits')" = 1
    test "$(sql 'select language,additions,deletions from language_counts')" = 'Python|2|0'
  done
done
mv "other/$a" missing
db=missing.db
config "$db" '"repo","other"'
if /tmp/auditor scan 2>error; then exit 1; fi
grep -qi incomplete error
test "$(sql 'select status from sources')" = incomplete
for table in commits language_counts classifications classification_runs; do
  test "$(sql "select count(*) from $table")" = 0
done
mv missing "other/$a"
repeat_scan
test "$(sql 'select status from sources')" = complete

# Only repo has pending work. The other clone has the blob solely through
# a different author's commit. Existing ledgers already contain the root.
mv saved-a "repo/$a"
mv saved-b "other/$b"
echo 'fn main() {}' > repo/main.rs
echo 'uncertain' > repo/unknown.rs
g add .
commit
eligible=$(g rev-parse HEAD)
cp repo/main.rs other/unrelated.rs
git -C other add unrelated.rs
git -C other commit -qm unrelated --author='Other <other@example.test>'
mv "repo/$(object main.rs)" missing-rust
for order in '"repo","other"' '"other","repo"'; do
  if [[ $order == '"other"'* ]]; then
    # The first clone alone decides the history, so the new commit is absent.
    db=narrow.db
    config "$db" "$order"
    repeat_scan
    test "$(sql 'select count(*) from commits')" = 1
    # Now merge it there, leaving each clone without a different blob.
    cp -rn repo/.git/objects/. other/.git/objects/
    rm -f "other/$(object unknown.rs)"
    git -C other update-ref refs/heads/main "$(git -C other commit-tree 'HEAD^{tree}' -p HEAD -p "$eligible" -m merge)"
  fi
  db="complete-${order:1:2}.db"
  config "$db" "$order"
  repeat_scan
  test "$(sql 'select count(*) from commits')" = 2
  test "$(sql "select method from classifications where token='$eligible' and language='Rust'")" = syntax
  test "$(sql "select additions from classifications where token='$eligible' and method='unclassified'")" = 1
  /tmp/auditor export --summary-version 2
  cp summary.json "/fixtures/rust-${order:1:2}.json"
done

# Start with an independent v1 schema captured from f0c5868.
mkdir black
cd black
db=history.db
sqlite3 "$db" < /work/tests/ledger-v1.sql
sqlite3 "$db" <<'SQL'
INSERT INTO sources VALUES ('legacy','complete');
INSERT INTO commits VALUES ('legacy','old','2000-02-29');
INSERT INTO language_counts VALUES ('legacy','old','Python',3,2);
INSERT INTO declarations VALUES ('legacy','old','independent');
INSERT INTO technology_evidence VALUES ('legacy','old','dormant','file');
SQL
config "$db" '"repo"'
/tmp/auditor export --summary-version 2
test "$(sql 'pragma user_version')" = 1
test "$(sqlite3 snapshot.sqlite 'pragma user_version')" = 1
cp summary.json legacy.json
git init -qb main repo
mkdir repo/vendor
seq 10 >repo/example.blk
echo 'excluded' >repo/vendor/vendor.blk
echo 'override' >repo/forced.blk
printf 'ambiguous\nunclear\n' >repo/unknown.m
dated() {
  g add -A
  GIT_AUTHOR_DATE="2024-01-0${1}T23:15:00-0700" commit
}
dated 1
sed -i 's/}$/, "languages":[{"path":"forced.blk","language":"Python"}]}/' auditor.json
repeat_scan
test "$(sql 'pragma user_version')" = 5
test "$(sql 'select * from technology_evidence')" = 'legacy|old|dormant|file'
test "$(sql 'select method,additions from classifications where language="Black"')" = 'extension|10'
# Model an earlier installed rule version. Completed observations are immutable.
sql "update classification_runs set rule='earlier-fixture'"
sed -i 's/Python/Ruby/' auditor.json
sed -i '1s/.*/edit/' repo/example.blk
rm repo/unknown.m
dated 2
sed -i '2d' repo/example.blk
dated 3
mv repo/example.blk repo/example.py
echo 'extra' >>repo/example.py
dated 4
mv repo/example.py repo/back.blk
echo 'more' >>repo/back.blk
dated 5
rm repo/back.blk
dated 6
repeat_scan
test "$(sql 'select count(*) from commits')" = 7
test "$(sql 'select count(*) from classification_runs')" = 6
test "$(sql 'select count(distinct rule) from classification_runs')" = 2
test "$(sql 'select day,additions,deletions from language_counts join commits using(source,token) where language="Black" order by day')" = $'2024-01-02|10|0\n2024-01-03|1|1\n2024-01-04|0|1\n2024-01-06|1|0\n2024-01-07|0|11'
/tmp/auditor export
cp summary.json v1.json
/tmp/auditor export --summary-version 2
mkdir restored
cp snapshot.sqlite restored/recovered.db
mv repo ../disconnected
cd restored
config recovered.db '"missing"'
test "$(sqlite3 recovered.db 'pragma integrity_check; pragma foreign_key_check;')" = ok
/tmp/auditor export --summary-version 2
for table in sources commits declarations language_counts technology_evidence classification_runs classifications co_author_checks service_credits finished_sources; do
  diff <(sqlite3 ../history.db "select * from $table" | sort) <(sqlite3 snapshot.sqlite "select * from $table" | sort)
done
cp ../{legacy,v1,summary}.json /fixtures/
cp summary.json /fixtures/restored.json
