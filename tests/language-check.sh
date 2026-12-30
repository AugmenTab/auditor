#!/usr/bin/env bash
set -euo pipefail
cd /build
cp -a /work/app /work/src /work/test /work/tests .
cabal build all --offline
cabal test all --offline
cp "$(cabal list-bin exe:auditor --offline)" /work/dist/auditor
cabal exec --offline -- ghc -dynamic -isrc -outputdir /tmp/language-obj tests/LanguageAcceptance.hs -o /tmp/language-test
notice=src/Auditor/Linguist/NOTICE
grep -Ei 'github.com/(github|github-linguist)/linguist' "$notice"
grep -i 'copyright' "$notice"
grep -i 'permission is hereby granted' "$notice"
grep -i 'without warranty' "$notice"
mkdir /tmp/language-fixture
cd /tmp/language-fixture
export HOME=$PWD GIT_CONFIG_NOSYSTEM=1
git init -q repo
fixture_git() { git -C repo "$@"; }
fixture_git config user.name Author
fixture_git config user.email author@example.org
old=$'odd name\told\nfile.m'
printf ':- module sample.\n:- interface.\n' > "repo/$old"
for n in {1..20}; do printf '/* shared historical context %s */\n' "$n"; done >> "repo/$old"
fixture_git add -A
fixture_git commit -qm root
root=$(fixture_git rev-parse HEAD)
blob=$(fixture_git rev-parse "HEAD:$old")
printf '@interface Sample : NSObject\n@end\n' > repo/new.m
tail -n +3 "repo/$old" >> repo/new.m
rm "repo/$old"
fixture_git add -A
fixture_git commit -qm rename
rename=$(fixture_git rev-parse HEAD)
rm repo/new.m
fixture_git add -A
fixture_git commit -qm delete
deletion=$(fixture_git rev-parse HEAD)
printf ':- module decoy.\n' > repo/new.m
printf '%s\n' '{"ledger":"activity.sqlite","sources":[{"id":"one","paths":["repo"]}],"emails":["author@example.org"]}' > config.json
sed 's/}$/,"exclusions":["raw-data"],"languages":[{"path":"forced.m","language":"Haskell"}]}/' config.json > custom.json
snapshot() { find repo -type f -print0 | sort -z | xargs -0 sha256sum -z; }
run_language() {
  snapshot > before
  /tmp/language-test "$1" "$root" "$rename" "$deletion"
  snapshot > after
  cmp before after
}
run_language complete
object="repo/.git/objects/${blob:0:2}/${blob:2}"
mv "$object" saved
run_language missing
mv saved "$object"
run_language recovered
run_language repeated
