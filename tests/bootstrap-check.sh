#!/usr/bin/env bash
set -euo pipefail
reject() {
  if /tmp/auditor "$@" >/tmp/out 2>/tmp/err; then echo "Unexpected acceptance of $*" >&2; exit 1; else status=$?; fi
  [[ $status -lt 126 ]]
  test -s /tmp/err
}
reject
reject serve
reject unknown
reject --unknown
for cmd in scan export; do
  reject "$cmd" --unknown
  reject "$cmd" unexpected
done
reject export --summary-version 3
reject scan --summary-version 2
/tmp/auditor --help > /fixtures/root.help
for cmd in scan export; do /tmp/auditor "$cmd" --help > "/fixtures/$cmd.help"; done
