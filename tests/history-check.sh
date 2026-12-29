#!/usr/bin/env bash
set -euo pipefail
cd /build
cp -a /work/app /work/src /work/test /work/tests .
cabal build --offline exe:auditor
cabal exec --offline -- ghc -dynamic -isrc -outputdir /tmp/history-obj tests/HistoryAcceptance.hs -o /tmp/history-test
mkdir -p /tmp/history-fixture/repos /tmp/history-fixture/bin
cd /tmp/history-fixture
export PATH="$PWD/bin:$PATH" GIT_CONFIG_NOSYSTEM=1 HOME="$PWD"
export GIT_COMMITTER_NAME=Builder GIT_COMMITTER_EMAIL=builder@example.org GIT_COMMITTER_DATE='2025-05-12T12:00:00Z'
repo="$PWD/repos/local copy"
git init -q -b main "$repo"
g() { git -C "$repo" "$@"; }
printf 'fixture\n' > "$repo/odd name"$'\t''file.hs'
g add .
tree=$(g write-tree)
commit() {
  local name=$1 email=$2 date=$3 msg=$4
  shift 4
  GIT_AUTHOR_NAME="$name" GIT_AUTHOR_EMAIL="$email" GIT_AUTHOR_DATE="$date" g commit-tree "$tree" "$@" -m "$msg"
}
early='2024-01-01T00:15:00+0200'
late='2023-12-31T23:45:00-0200'
root=$(commit Different alias@example.org "$early" root)
localtip=$(commit Else primary@example.org "$late" local -p "$root")
remote=$(commit Else alias@example.org '2010-02-03T01:02:03Z' old -p "$root")
name=$(commit 'Exact Name' other@example.org "$early" name -p "$localtip")
co=$(commit Other other@example.org "$late" $'subject\n\nbody | metadata\n\nSigned-off-by: Other <other@example.org>\nCo-authored-by: Someone <alias@example.org>' -p "$name")
tip=$co
for msg in 'mentions Exact Name and primary@example.org' $'subject\n\nCo-authored-by: Someone <alias@example.org>\n\nordinary final paragraph' $'subject\n\nCo-authored-by: alias@example.org' $'subject\n\nCo-authored-by: Other <xalias@example.org>' 'unrelated'; do
  tip=$(commit 'Exact Name Jr' xalias@example.org "$late" "$msg" -p "$tip")
done
tag=$(commit Else primary@example.org "$late" tag)
g update-ref refs/heads/main "$root"
g update-ref refs/heads/topic "$tip"
g update-ref refs/heads/shared "$localtip"
g update-ref refs/remotes/origin/old "$remote"
g update-ref refs/tags/only "$tag"
printf 'dirty\n' >> "$repo/odd name"$'\t''file.hs'
cp -a "$repo" repos/alias
cp -a "$repo" repos/second
cp -a "$repo" repos/ignored
git -C repos/ignored update-ref refs/heads/ignored "$tag"
git clone -q --depth=1 --branch shared "file://$repo" repos/shallow
cp -a "$repo" repos/broken
missing=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s\n' "$missing" > repos/broken/.git/refs/heads/missing
git -C repos/broken config remote.origin.promisor true
git -C repos/broken config remote.origin.partialclonefilter blob:none
cat > bin/git-remote-watch <<'SH'
#!/bin/sh
echo invoked >> /tmp/history-fixture/invocations
exit 1
SH
chmod +x bin/git-remote-watch
for r in repos/*; do
  git -C "$r" config remote.origin.url watch::fixture
  git -C "$r" config core.hooksPath "$PWD/hooks"
done
mkdir hooks
for h in post-checkout reference-transaction pre-auto-gc post-index-change pre-commit post-merge post-rewrite post-commit; do cp bin/git-remote-watch "hooks/$h"; done
sources='[{"id":"one","paths":["repos/local copy","repos/alias"]},{"id":"two","paths":["repos/second"]},{"id":"thin","paths":["repos/shallow"]},{"id":"lost","paths":["repos/absent"]},{"id":"broken","paths":["repos/broken"]}]'
for mode in on off names; do
  identities='"names":["Exact Name"],"emails":["primary@example.org","alias@example.org"]'
  trailers=false
  if [[ $mode == on ]]; then trailers=true; fi
  if [[ $mode == names ]]; then identities='"names":["Exact Name"]'; fi
  printf '{"ledger":"activity.sqlite","sources":%s,%s,"coAuthors":%s}\n' "$sources" "$identities" "$trailers" > "$mode.json"
done
snapshot() {
  find repos -printf '%p %y %m %s %T@ %C@ %l\0' | sort -z
  find repos -type f -print0 | sort -z | xargs -0 sha256sum -z
}
snapshot > before
for zone in UTC0 PST8; do
  TZ="$zone" timeout 90 /tmp/history-test "$root" "$localtip" "$remote" "$name" "$co" "$missing" "$zone"
  test ! -e invocations || { echo 'Hook or remote invoked' >&2; exit 1; }
  snapshot > after
  cmp before after || { echo 'Repository metadata or worktree changed' >&2; exit 1; }
done
