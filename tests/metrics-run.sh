#!/usr/bin/env bash
set -euo pipefail
docker build -f tests/Dockerfile.metrics -t auditor-metrics-test .
docker run --rm -v "$PWD:/work" -w /work auditor-metrics-test bash tests/metrics-check.sh tests/MetricsAcceptance.hs
