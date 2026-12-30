# Auditor 0.1 release review on Linux aarch64

## Verification boundary

The implementer ran `bash tests/release-run.sh` on Linux aarch64. The pinned
`tests/Dockerfile.export` image supplied GHC 9.6.7, cabal-install 3.14.1.1,
SQLite 3.34.1 and prepared dependencies from the project and freeze files.
The fresh container built the application and tests from source with networking
disabled. All components built, the smoke suite passed and all three help
screens worked. Invalid commands, unknown options and missing config arguments
failed. The installed binary and `dist/auditor-linux` came from the same
`--disable-executable-dynamic` build. `ldd` resolved glibc, GMP and SQLite
with no missing or Haskell shared libraries. The dependency store remained
present in the harness. As a separate runtime check I installed the rebuilt
artifact in a temporary directory on the Ubuntu aarch64 VM without GHC on
PATH. The README demo ran there without Docker. Python's SQLite module
confirmed +2/−1 and the expected February 29 assisted and March 2 independent
assignments in both ledger and snapshot. Fresh Debian/GHCup provisioning,
other architectures including x86_64 and other operating systems are unverified.

## Section 6 findings

| Requirement | Implementation review | Evidence and limitations |
| --- | --- | --- |
| 6.1 Local history | `src/Auditor/Git.hs` restricts transports, hooks and inherited settings. `src/Auditor/History.hs` selects local and remote-tracking branches and matches structured identities. `src/Auditor/Changes.hs` uses NUL-delimited Git statistics and rename detection. | Production scenarios 1, 4 and 8 exercise aliases, odd paths, dirty checkout and incomplete sources. Upstream state and merge-only edits can be missing. |
| 6.2 Durability | `src/Auditor/Scan.hs` skips completed source/token pairs and records results per commit. `src/Auditor/Ledger.hs` uses SQLite locks and savepoints with versioned schema and keys in `src/Auditor/Ledger/Schema.hs`. | Scenarios 2–4, 7 and 14 cover interruption, contention, rollback, old dates and repaired objects. New IDs can repeat equivalent edits. |
| 6.3 Classification | `src/Auditor/Language.hs` applies exclusions and overrides per historical side, then intersects bundled catalog, interpreter, modeline and syntax hints. | Scenarios 8, 11 and 14 separate valid uncertainty from missing content. Heuristics can miss syntax. Completed entries retain earlier classifications. |
| 6.4 Declarations | `src/Auditor/Config.hs` validates modes and ranges. The scan applies declarations to retained UTC dates separately from counts. | Scenarios 5 and 13 verify inclusive overrides and offline corrections. Modes are self-reported and may be unassigned. |
| 6.5 Metrics | `src/Auditor/Metrics.hs` groups observed language activity by distinct UTC dates with overall and mode totals. | Scenarios 5 and 13 check deletion days, overlap, nulls and 30 days across six inclusive years averaging five. Gaps can reflect missing observations. |
| 6.6 Storage and privacy | Beam models SQLite tables and queries. Lower-level SQLite handles locking and `VACUUM INTO`. `app/Main.hs` stages the snapshot and writes `summaryJSON` from `src/Auditor/Summary.hs`, which calls the Fleece Aeson backend with `summarySchema` and nested schemas. | Scenarios 6, 7, 10 and 13 cover WAL, private markers, independent JSON decoding and standalone recovery. The snapshot retains private commit identifiers. Review language labels and dates before sharing JSON. A failed export can leave a mismatched pair. |

## Section 8 evidence and section 9 acceptance

The [numbered matrix](Archival-Acceptance.md) gives the runnable checks for
1–11 and 13–14. Scenario 12 remains deferred indefinitely under the language-only
amendment. `src/Auditor.hs` defines the two optparse-applicative commands and
`app/Main.hs` runs the parser before loading configuration. The installed CLI
passed the synthetic archive fixture including resume, exact recovered records,
assignments, coverage and offline export. The production, export, authorship
and metrics runners also passed separately.

For scenarios 9 and 10 the shipped example produced two commits and Python
churn of +2/−1, matching Git before and after an unchanged repeat. Both
export files passed byte comparison after simulated transfer. With clones
disconnected, the recovered snapshot passed integrity and foreign-key checks,
retained the sample and supported another export. No personal history or real
off-device transfer was tested. Both remain user responsibilities.

**Independent approval is outstanding.** The Supervisor must rerun the matrix
checks in a clean environment, inspect the artifact, encoding path and privacy
boundaries, and confirm every retained scenario against the PRD. Withhold
release acceptance for any missing evidence, failed check or unresolved
correctness finding. This implementer review found no blocking discrepancy in
the exercised synthetic workflows.
