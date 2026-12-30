#!/usr/bin/env bash
set -euo pipefail
cd /build
cp -a /work/app /work/src /work/test /work/tests .
cabal build --offline all
cabal test --offline all
cabal exec --offline -- ghc -dynamic -isrc -outputdir /tmp/change-obj tests/ChangesAcceptance.hs -o /tmp/change-test
mkdir /tmp/change-fixture
cd /tmp/change-fixture
export HOME=$PWD TMPDIR=$PWD/tmp GIT_CONFIG_NOSYSTEM=1
mkdir tmp hooks bin
export PATH="$PWD/bin:$PATH"
repo='local copy'
git init -q -b main "$repo"
g() { git -C "$repo" "$@"; }
g config user.name Author
g config user.email author@example.org
commit_fixture() { g add -A; g commit -qm "$1"; g rev-parse HEAD; }
p=$'odd name\tpart\nfile.hs'
q=$'new\n path.hs'
printf 'import Orville\nprivate-fixture-9817\nold\nkeep one\nkeep two\nkeep three\nend' > "$repo/$p"
printf 'a\0b' > "$repo/binary"
: > "$repo/empty.m"
root=$(commit_fixture root)
printf 'import Orville\nprivate-fixture-9817\n+++ value\n+++ value\nkeep one\nkeep two\nkeep three\nend' > "$repo/$p"
edit=$(commit_fixture edit)
blob=$(g rev-parse "$edit:$p")
mv "$repo/$p" "$repo/$q"
printf 'import Orville\nprivate-fixture-9817\n+++ value\n+++ value\nkeep one\nkeep two\nkeep three\nlast\n' > "$repo/$q"
rename=$(commit_fixture rename)
mv "$repo/$q" "$repo/final.hs"
pure=$(commit_fixture pure)
rm "$repo/final.hs"
del=$(commit_fixture deletion)
g checkout -qb side "$root"
printf 'side text\n' > "$repo/side"
side=$(commit_fixture side)
g checkout -q main
g branch -D side >/dev/null
printf 'resolution\n' > "$repo/resolution"
g add .
merge=$(g commit-tree "$(g write-tree)" -p "$del" -p "$side" -m merge)
g reset -q --hard "$merge"
printf 'checkout decoy\n' > "$repo/$p"
cat > bin/git-remote-watch <<'SH'
#!/bin/sh
touch /tmp/change-fixture/invoked
exit 1
SH
chmod +x bin/git-remote-watch
for hook in post-checkout post-index-change reference-transaction post-merge; do cp bin/git-remote-watch "hooks/$hook"; done
g config core.hooksPath "$PWD/hooks"
g config remote.origin.url watch::fixture
g config remote.origin.promisor true
g config remote.origin.partialclonefilter blob:none
printf '%s\n' '{"ledger":"activity.sqlite","sources":[{"id":"one","paths":["local copy"]}],"emails":["author@example.org"]}' > config.json
snapshot() {
  find "$repo" -printf '%p %y %m %s %T@ %C@ %l\0' | sort -z
  find "$repo" -type f -print0 | sort -z | xargs -0 sha256sum -z
}
run_fixture() {
  snapshot > /tmp/change-before
  find . -mindepth 1 ! -name activity.sqlite -print0 | sort -z > /tmp/change-files
  timeout 90 /tmp/change-test "$1" "$root" "$edit" "$rename" "$pure" "$del" "$side" "$merge" > /tmp/change-log 2>&1 || { cat /tmp/change-log; exit 1; }
  snapshot > /tmp/change-after
  cmp /tmp/change-before /tmp/change-after
  test ! -e invoked
  find . -mindepth 1 ! -name activity.sqlite -print0 | sort -z > /tmp/change-files-after
  cmp /tmp/change-files /tmp/change-files-after
  if grep -aFq private-fixture-9817 /tmp/change-log activity.sqlite; then echo 'Source retained'; exit 1; fi
}
run_fixture complete
obj="$repo/.git/objects/${blob:0:2}/${blob:2}"
mv "$obj" /tmp/change-saved
run_fixture missing
mv /tmp/change-saved "$obj"
run_fixture recovered
run_fixture repeated
