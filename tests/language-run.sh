#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/Language.hs ]]; then
  echo 'Missing offline language classification API Auditor.Language' >&2
  exit 1
fi
docker build -f tests/Dockerfile.language -t auditor-language-test .
mkdir -p dist
docker run --rm --network none -v "$PWD:/work" -w /work auditor-language-test bash tests/language-check.sh
test -x dist/auditor
