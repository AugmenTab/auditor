#!/usr/bin/env bash
set -euo pipefail
repo=$1
shift
if [[ ! -d $repo ]]; then
  git init -q -b main "$repo"
  git -C "$repo" config user.name SentinelAuthor
  git -C "$repo" config user.email sentinel@mail.invalid
  # Give Beta a main branch that starts without any eligible commit.
  if [[ $repo == HiddenB ]]; then
    GIT_AUTHOR_DATE=2020-01-01T00:00:00Z GIT_COMMITTER_DATE=2020-01-01T00:00:00Z \
      git -C "$repo" commit -q --allow-empty --author='Other <other@mail.invalid>' -m SentinelMessage
  fi
fi
cd "$repo"
for day in "$@"; do
  date=${day}T12:00:00Z
  case $day in
    2021-01-01) date=2020-12-31T23:30:00-02:00 ;;
  esac
  if [[ $repo == HiddenA && $day == 2021-01-05 ]]; then
    rm SentinelPath.py
  else
    echo "print('SentinelSource $repo $day')" >> SentinelPath.py
  fi
  git add -A
  GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=2026-04-01T00:00:00Z git commit -qm SentinelMessage
  git rev-parse HEAD
done
