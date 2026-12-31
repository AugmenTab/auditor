#!/usr/bin/env bash
# Run all checks or name one group. Always build from a read-only checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
groups=(bootstrap config ledger history changes language scan authorship metrics summary production export remediation archive release)
if (($#)); then groups=("$@"); fi
for script in tests/*.sh tests/archive/*.sh; do bash -n "$script"; done
for check in tests/{bootstrap_metadata,*-docs,summary-review}.py; do python3 "$check"; done
docker build -t auditor-verify .
fixture=$(mktemp -d)
mkdir -p dist
container=$(docker run -d --rm --network none -v "$PWD:/work:ro" -v "$fixture:/fixtures" -v "$PWD/dist:/release" auditor-verify sleep infinity)
cleanup() {
  docker rm -f "$container" >/dev/null
  rm -rf "$fixture"
}
trap cleanup EXIT
run() { docker exec "$container" "$@"; }
run bash -euc '
  cp -a /work/{app,src,test,tests,examples} .
  cabal build all
  cabal test all --test-show-details=direct
  ln -s "$(cabal list-bin exe:auditor)" /tmp/auditor
  ln -s "$(cabal list-bin test:smoke)" /tmp/acceptance
  cp /tmp/auditor /fixtures/auditor
  cp dist-newstyle/cache/plan.json /fixtures/
'
run bash tests/bootstrap-check.sh
python3 tests/bootstrap-plan.py "$fixture"
for group in "${groups[@]}"; do
  echo "Verifying $group"
  case "$group" in
    remediation) run bash tests/remediation-check.sh; python3 tests/remediation-check.py "$fixture" ;;
    config) run /tmp/acceptance config; run bash tests/config-cli.sh ;;
    summary) run env TZ=EST5 /tmp/acceptance summary; run bash tests/encoding-check.sh ;;
    export|archive|release)
      mkdir "$fixture/$group"
      run ln -sfn "/fixtures/$group" /fixture
      if [[ $group == export ]]; then
        run /tmp/auditor export --help > "$fixture/$group/help"
        python3 tests/export-check.py "$container" "$fixture/$group"
      else
        if [[ $group == release ]]; then run bash tests/release-native.sh; fi
        python3 tests/archive-check.py "$container" "$fixture/$group"
      fi ;;
    bootstrap) : ;;
    ledger|history|changes|language|scan|authorship|metrics|production)
      run bash "tests/$group-check.sh" ;;
    *) echo "Unknown group $group" >&2; exit 1 ;;
  esac
done
