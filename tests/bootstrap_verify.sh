#!/usr/bin/env bash
set -euo pipefail
docker build -t auditor-bootstrap-verify .
docker run --rm -v "$PWD:/work" -w /work --entrypoint bash auditor-bootstrap-verify -euo pipefail -c '
source toolchain.env
[[ $(ghc --numeric-version) == "$GHC_VERSION" ]]
[[ $(cabal --numeric-version) == "$CABAL_VERSION" ]]
sqlite_version=$(sqlite3 --version)
[[ ${sqlite_version%% *} == "$SQLITE_VERSION" ]]
rm -rf dist-newstyle
cabal build all
cabal test all --test-show-details=direct 2>&1 | tee /tmp/smoke.log
grep -F beam-sqlite-smoke /tmp/smoke.log
grep -F fleece-serialization-smoke /tmp/smoke.log
cabal run auditor -- --help
cabal run auditor -- scan --help
cabal run auditor -- export --help
mkdir -p dist
cp dist-newstyle/cache/plan.json dist/plan.json
cabal clean
cabal build all
binary=$(cabal list-bin exe:auditor)
cp "$binary" dist/auditor
./dist/auditor --help > dist/root.help
for cmd in scan export; do
  ./dist/auditor "$cmd" --help > "dist/$cmd.help"
done
reject() {
  if ./dist/auditor "$@" >/tmp/out 2>/tmp/err; then echo "Unexpected acceptance of $*" >&2; exit 1; else status=$?; fi
  [[ $status -lt 126 ]]
  test -s /tmp/err
}
reject
reject serve
reject unknown
reject --unknown
for cmd in scan export; do
  reject "$cmd" --unknown
  reject "$cmd" unexpected
done
'
python3 - <<'PY'
from pathlib import Path
import json, re
assert Path('dist/auditor').read_bytes()[:4] == b'\x7fELF'
plan = json.loads(Path('dist/plan.json').read_text())['install-plan']
units = {unit['id']: unit for unit in plan}
roots = [unit for unit in plan if unit.get('component-name') == 'exe:auditor' and unit.get('style') == 'local']
assert len(roots) == 1, 'Expected local auditor executable'
pending = [roots[0]['id']]
seen = set()
while pending:
    key = pending.pop()
    if key in seen: continue
    seen.add(key)
    pending.extend(units[key].get('depends', []))
names = {units[key]['pkg-name'] for key in seen}
required = {'optparse-applicative','json-fleece-core','json-fleece-aeson','beam-core','beam-sqlite'}
assert required <= names, required - names
root = Path('dist/root.help').read_text()
assert re.search(r'Usage:\s+auditor\b', root)
section = re.search(r'(?im)^\s*(?:available )?commands:\s*\n((?:[ \t]+[^\n]+\n?)+)', root)
assert section, root
rows = section.group(1).splitlines()
indent = min(len(row)-len(row.lstrip()) for row in rows if row.strip())
commands = [row.split()[0] for row in rows if row.strip() and len(row)-len(row.lstrip()) == indent]
assert sorted(commands) == ['export','scan'], commands
for cmd in ['scan','export']:
    help_text = Path(f'dist/{cmd}.help').read_text()
    assert re.search(r'Usage:\s+auditor\s+' + cmd + r'\b', help_text), help_text
    assert '--help' in help_text
PY
