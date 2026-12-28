#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.config -t auditor-config-test .
docker run --rm -v "$PWD:/work" -w /work auditor-config-test bash -euo pipefail -c '
  cabal build exe:auditor
  mkdir -p dist
  cp "$(cabal list-bin exe:auditor)" dist/auditor
  for cmd in scan export; do
    dist/auditor "$cmd" --help > /tmp/help
    grep -q -- --config /tmp/help || { echo "$cmd help lacks --config" >&2; exit 1; }
  done
  cabal exec -- ghc -dynamic -isrc -outputdir /tmp/config-obj tests/ConfigAcceptance.hs -o /tmp/config-test
  /tmp/config-test
  bash tests/config-cli.sh
'
