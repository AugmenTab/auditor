from pathlib import Path
import json, re, sys
assert Path(sys.argv[1]).joinpath('auditor').read_bytes()[:4] == b'\x7fELF'
plan = json.loads(Path(sys.argv[1]).joinpath('plan.json').read_text())['install-plan']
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
print("Dependency closure:", len(names), "packages")

root = Path(sys.argv[1]).joinpath('root.help').read_text()
assert re.search(r'Usage:\s+auditor\b', root)
section = re.search(r'(?im)^\s*(?:available )?commands:\s*\n((?:[ \t]+[^\n]+\n?)+)', root)
assert section, root
rows = section.group(1).splitlines()
indent = min(len(row)-len(row.lstrip()) for row in rows if row.strip())
commands = [row.split()[0] for row in rows if row.strip() and len(row)-len(row.lstrip()) == indent]
assert sorted(commands) == ['export','scan'], commands
for cmd in ['scan','export']:
    help_text = Path(sys.argv[1]).joinpath(f'{cmd}.help').read_text()
    assert re.search(r'Usage:\s+auditor\s+' + cmd + r'\b', help_text), help_text
    assert '--help' in help_text
