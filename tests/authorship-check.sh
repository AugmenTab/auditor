#!/usr/bin/env bash
set -euo pipefail
cd /build
cp -a /work/app /work/src /work/test .
cabal build all
cabal test all
cp "$(cabal list-bin exe:auditor)" /work/dist/auditor
bin=/work/dist/auditor
mkdir /tmp/authorship
cd /tmp/authorship
export HOME=$PWD GIT_CONFIG_NOSYSTEM=1
for repo in alpha beta; do
  git init -q -b main "$repo"
  git -C "$repo" config user.name Casey
  git -C "$repo" config user.email casey@example.test
done
commit() {
  git -C "$1" add -A
  GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" git -C "$1" commit -qm 'activity'
  git -C "$1" rev-parse HEAD
}
printf 'a = 1\n' > alpha/A.hs
first=$(commit alpha 2023-01-01T12:00:00Z)
printf 'b = 2\n' >> alpha/A.hs
start=$(commit alpha 2023-01-01T19:30:00-05:00)
printf 'c = 3\n' >> alpha/A.hs
same=$(commit alpha 2023-01-02T14:00:00Z)
rm alpha/A.hs
end=$(commit alpha 2023-01-04T01:00:00+02:00)
printf 'd = 4\n' > alpha/A.hs
last=$(commit alpha 2023-01-04T12:00:00Z)
printf 'other = 5\n' > beta/B.hs
other=$(commit beta 2023-01-02T12:00:00Z)
config() {
  printf '{"ledger":"activity.db","emails":["casey@example.test"],"sources":[{"id":"alpha","paths":["alpha"]%s},{"id":"beta","paths":["beta"],"default":"ai-assisted"}]}\n' "$1" > config.json
}
scan() { timeout 60 "$bin" scan --config config.json > report 2>&1; }
query() { sqlite3 -batch activity.db "$1"; }
activity() { query 'SELECT source,token,day FROM commits ORDER BY source,token; SELECT source,token,language,additions,deletions FROM language_counts ORDER BY source,token,language;'; }
assignments() { query 'SELECT source,token,mode FROM declarations ORDER BY source,token;'; }
expect_modes() {
  LC_ALL=C sort > expected
  assignments > actual
  diff -u expected actual || { echo "$1" >&2; exit 1; }
}
missing() {
  local rc=0
  scan || rc=$?
  [[ $rc -gt 0 && $rc -lt 124 ]]
  grep -Eiq 'source unavailable|missing source|source.*missing' report
  test "$(query "SELECT status FROM sources WHERE id='alpha'")" = incomplete
  activity > after
  diff -u before after
}
config ',"default":"independent","ranges":[{"from":"2023-01-02","to":"2023-01-03","mode":"ai-assisted"}]'
scan || { cat report; exit 1; }
expect_modes 'Missing or incorrect initial authorship assignments' <<EOF
alpha|$first|independent
alpha|$start|ai-assisted
alpha|$same|ai-assisted
alpha|$end|ai-assisted
alpha|$last|independent
beta|$other|ai-assisted
EOF
test "$(query 'SELECT count(*) FROM commits')" = 6
test "$(query 'SELECT count(*) FROM language_counts')" = 6
test "$(query "SELECT day,additions,deletions FROM commits JOIN language_counts USING(source,token) WHERE token='$end'")" = '2023-01-03|0|3'
activity > before
assignments > original
for invalid in ',"default":"ai-delegated"' ',"ranges":[{"from":"2023-01-01","to":"2023-01-02","mode":"independent"},{"from":"2023-01-02","to":"2023-01-03","mode":"ai-assisted"}]'; do
  config "$invalid"
  rc=0
  scan || rc=$?
  [[ $rc -gt 0 && $rc -lt 124 ]]
  assignments > actual
  diff -u original actual
  activity > after
  diff -u before after
done
rm -rf alpha
config ',"default":"ai-assisted","ranges":[{"from":"2023-01-02","to":"2023-01-03","mode":"independent"}]'
missing
expect_modes 'Retained assignments did not follow edited declarations' <<EOF
alpha|$first|ai-assisted
alpha|$start|independent
alpha|$same|independent
alpha|$end|independent
alpha|$last|ai-assisted
beta|$other|ai-assisted
EOF
config ',"ranges":[{"from":"2023-01-02","to":"2023-01-02","mode":"independent"}]'
for pass in 1 2; do
  missing
  expect_modes 'Unmatched records must have no assignment' <<EOF
alpha|$start|independent
alpha|$same|independent
beta|$other|ai-assisted
EOF
done
config ''
missing
expect_modes 'Removing declarations must clear retained assignments' <<EOF
beta|$other|ai-assisted
EOF
