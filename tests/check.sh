#!/usr/bin/env bash
# All fixture files and processes live on the same isolated Linux filesystem.
set -euo pipefail
groups=(bootstrap config ledger history changes language scan authorship assistance services selection finish shared metrics summary production export remediation archive release)
if (($#)); then groups=("$@"); fi
(
  cd /work
  for script in tests/*.sh tests/archive/*.sh; do bash -n "$script"; done
  for check in tests/{bootstrap_metadata,*-docs,summary-review}.py; do python3 "$check"; done
)
cp -a /work/{app,src,test,tests,examples} .
cabal build all
cabal test all --test-show-details=direct
mkdir /fixtures
ln -s "$(cabal list-bin exe:auditor)" /tmp/auditor
ln -s "$(cabal list-bin test:smoke)" /tmp/acceptance
ln -s /tmp/auditor /fixtures/auditor
ln -s "$PWD/dist-newstyle/cache/plan.json" /fixtures/plan.json
for group in "${groups[@]}"; do
  echo "Verifying $group"
  case "$group" in
    bootstrap) bash tests/bootstrap-check.sh; python3 tests/bootstrap-plan.py /fixtures ;;
    remediation) bash tests/remediation-check.sh; python3 tests/remediation-check.py /fixtures ;;
    config) /tmp/acceptance config; bash tests/config-cli.sh ;;
    summary) TZ=EST5 /tmp/acceptance summary; bash tests/encoding-check.sh ;;
    export|archive|assistance|services|selection|finish|shared|release)
      mkdir "/fixtures/$group"
      ln -sfn "/fixtures/$group" /fixture
      if [[ $group == export ]]; then
        bash tests/uri-check.sh
        /tmp/auditor export --help > /fixture/help
        (cd /fixture && python3 /work/tests/export-check.py)
      elif [[ -f tests/$group-check.py && $group != archive ]]; then
        (cd /fixture && python3 -B "/work/tests/$group-check.py")
      else
        if [[ $group == release ]]; then bash tests/release-native.sh; fi
        (cd /fixture && python3 /work/tests/archive-check.py)
      fi ;;
    ledger|history|changes|language|scan|authorship|metrics|production)
      bash "tests/$group-check.sh" ;;
    *) echo "Unknown group $group" >&2; exit 1 ;;
  esac
done
