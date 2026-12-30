#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/Scan.hs ]]; then
  echo 'Missing incremental scan coordinator Auditor.Scan' >&2
  exit 1
fi
docker build -f tests/Dockerfile.scan -t auditor-scan-test .
docker run --rm --network none -v "$PWD:/work" -w /work auditor-scan-test bash tests/scan-check.sh tests/ScanAcceptance.hs
