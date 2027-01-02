#!/usr/bin/env bash
set -euo pipefail
bin=/tmp/auditor
mkdir -p /tmp/cli/other /tmp/cli/tools
cd /tmp/cli
printf '#!/bin/sh\ntouch /tmp/cli/git-called\nexit 1\n' > tools/git
chmod +x tools/git
original_path=$PATH
export PATH="$PWD/tools:$PATH"
reject() {
  local pattern=$1
  shift
  if "$bin" "$@" >out 2>err; then echo "accepted invalid configuration ($pattern)" >&2; exit 1; fi
  grep -Eiq "$pattern" err || { cat err >&2; exit 1; }
  if grep -Eiq 'Private Person|secret|example\.test' err; then echo 'identity leaked' >&2; exit 1; fi
  test ! -e git-called
}
reject 'config|auditor.json' scan
printf '{' > auditor.json
reject 'config|json|parse' scan
reject "ledger|export" export --config /work/examples/auditor.json
for cmd in scan export; do
  reject 'config|missing' "$cmd" --config missing.json
done
base='{"ledger":"ledger.db","names":["Private Person"],"sources":[{"id":"one","paths":["clone"]}]}'
printf '%s' "$base" > auditor.json
reject "ledger|export" export
test ! -e ledger.db && test ! -e other/ledger.db || exit 1
test ! -e git-called
bad() {
  local pattern=$1 json=$2
  printf '%s' "$json" > invalid.json
  reject "$pattern" scan --config invalid.json
  if [[ -e ledger.db ]]; then cmp ledger.db reference; fi
}
bad 'ledger' "${base/ledger.db/ }"
bad 'id|source' "${base/one/ }"
bad 'path|source' "${base/clone/ }"
bad 'local|path|remote' "${base/clone/https:\/\/example.test\/repo}"
bad 'name|identit' "${base/Private Person/ }"
bad 'name|email|identit' '{"ledger":"ledger.db","sources":[{"id":"one","paths":["clone"]}]}'
bad 'email' '{"ledger":"ledger.db","emails":["broken"],"sources":[{"id":"one","paths":["clone"]}]}'
agents='{"ledger":"ledger.db","emails":["developer@example.test"],"sources":[{"id":"one","paths":["clone"]}],"aiCoAuthorEmails":'
bad 'AI co-author email' "$agents"'["claude@example.test","broken"]}'
bad 'AI co-author email' "$agents"'["claude@*.test"]}'
bad 'AI co-author email overlap' "$agents"'["claude@example.test","developer@example.test"]}'
for value in null '"claude@example.test"' '[1]'; do bad 'aiCoAuthorEmails' "$agents$value}"; done
aliases="${agents/aiCoAuthorEmails/authorAddressAliases}"
for value in '""' '" "' '"Secret\u0007"' '"Secret\n"' '"<Secret"' '"Secret>"'; do bad 'author address alias' "$aliases[$value]}"; done
for value in null '"Secret"' '[1]'; do bad 'authorAddressAliases' "$aliases$value}"; done
bad 'AI co-author email overlap' "$agents"'["developer@example.test"],"authorAddressAliases":["Secret"]}'
bad 'AI identity overlap' "$agents"'["claude@example.test"],"authorAddressAliases":["claude@example.test"]}'
services="${agents/aiCoAuthorEmails/aiServices}"
service() { bad "$1" "$services[$2]}"; }
for label in '' ' ' 'Secret ' 'a  b' 'secret@example.test' 'home/secret' 'secret.test' 'Secret\u0007' 'Secrét' "$(printf 'a%.0s' {1..41})"; do
  service 'service or model label' '{"service":"'"$label"'","names":["Agent"]}'
  service 'service or model label' '{"service":"Claude","names":["Agent"],"models":["'"$label"'"]}'
done
service 'needs an email or name' '{"service":"Claude","models":["Opus"]}'
for value in Secret 'secret@*.test' 'sec=ret.test'; do service 'AI service email' '{"service":"Claude","emails":["'"$value"'"]}'; done
for value in '' ' Secret' 'Secret ' 'secret@example.test' 'Secret <x>' 'Secret\u0007'; do
  service 'AI service name' '{"service":"Claude","names":["'"$value"'"]}'
