#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.ledger -t auditor-ledger-test .
docker run --rm -v "$PWD:/work" -w /work auditor-ledger-test bash tests/ledger-check.sh tests/LedgerAcceptance.hs
