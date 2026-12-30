# Archival acceptance and recovery

## User preservation checklist

- [ ] First complete the [synthetic walkthrough](../README.md) and recovery
  below. The release rehearsal simulates transfer within one machine. Only
  the user can perform private preservation and confirm physical storage.
- [ ] Select only authorized local sources. Check confidentiality, licensing
  and permission to retain identifiers, counts, dates and assignments and to
  back them up. Omit disallowed histories. Keep private files and output off
  CI, agent systems and public repositories.
- [ ] Set `umask 077`. Prepare private config and ledger directories, group
  clone aliases under stable IDs and review exact identities, exclusions and
  mode ranges. Record intended branches and any missing local history.
- [ ] Independently sample a known matching root or ordinary commit with one
  eligible text file. In its local clone set `commit` to the full Git ID and run
  `git show --root -M --numstat --format='%H %at' "$commit"`. Record the two
  numeric columns (added, deleted), language and expected mode. Convert the
  author epoch with `date -u -d @SECONDS +%F` using the printed seconds.
- [ ] Run `auditor scan --config /absolute/path/auditor.json` twice without
  changing refs. Check exit status and coverage each time. Compare the query
  below on the live ledger after each pass with the independent sample.
  Require identical totals and one completion per source and commit. For the
  example, `git -C repos/main log --root --numstat --format= -- sample.py`
  gives two additions and one deletion across two commits. Resolve mismatches
  and gaps before claiming complete preservation.
- [ ] Complete steps 1–6 below. Record the date, verified off-device location
  under your control, read-back result and successful recovery privately.
  Use existing authorized storage. No upload or purchase is required.

## Fresh-directory recovery

1. Finish scanning and record any incomplete coverage. Keep configuration, source IDs, aliases and authorship rules privately backed up separately. In a new private directory with `umask 077`, run `auditor export --config /absolute/path/auditor.json`. Use an absolute ledger path. Require exit zero and both `snapshot.sqlite` and `summary.json`. Discard a failed pair and retry in another empty directory. The summary can reveal activity patterns and cannot restore the ledger.
2. Keep the original backup untouched. Copy both products to encrypted storage you control on another device. Read back and compare each with `cmp` or verify SHA-256 checksums recorded at export. Keep this verified copy off-device. The automated test simulates transfer locally and checks byte equality. Physical custody and off-device verification remain user steps.
3. With repositories disconnected, make an empty private directory. Copy **only** the verified snapshot there as `recovered.db`. Never overwrite a live ledger or bring along `-wal`, `-shm` or journal files. Compare bytes before opening. Run `sqlite3 -readonly recovered.db 'PRAGMA integrity_check; PRAGMA foreign_key_check;'` and require exactly `ok`. Stop on any error or extra rows and try another verified backup.
4. Before scanning, check known dates, completion IDs, counts and assignments against independent records. For example, run the following in SQLite and compare with a privately recorded sample.

```sql
SELECT c.source, c.token, c.day, l.language, l.additions, l.deletions, d.mode
FROM commits c LEFT JOIN language_counts l USING(source, token)
LEFT JOIN declarations d USING(source, token)
ORDER BY c.day, c.source, c.token, l.language;
```

5. Set `ledger` in a private config copy to the absolute recovered path. Export again in a separate empty directory while offline. Check coverage, yearly counts, churn, active days, first and last dates and inclusive-year averages against expectations for overall and each mode. Resolve discrepancies before reuse.
6. Reconnect authorized local histories under the same source IDs, adjusting path aliases if needed. Run `auditor scan --config /absolute/path/recovery.json`, verify coverage and unchanged records, then check the next known change appears once across two scans. Keep earlier verified backups until a new backup has passed recovery checks.

## PRD section 8 evidence

Run these commands from the repository root with Docker and Python 3. Image preparation may fetch dependencies. The release runner installs the native binary and runs the same archive fixture as `tests/archive-run.sh`. See [Release-Review.md](Release-Review.md) for findings and the independent acceptance gate. The pinned Linux archive runner runs `cabal build all` and `cabal test all` and invokes the resulting CLI with container networking disabled. Each command must exit zero. The fixtures use synthetic histories only.

```sh
bash tests/release-run.sh
bash tests/archive-run.sh
bash tests/production-run.sh
bash tests/export-run.sh
bash tests/authorship-run.sh && bash tests/metrics-run.sh
```

Scenario | Fixture | Assertions | Evidence
--- | --- | --- | ---
1 | Production root and ordinary changes with two email aliases | Exact dated churn and four active days exclude unrelated message mentions, binary and ignored paths | `tests/production-run.sh`
2 | Duplicate branch and newly visible 2001 remote-tracking commit | Unchanged diff log empty, only older change added, fresh ledger agrees | `tests/production-run.sh`
3 | Kill at second diff and injected SQL abort | Durable progress, incomplete status, failed token and counts absent, retry equals uninterrupted ledger | `tests/production-run.sh`
4 | Missing Alpha with progressing Beta, moved clone and rewritten refs | Nonzero scan preserves history, healthy source advances, aliases deduplicate and replacements append | `tests/archive-run.sh` and `tests/production-run.sh`
5 | Offset timestamps, deletion and overlapping modes | Inclusive range correction without Alpha preserves churn and counts shared day once overall | `tests/archive-run.sh` and `tests/authorship-run.sh`
6 | WAL-only commit and Unicode control characters | Consistent snapshot, independent JSON schema and privacy checks, nulls, Fleece review, help and invalid option rejection | `tests/export-run.sh`
7 | Paused CLI scan and repository-free recovery | Both contenders rejected, owner completes, snapshot alone restores exact keys, counts and labels | `tests/archive-run.sh`
8 | Odd path, dirty checkout, hooks, merge and shallow clone | Worktree and Git hashes unchanged, hooks silent, merge-only diff skipped, shallow scan incomplete | `tests/production-run.sh`
9 | WU15 pinned Linux build | Build, tests, help, installed CLI, linkage and invalid arguments | `tests/release-run.sh`
10 | WU15 synthetic preservation | Git totals match after repeat and simulated transfer, verified standalone restore and offline export. Real storage remains a user step | `tests/release-run.sh`
11 | Historical `.m` files, renamed deletion and extensionless scripts | Mercury deletion, Objective-C and Python counts exact, uncertain lines unresolved without retry | `tests/production-run.sh`
12 | Deferred indefinitely | Outside language-only scope | No execution
13 | Alpha and Beta regenerated from `tests/archive/history.sh` | Separate incomplete export, exact rows after resume and unchanged repeat, snapshot-only restore without repositories, five days in 2021 and 25 in 2026, four zero years, average five, single and empty modes, private markers absent, one new delta after restore and repeat | `tests/archive-run.sh` and `tests/metrics-run.sh`
14 | Removed eligible Objective-C blob | Nonzero incomplete scan with no partial rows, local repair and two scans match reference without rediff | `tests/production-run.sh`
