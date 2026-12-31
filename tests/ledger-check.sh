#!/usr/bin/env bash
set -euo pipefail
if [[ ! -f src/Auditor/Ledger.hs ]]; then
  echo 'Auditor.Ledger persistence API is missing' >&2
  exit 1
fi
cabal build exe:auditor
cabal exec -- ghc -dynamic -isrc -outputdir /tmp/ledger-obj "$1" -o /tmp/ledger-acceptance
mkdir -p /tmp/private-repository-fixture
/tmp/ledger-acceptance
ledger=/tmp/private-repository-fixture/activity.sqlite
sqlite3 "$ledger" 'PRAGMA integrity_check' | grep -Fx ok
sqlite3 "$ledger" .dump > /tmp/ledger-dump
sqlite3 "$ledger" .schema > /tmp/ledger-schema
for value in sourceA sourceB Haskell extension independent complete; do
  grep -Fq "$value" /tmp/ledger-dump || { echo "missing persisted fixture $value" >&2; exit 1; }
done
if grep -Ei 'private-repository-fixture|private-example@invalid|PRIVATE_SENTINEL|import Network\.Wai|/home/|/checkout/' /tmp/ledger-dump; then
  echo 'sensitive fixture data persisted' >&2
  exit 1
fi
if grep -Ei '([[:alnum:]_]*(path|email|message|patch|blob|raw_import|rawimport|source_text|sourcetext|contributor|author_name|authorname)[[:alnum:]_]*)' /tmp/ledger-schema; then
  echo 'prohibited persistence column' >&2
  exit 1
fi
for table in commits language_counts classifications; do
  count=$(sqlite3 "$ledger" "SELECT count(*) FROM $table")
  [[ $count -gt 0 ]]
  if sqlite3 "$ledger" "INSERT INTO $table SELECT * FROM $table LIMIT 1" 2>/tmp/duplicate-error; then
    echo "duplicate accepted by $table" >&2
    exit 1
  fi
  grep -Ei 'unique constraint|primary key' /tmp/duplicate-error
  [[ $(sqlite3 "$ledger" "SELECT count(*) FROM $table") = "$count" ]]
done
find src/Auditor -type f \( -name Ledger.hs -o -path '*/Ledger/*.hs' \) -exec cat {} + > /tmp/ledger-code
for term in 'Database.Beam' 'Generic' 'Beamable' 'PrimaryKey' 'DatabaseSettings' 'runBeamSqlite' 'select' 'all_'; do
  grep -Fq "$term" /tmp/ledger-code || { echo "missing Beam model or query: $term" >&2; exit 1; }
done
if grep -E 'Database\.(Persist|Esqueleto)|LANGUAGE.*TemplateHaskell' /tmp/ledger-code; then
  echo 'unexpected ORM or generated schema' >&2
  exit 1
fi
