#!/usr/bin/env bash
set -euo pipefail
TZ=UTC0 /tmp/acceptance metrics /tmp/utc.sqlite
TZ=EST5 /tmp/acceptance metrics /tmp/west.sqlite