done
service 'service' '{"emails":["claude@example.test"]}'
service 'duplicate AI service' '{"service":"Claude","names":["A"]},{"service":"claude","names":["B"]}'
service 'ambiguous AI service' '{"service":"Claude","names":["A"]},{"service":"Codex","names":["A"]}'
service 'ambiguous AI service' '{"service":"Claude","names":["A"]},{"service":"Codex","names":["Claude"]}'
service 'ambiguous AI service' '{"service":"Claude","emails":["a@example.test"]},{"service":"Codex","emails":["a@example.test"]}'
service 'AI identity overlap' '{"service":"Claude","emails":["developer@example.test"]}'
bad 'AI identity overlap' "${base%\}},"'"aiServices":[{"service":"Claude","names":["Private Person"]}]}'
for value in null '{}' '["Claude"]'; do bad 'aiServices|AI service' "$services$value}"; done
bad 'mode' "$agents"'[],"fallbackMode":"delegated"}'
for value in null true; do bad 'fallbackMode' "$agents"'[],"fallbackMode":'"$value}"; done
test ! -e ledger.db
printf 'original ledger' >reference
cp reference ledger.db
prefix='{"ledger":"ledger.db","names":["Private Person"],"sources":[{"id":"one","paths":["clone"]'
bad 'duplicate|source|id' "$prefix"'},{"id":"one","paths":["elsewhere"]}]}'
bad 'path|ambiguous|source|clone' "$prefix"'},{"id":"two","paths":["./clone"]}]}'
for value in null 1 '["main"]' '""' '" "' '"-main"' '"--all"' '"refs/heads/main"' '"origin/main"' '"HEAD"' '"@{-1}"' \
  '"main~1"' '"a..b"' '"secret:file"' '"secret*"' '"secret.lock"' '"$(touch /tmp/cli/git-called)"'; do
  bad 'branch' "$prefix"',"branch":'"$value"'}]}'
done
bad 'coauthors|boolean|bo' "$prefix"'}],"coAuthors":"yes"}'
bad 'exclusion' "$prefix"'}],"exclusions":[""]}'
bad 'language|path' "$prefix"'}],"languages":[{"path":"x.m","language":" "}]}'
bad 'language|conflict' "$prefix"'}],"languages":[{"path":"x.m","language":"Mercury"},{"path":"x.m","language":"Objective-C"}]}'
bad 'default|mode' "$prefix"',"default":"delegated"}]}'
ranges="$prefix"',"ranges":['
bad 'date|range|from' "$ranges"'{"from":"2023-02-29","to":"2024-03-01","mode":"independent"}]}]}'
bad 'date|range|from|before' "$ranges"'{"from":"2024-03-02","to":"2024-03-01","mode":"independent"}]}]}'
bad 'overlap|conflict' "$ranges"'{"from":"2024-02-29","to":"2024-03-02","mode":"independent"},{"from":"2024-03-02","to":"2024-03-03","mode":"ai-assisted"}]}]}'
reject 'overlap|conflict' export --config invalid.json
cmp reference ledger.db
test ! -e git-called

# Valid scans now create the ledger and inspect local history.
export PATH="$original_path"
rm ledger.db
seed() {
  git init -q -b main "$1"
  git -C "$1" -c user.name=Other -c user.email=other@example.test commit -q --allow-empty -m other
}
seed clone
if "$bin" scan --finish secret >out 2>err; then echo 'accepted unknown source' >&2; exit 1; fi
grep -q 'Unknown source ID' err
if grep -q secret err; then exit 1; fi
test ! -e ledger.db
(cd other && "$bin" scan --config ../auditor.json)
test -s ledger.db && test ! -e other/ledger.db || exit 1
"$bin" scan
mkdir -p sample/data sample/repos
cp /work/examples/auditor.json sample/
seed sample/repos/main
seed sample/repos/copy
"$bin" scan --config sample/auditor.json
test -s sample/data/ledger.sqlite
