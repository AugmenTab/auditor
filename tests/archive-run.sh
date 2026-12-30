#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.export -t auditor-archive-test .
fixture=$(mktemp -d)
container=$(docker run -d --rm --network none -v "$PWD:/work:ro" -v "$fixture:/fixture" -w /build auditor-archive-test sleep infinity)
cleanup() {
  docker rm -f "$container" >/dev/null
  rm -rf "$fixture"
}
trap cleanup EXIT
docker exec "$container" bash -ec 'cp -a /work/app /work/src /work/test .'
docker exec "$container" cabal build all
docker exec "$container" cabal test all
docker exec "$container" bash -ec 'cp "$(cabal list-bin exe:auditor)" /tmp/auditor && test -x /tmp/auditor'
python3 tests/archive-check.py "$container" "$fixture"
python3 tests/archive-matrix.py
