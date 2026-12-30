#!/usr/bin/env bash
set -euo pipefail
if [[ ! -s src/Auditor/Summary.hs ]]; then
  echo 'Missing full-ledger Fleece summary API' >&2
  exit 1
fi
docker build -f tests/Dockerfile.summary -t auditor-summary-test .
docker run --rm -v "$PWD:/work" -w /work auditor-summary-test bash -euc '
  cabal build all
  cabal test all
  cabal exec -- ghc -dynamic -isrc -outputdir /tmp/summary-obj tests/SummaryAcceptance.hs -o /tmp/summary-acceptance
  TZ=EST5 /tmp/summary-acceptance
'
