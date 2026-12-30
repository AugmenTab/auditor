#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.export -t auditor-release-verification .
mkdir -p dist
fixture=$(mktemp -d)
container=$(docker run -d --rm --network none -v "$PWD:/work:ro" -v "$fixture:/fixture" -v "$PWD/dist:/release" -w /build auditor-release-verification sleep infinity)
cleanup() {
  docker rm -f "$container" >/dev/null
  rm -rf "$fixture"
}
trap cleanup EXIT
docker exec "$container" bash /work/tests/release-native.sh
python3 tests/archive-check.py "$container" "$fixture"
python3 tests/archive-matrix.py
test -x dist/auditor-linux
