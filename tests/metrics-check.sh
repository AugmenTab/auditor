#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/Metrics.hs ]]; then
  echo 'Auditor.Metrics full-ledger metrics API is missing' >&2
  exit 1
fi
cabal build exe:auditor
cabal exec -- ghc -dynamic -isrc -outputdir /tmp/metrics-obj "$1" -o /tmp/metrics-acceptance
TZ=UTC0 /tmp/metrics-acceptance /tmp/utc.sqlite
TZ=EST5 /tmp/metrics-acceptance /tmp/west.sqlite
