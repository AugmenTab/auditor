#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.authorship -t auditor-authorship-test .
mkdir -p dist
docker run --rm --network none -v "$PWD:/work" -w /work auditor-authorship-test bash tests/authorship-check.sh
test -x dist/auditor
