#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.production -t auditor-production-test .
mkdir -p dist
docker run --rm --network none -v "$PWD:/work" -w /work auditor-production-test bash tests/production-check.sh
test -x dist/auditor
