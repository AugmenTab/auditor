#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/History.hs ]]; then
  echo 'Missing Auditor.History enumeration API' >&2
  exit 1
fi
docker build -f tests/Dockerfile.history -t auditor-history-test .
docker run --rm --network none -v "$PWD:/work" -w /work auditor-history-test bash tests/history-check.sh
