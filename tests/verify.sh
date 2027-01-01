#!/usr/bin/env bash
# Run the full suite or pass groups by name.
set -euo pipefail
cd "$(dirname "$0")/.."
docker build -t auditor-verify .
mkdir -p dist
docker run --rm --network none -v "$PWD:/work:ro" -v "$PWD/dist:/release" \
  auditor-verify bash /work/tests/check.sh "$@"
