#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.export -t auditor-export-test .
mkdir -p dist
fixture=$(mktemp -d)
container=$(docker run -d --rm --network none -v "$PWD:/work" -v "$fixture:/fixture" -w /build auditor-export-test sleep infinity)
cleanup() {
  docker rm -f "$container" >/dev/null
  rm -rf "$fixture"
}
trap cleanup EXIT
docker exec "$container" bash -ec 'cp -a /work/app /work/src /work/test .'
docker exec "$container" cabal build all
docker exec "$container" cabal test all
docker exec "$container" cabal run auditor -- export --help | tee "$fixture/help"
docker exec "$container" bash -euc '
  cp "$(cabal list-bin exe:auditor)" /work/dist/auditor
  cabal exec -- ghc -dynamic -isrc -outputdir /tmp/owner-obj /work/tests/ExportOwner.hs -o /tmp/export-owner
  cabal exec -- ghc -dynamic -isrc -outputdir /tmp/summary-obj /work/tests/SummaryAcceptance.hs -o /tmp/summary-acceptance
  TZ=EST5 /tmp/summary-acceptance
'
test -x dist/auditor
python3 tests/export-check.py "$container" "$fixture"
python3 tests/summary-review.py
