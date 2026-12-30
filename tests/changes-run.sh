#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/Changes.hs ]]; then
  echo 'Missing historical change extraction API Auditor.Changes' >&2
  exit 1
fi
docker build -f tests/Dockerfile.changes -t auditor-changes-test .
docker run --rm --network none -v "$PWD:/work" -w /work auditor-changes-test bash tests/changes-check.sh
