from pathlib import Path
import re

read = lambda name: Path(name).read_text()
images = [line.split()[1] for line in read('Dockerfile').splitlines() if re.match(r'(?i)^FROM\s', line)]
assert images and all(re.fullmatch(r'[^\s]+@sha256:[0-9a-f]{64}', image) for image in images), 'Pin each verification base image by digest'
versions = read('toolchain.env')
for key in ['GHC_VERSION', 'CABAL_VERSION', 'SQLITE_VERSION']:
    assert re.search(rf'^{key}=\d+(?:\.\d+)+$', versions, re.M), key
freeze = read('cabal.project.freeze')
project = read('cabal.project')
assert re.search(r'index-state\s*:[^\n]*\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', project + '\n' + freeze), 'Missing dated package index state'
for package in ['optparse-applicative','json-fleece-core','json-fleece-aeson','beam-core','beam-sqlite']:
    assert re.search(r'(?<![\w-])' + re.escape(package) + r'\s*==\s*\d+(?:\.\d+)+', freeze), package
readme = read('README.md')
for phrase in ['Linux','GHC','Cabal','SQLite','cabal.project.freeze','cabal build all','cabal test all','cabal run auditor -- --help','cabal run auditor -- scan --help','cabal run auditor -- export --help']:
    assert phrase.lower() in readme.lower(), phrase
assert Path('.gitignore').is_file()
