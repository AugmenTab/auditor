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
  mode ranges. For each source put the authoritative clone first, set `branch`
  unless it is `main`, and record any missing local history. Start a fresh ledger
  if an earlier version already scanned all branches into the old one.
- [ ] Confirm the exact AI identities, model labels and any malformed spelling
  of your own address with the
  [local preflight](../README.md#check-the-identities-before-the-first-scan)
  and a disposable ledger before the first scan. Completed commits are never
  checked again.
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
4. Before scanning, check known dates, completion IDs, counts, assignments and AI co-author results against independent records. For example, run the following in SQLite and compare with a privately recorded sample.

```sql
SELECT c.source, c.token, c.day, l.language, l.additions, l.deletions, d.mode, k.matched
FROM commits c LEFT JOIN language_counts l USING(source, token)
LEFT JOIN declarations d USING(source, token)
LEFT JOIN co_author_checks k USING(source, token)
ORDER BY c.day, c.source, c.token, l.language;
```

   This query needs schema 3 or later. For an older snapshot, omit `k.matched`
   and its join. From schema 4, also compare `SELECT * FROM service_credits`, and
   from schema 5 `SELECT * FROM finished_sources`.

5. Set `ledger` in a private config copy to the absolute recovered path. Export again in a separate empty directory while offline. Check coverage, yearly counts, churn, active days, first and last dates and inclusive-year averages against expectations for overall and each mode. Resolve discrepancies before reuse.
6. Reconnect authorized local histories under the same source IDs, adjusting path aliases if needed. Run `auditor scan --config /absolute/path/recovery.json`, verify coverage and unchanged records, then check the next known change appears once across two scans. Keep earlier verified backups until a new backup has passed recovery checks.

## Finish a source before losing its clone

Use this when you leave a job or will otherwise lose a repository for good. It
works after remote access is gone. Each source is finished separately.

1. Check that the first path's selected branch is as current as you can make
   it. Auditor does not fetch and cannot tell whether upstream has moved on.
2. Run `auditor scan --config /absolute/path/auditor.json --finish SOURCE_ID`.
   It scans that one source again, even after an earlier success. Require exit
   zero and `Source finished`. On any failure the source stays active with its
   progress kept. Repair it and run the same command again.
3. Export **afterwards** and restore that snapshot into a fresh directory as
   described above. Any earlier snapshot is stale.
4. Run the check below on the restored file, then on the live ledger. The
   columns are the status, `1` for finished, commits, latest recorded UTC author
   date, added and deleted lines. The date can be later than the last active day
   in a report, because it includes commits without any counted language. Require `complete|1|` and the same row both times. A `0`
   in the second column, or the error `no such table: finished_sources`, means
   the backup was made before the source was finished.

```sh
sqlite3 -readonly /path/to/restored/recovered.db "
  SELECT status, EXISTS (SELECT 1 FROM finished_sources WHERE source = id),
    (SELECT count(*) FROM commits WHERE source = id),
    (SELECT max(day) FROM commits WHERE source = id),
    (SELECT coalesce(sum(additions), 0) FROM language_counts WHERE source = id),
    (SELECT coalesce(sum(deletions), 0) FROM language_counts WHERE source = id)
  FROM sources WHERE id = 'SOURCE_ID';"
```

5. Scan the other sources as usual with the finished one still configured. Its
   repository is not read and may be missing. Its records, its totals and your
   mode settings for it keep working.

A finished source cannot be reopened. The ledger holds measurements. It cannot
restore code, other branches, stashes or uncommitted work, and Auditor never
says whether a clone can be deleted. Check the clone yourself first.

## PRD section 8 evidence

Run `bash tests/verify.sh` from the project root with Docker.
Only image preparation needs network access. The runner builds and tests all
components from a read-only checkout with container networking disabled.
The commands below also work independently. The release group repeats the
archive fixture on the installed binary. See [Release-Review.md](Release-Review.md).

Scenario | Fixture | Assertions | Evidence
--- | --- | --- | ---
1 | Production root and ordinary changes with two email aliases | Exact dated churn and four active days exclude unrelated message mentions, binary and ignored paths | `tests/verify.sh production`
2 | Duplicate branch, then an unmerged 2001 branch that is merged | Unmerged branch ignored, unchanged diff log empty, only older change added, fresh ledger agrees | `tests/verify.sh production`
3 | Kill at second diff and injected SQL abort | Durable progress, incomplete status, failed token and counts absent, retry equals uninterrupted ledger | `tests/verify.sh production`
4 | Missing Alpha with progressing Beta, moved clone and rewritten refs | Nonzero scan preserves history, healthy source advances, aliases deduplicate and replacements append | `tests/verify.sh archive` and `tests/verify.sh production`
5 | Offset timestamps, deletion and overlapping modes | Inclusive range correction without Alpha preserves churn and counts shared day once overall | `tests/verify.sh archive` and `tests/verify.sh authorship`
6 | WAL-only commit and Unicode control characters | Consistent snapshot, independent JSON schema and privacy checks, nulls, Fleece review, help and invalid option rejection | `tests/verify.sh export`
7 | Paused CLI scan and repository-free recovery | Both contenders rejected, owner completes, snapshot alone restores exact keys, counts and labels | `tests/verify.sh archive`
8 | Odd path, dirty checkout, hooks, merge and shallow clone | Worktree and Git hashes unchanged, hooks silent, merge-only diff skipped, shallow scan incomplete | `tests/verify.sh production`
9 | pinned Linux build | Build, tests, help, installed CLI, linkage and invalid arguments | `tests/verify.sh release`
10 | synthetic preservation | Git totals match after repeat and simulated transfer, verified standalone restore and offline export. Real storage remains a user step | `tests/verify.sh release`
11 | Historical `.m` files, renamed deletion and extensionless scripts | Mercury deletion, Objective-C and Python counts exact, uncertain lines unresolved without retry | `tests/verify.sh production`
12 | Deferred indefinitely | Outside language-only scope | No execution
13 | Alpha and Beta regenerated from `tests/archive/history.sh` | Separate incomplete export, exact rows after resume and unchanged repeat, snapshot-only restore without repositories, five days in 2021 and 25 in 2026, four zero years, average five, single and empty modes, private markers absent, one new delta after restore and repeat | `tests/verify.sh archive` and `tests/verify.sh metrics`
14 | Removed eligible Objective-C blob | Nonzero incomplete scan with no partial rows, local repair and two scans match reference without rediff | `tests/verify.sh production`

## Branch selection checks

Run `bash tests/verify.sh selection config history` for the following cases.
Every scan also compares the repositories byte for byte, runs twice and runs
the documented preflight on the same commits.

Case | Assertions
--- | ---
Selection | Default `main`, explicit `master`, `release/stable` beside `release/stable-old`, and names rejected before the ledger opens
Ordinary clone | Local `main` ahead and behind, stale `origin/HEAD`, tags named `main` and `origin/main`, another or detached checkout, missing tracking ref beside a local branch, remote not named `origin`
Other layouts | Bare with and without the tracking ref, no remote, unborn branch, and linked worktrees of all three
Broken selection | Garbage, dangling, cross-namespace, missing-commit and non-commit refs, and corrupt repository settings. None falls back
Unreadable refs | An unreadable ref or directory, alone or over an older packed value. The scan and preflight both fail, then include the newer commit once access returns
History | Unmerged, merged, squashed, rewritten and re-selected branches, a ref that moves during the scan, and advances between scans
Aliases | A divergent or later clone adds nothing and never replaces the first. Lost and damaged commits and blobs are recovered from it
Isolation | No transport contacted, no mutating Git command, other sources unaffected

## Finished source checks

Run `bash tests/verify.sh finish export` for the following cases. The check
documented above runs as written.

Case | Assertions
--- | ---
Final scan | Only the target is read. A commit added after an earlier success is included. First scan, zero eligible commits and a repeated request
Unknown source | Rejected without creating or migrating a ledger
Failures | Missing branch, a newer ref hidden behind an older packed one, shallow clone, missing blob and commit, undecodable message, rejected commit, rejected mode change, rejected final write and a killed scan. Each stays unfinished with its progress, then matches an uninterrupted reference
Recovery | Restored pre-finish and post-finish snapshots. Only the second has the final state and activity
Afterwards | Clone gone, no Git call for it, unchanged totals in the JSON report, offline mode changes, one source advancing and one unavailable with exactly one counted incomplete
State | Omitted sources keep it. Reappearing repositories and changed branches are ignored
Migration | Schemas 1 to 4, populated and empty, export in place, roll back a failed migration byte for byte and gain no finished source

## AI co-author checks

Run `bash tests/verify.sh assistance config export` for the following cases.
All commits, addresses and ledgers are synthetic.

Case | Assertions
--- | ---
Trailer matrix | 21 commits by personal, other and agent authors, with personal co-authorship on and off and with email and name aliases. Exact evidence and mode per commit, across duplicate refs and a clone alias
Precedence | Range, source default, evidence, fallback and unassigned, edited while the clones are absent
Shared day | One commit per mode on one UTC day in one language. One overall day, one day in each mode, unchanged churn in every report version
Repair | Missing blob, missing commit, undecodable message and rejected write leave no partial rows. One result after repair
Interruption | Killed at the second diff. The stored commit already has its evidence and mode
Recovery | Snapshot alone keeps the evidence. Overrides can be applied and removed without clones
Compatibility | Schema 1 to 4 ledgers, populated and empty, export unchanged and migrate with no invented evidence. Contradictory markers are rejected and earlier exports survive
Privacy | No configured address, agent name, message text or path in diagnostics, snapshots or JSON

## AI service and address alias checks

Run `bash tests/verify.sh services config export` for the following cases.
The raw commits are read back to confirm that Git stored each malformed address.

Case | Assertions
--- | ---
Address aliases | Both malformed forms as author and co-author, alone or with names, co-authors on and off, near misses, unlisted malformed trailers, empty addresses and raised precedence over names
Credits | Both trailer keys, several addresses, name-only and address-only values, with and without brackets, unlisted addresses beside familiar names, prose, repeats and several services on one commit
Models and versions | Exact labels, either order, text versions such as 5.10, hyphens, closing notes, dates and unfamiliar words that leave only the service
Preflight | Conflicting trailer separators, output encoding, a replacement ref and a graft file each leave the listing unchanged. Removing any one guard changes it
Eligibility | AI credits alone never qualify a commit. A personal co-author beside one does
Metrics | Shared days across services, sources, modes and languages, a multi-year gap, a deletion-only commit, a binary-only commit and the unknown group. The whole version 3 tree is compared, with versions 1 and 2 unchanged
Policy | Overrides, ranges, fallback and detector changes while clones are absent. Credits never change
Durability | Rejected credit, killed scan, undecodable message, repeat scans, clone aliases and snapshot-only recovery
Compatibility | Schema 1 to 4 ledgers export version 3 in place, then migrate with no invented service. Every contradictory marker is rejected

## Shared commit checks

Run `bash tests/verify.sh shared` for the following cases.

Case | Assertions
--- | ---
Fork | A source and a fork with one more commit give the same report as the fork alone, in every version and in either order
Records | The ledger keeps both copies, repeats unchanged and gives the same report from a restored snapshot
Conflicting modes | The source ID that sorts first decides the mode. Churn never changes
Mixed evidence | A copy with language activity is used over an unresolved one from an older rule set, whichever ID sorts first. Lines, modes, services and provenance match the newer copy alone, also after a restore
Different services | When both copies are assisted, only the chosen copy's service appears
New IDs | A rewritten copy of a commit counts again

## Remediation checks

Run `bash tests/verify.sh remediation export` to exercise the following cases.

- Gitlinks added, updated and removed, mixed Python edits, and transitions to
  and from a regular Black file. No submodule commit objects are present.
- Aliases in both orders with the first deciding the history, split object stores, total failure with no partial
  records and successful retry. An alias with only an unrelated author’s
  new commit supplies a missing Rust blob in both orders. SQLite and v2
  JSON distinguish syntax evidence from unresolved .rs activity.
- A schema 1 fixture from the reviewed release, export before migration, scan
  migration preserving dormant records, mixed rule versions, immutable prior
  overrides, unresolved additions and deletions, backup and offline re-export.
- Black creation, edits, deletion, renames in both directions, exclusions, UTC
  boundaries, exact metrics and decoded v1 and v2 reports.
- Rejected inputs and busy ledgers preserve previously successful products.
  This includes a v1 marker with any later table, a v2, v3 or v4
  marker with a later table and a v3, v4 or v5 marker missing any table.
  Genuine v1 and initialized zero-activity ledgers export successfully.
