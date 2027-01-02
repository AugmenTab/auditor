# Auditor 0.1 release review on Linux aarch64

## Verification boundary

On 31 December 2026, `bash tests/verify.sh` passed on Linux aarch64 with
GHC 9.6.7, cabal-install 3.14.1.1, Git 2.30.2 and SQLite 3.34.1.
The root Dockerfile prepares the pinned dependencies and Python test runtime.
All 15 verification groups ran with networking disabled. The runner built
all Cabal components, ran `cabal test all`, checked all three help screens,
rejected invalid CLI arguments and exercised the installed release binary.
Run `bash tests/verify.sh release` for just the release rehearsal and prerequisites.

A separate Debian 12 runtime container, offline and without GHC or Cabal,
installed the stripped binary and ran the README walkthrough. The restored
snapshot reproduced Python +2 on February 29 (AI-assisted) and −1 on March 2
(independent), passed integrity and foreign-key checks and exported v2 again.
Fresh GHCup provisioning, bare-metal Linux, other architectures and other
operating systems are unverified. The tests use synthetic histories only.

## Section 6 findings

| Requirement | Implementation review | Evidence and limitations |
| --- | --- | --- |
| 6.1 Local history | `src/Auditor/Git.hs` restricts transports, hooks and inherited settings. `src/Auditor/History.hs` resolves one branch in the first path and matches structured identities. `src/Auditor/Changes.hs` uses NUL-delimited Git statistics and rename detection. | Production scenarios 1, 4 and 8 exercise aliases, odd paths, dirty checkout and incomplete sources. Upstream state and merge-only edits can be missing. |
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
assignments, coverage and offline export. The suite includes production, export, authorship and metrics fixtures.

For scenarios 9 and 10 the shipped example produced two commits and Python
churn of +2/−1, matching Git before and after an unchanged repeat. Both
export files passed byte comparison after simulated transfer. With clones
disconnected, the recovered snapshot passed integrity and foreign-key checks,
retained the sample and supported another export. No personal history or real
off-device transfer was tested. Both remain user responsibilities.

Independent re-review is outstanding. No real repositories or off-device
custody checks are part of these results.

## Remediation trace

- Export checks the schema through a read-only connection, rechecks identity
  under the operation lock and runs SQLite integrity and foreign-key checks.
  Only scan initializes or upgrades a ledger. The export group compares
  existing products byte for byte across failures including an active WAL
  writer. It also checks a committed WAL-only change and a valid empty ledger.
  Each staged product is renamed individually. A crash between renames can
  leave a mismatched pair. Use a fresh directory and require success.
- Each new completion now owns a rule row, even for no activity. The same
  transaction stores method-specific churn, unresolved volume and the
  per-language totals consumed by Metrics. Version 1 inputs retain unknown
  historical provenance. The remediation fixture starts from the schema
  captured from `f0c5868`, preserves dormant evidence, simulates an earlier
  persisted rule identifier, changes an override and ingests additional
  activity. It compares all seven tables and both decoded reports after
  snapshot-only recovery. V1 remains the default report. V2 distinguishes
  exporter metadata from historical evidence. The encoding probe substitutes
  the Fleece backend's final bytes in a separate build and verifies they
  reach both output versions unchanged.
- Historical modes survive raw parsing. Mode 160000 contributes no lines
  and triggers no blob reads. Mixed edits and both type-change directions
  retain ordinary activity. Alias candidates are grouped per source and token.
  Only local object stores of the same format participate in recovery.
  Both orders, complementary blobs, complete failure and retry are exercised.
- Black uses a local extension and color record. Explicit exclusions and
  overrides still win. The restored report shows +12/−13 over five UTC days,
  plus separate unresolved volume of +2/−2. Neither config paths nor the
  ignored Black file entered language totals.
- The generated Linguist catalog is unchanged. Non-generated production
  Haskell grew from 1,262 to 1,763 lines across 12 files, including Ormolu
  formatting. Ten Haskell test modules went from 794 to 965 lines. Other
  test files went from 46 to 29 (1,717 to 1,800 lines), including new
  regression and measurement programs. One root Dockerfile replaces the
  prior root build plus eleven test Dockerfiles.

## Independent review corrections

The follow-up to `8646353` separates candidate commit origins from available
object stores. A same-source alias with only another author's new commit
can supply a blob without contributing that commit. The incremental fixture
runs both alias orders, verifies the eligible token and repeats unchanged.

The `auditor-3` classifier records Rust function evidence as `syntax` and
keeps inconclusive `.rs` files unresolved. Earlier stored methods remain
unchanged. The ledger check rejects a v1 marker when either classification
table is present, before migration or export. Both JSON versions exercise
these rejection paths against existing backups.

## AI co-author detection

This change adds `aiCoAuthorEmails`, `fallbackMode` and ledger schema 3. Each
newly completed commit stores whether a configured address appeared in a
valid co-author trailer, in the same transaction as its activity, completion
marker and initial mode. `src/Auditor/History.hs` extracts the result apart
from eligibility, `src/Auditor/Config.hs` resolves the mode and
`src/Auditor/Ledger.hs` re-resolves stored commits on each scan. Both JSON
report versions keep their contracts.

On 1 January 2027, all 16 verification groups, including the new `assistance`
group, passed on Linux x86_64 with networking disabled. The Dockerfile pins
an arm64 base image and cannot build on that host. The run used a temporary
copy with only the digest changed, to the amd64 image of the same
`haskell:9.6.7` index. `bash tests/verify.sh` itself was not completed. This
change is unverified on Linux aarch64. Ormolu 0.3.1.0 and HLint 3.2.8
reported nothing.

Known limits:

- Detection needs exact addresses and a final paragraph made only of trailers.
  Git accepts some mixed paragraphs that Auditor records as no match.
- Results are final per completed commit. Later address changes do not
  reclassify it, and commits from older ledgers stay unchecked.
- A qualifying commit with an undecodable message stays pending and keeps its
  source incomplete.
- Work authored directly by an agent, and assistance without a trailer, are
  not detected. The fallback mode is policy, not evidence.

Independent review is outstanding. No real repository or address was used.

## AI services and historical addresses

This change adds `aiServices`, `authorAddressAliases`, ledger schema 4 and
`--summary-version 3`. `src/Auditor/Assistance.hs` turns a recognized trailer
into configured labels and a numeric version. `src/Auditor/History.hs` reads
`Assisted-by` and accepts a malformed address only when it is listed.
`src/Auditor/Ledger.hs` stores the credits in the same savepoint as the
commit's activity, completion marker and mode. `src/Auditor/Metrics.hs` unions
dates at every level. Summary versions 1 and 2 keep their contracts, and the
mode precedence is unchanged.

Migration from schemas 1, 2 and 3 keeps every record and adds no credits.
Earlier positive matches are reported with an unknown service.

On 1 January 2027, all 17 verification groups, including the new `services`
group, passed on Linux x86_64 with networking disabled and Git 2.30.2. As
before, the run used a temporary Dockerfile with only the digest changed, to
the amd64 image of the same `haskell:9.6.7` index, because the pinned arm64
image cannot run on that host. `bash tests/verify.sh` itself was not completed,
and this change is unverified on Linux aarch64. The preflight also passed on
Git 2.56.1. Ormolu 0.3.1.0 and HLint 3.2.8 reported nothing.

Known limits:

- Only configured identities and model labels are recognized. An unfamiliar
  word in a display name leaves the model and version unknown, permanently for
  that commit. Complete the preflight and a disposable scan first.
- The final paragraph must contain only trailers, as before.
- `Assisted-by` values in other formats, such as an agent and model joined by a
  colon, count only when the whole value is listed in `names`. Their model and
  version stay unknown.
- Configurations that only use `aiCoAuthorEmails` now also match those
  addresses in `Assisted-by` trailers, for newly recorded commits.
- Work authored directly by an agent, and assistance without a trailer, are
  not detected.

Independent review is outstanding. No real repository, address or message was
used.

## Selected branch and finished sources

This change adds the per-source `branch`, `auditor scan --finish` and ledger
schema 5. `src/Auditor/Config.hs` validates the branch name before the ledger
opens. `src/Auditor/History.hs` resolves one ref in the first path and walks the
resulting commit, with the other paths' object stores as alternates through
`src/Auditor/Git.hs`. `src/Auditor/Scan.hs` skips finished sources before any Git
call. `src/Auditor/Ledger.hs` writes the last success and the finished marker in
one savepoint. All three summary versions keep their contracts.

Behavior changes to check when upgrading:

- Scans count one branch instead of all of them. Recorded commits stay, so an
  older ledger keeps its wider scope. Use a fresh ledger for a selected-branch
  baseline.
- A source whose repository has no such branch is now incomplete. That includes
  an empty repository and one that uses `master` without saying so.
- The order of `paths` matters, and only the first path's refs are read.
- Migration from schemas 1 to 4 keeps every record and leaves every source active.
  Older binaries cannot read schema 5.

On 1 January 2027, all 19 verification groups, including the new `selection` and
`finish` groups, passed on Linux x86_64 with networking disabled and Git 2.30.2.
As before, the run used a temporary Dockerfile with only the digest changed, to
the amd64 image of the same `haskell:9.6.7` index, because the pinned arm64 image
cannot run on that host. `bash tests/verify.sh` itself was not completed, and this
change is unverified on Linux aarch64. The `selection`, `finish` and `services`
fixtures also passed on Git 2.56.1. Ormolu 0.3.1.0 and HLint 3.2.8 reported
nothing.

Known limits:

- Auditor cannot tell whether the local branch is current. It never fetches.
- Tracking refs are read only under `refs/remotes/origin/`, so an ordinary clone
  whose remote has another name is incomplete. A branch whose own name starts with
  `origin/`, `heads/`, `tags/` or `remotes/` cannot be selected.
- A finished source cannot be reopened.
- Object recovery from other paths needs the same Git object format.

Independent review is outstanding. No real repository was scanned.

## Export on other SQLite builds

Export used SQLite URI filenames to avoid creating a ledger. Builds without
`SQLITE_USE_URI`, such as those on Arch-based distributions, read them as
ordinary names, so every export failed. `src/Auditor/Ledger.hs` now passes the
same restriction as `sqlite3_open_v2` flags for each connection. It depends on
no compile-time or process-wide setting. `tests/uri-check.sh` runs export with
URI filenames off, before and after SQLite is initialized.

## Shared file extensions

Rule set `auditor-4` settles extensions that several Linguist languages share.
`auditor-3` left TypeScript, TSX, HTML, JSON, Markdown, YAML, SQL, plain text
and C headers unresolved, because one rare format also claims each extension.
`src/Auditor/Linguist/Heuristics.hs` ports the matching rules from Linguist's
`heuristics.yml` at the catalog's pinned revision, without a regular expression
library. Filenames, shebangs, modelines and the earlier syntax checks still come
first. Recorded commits keep their earlier classification.

Rule set `auditor-5` adds `.cs`, `.ex`, `.gd`, `.php`, `.pl`, `.sol` and `.vim`
from the same source, for C#, Elixir, GDScript, PHP, Perl, Solidity and Vim
script. Only `.vim` has a usual language. The others need matching content.

Known limits:

- As in Linguist, a marker inside a comment or string counts.
- Only languages that the catalog lists for an extension are considered, so a
  hosts list named `.txt` is Text here and Hosts File in Linguist.
- Shared extensions without a rule here, such as `.cls`, stay unresolved.

## Scan and export measurements

The timings and executable sizes below compare `f0c5868` with `8646353`.
They predate the independent review corrections.

`tests/benchmark.sh` accepts absolute executable paths inside the pinned
image. It creates a synthetic 300-commit history with multi-file edits,
repeated renames, binary changes, attributes and overlapping branches.
It scans a fresh ledger, repeats unchanged, advances the ref by 30 commits
and exports v1. Cold means an empty ledger, with no OS page-cache flush.
Both revisions recorded 330 completions and the same line totals (Python
330, Haskell 110 and Git Attributes 1, all additions).

The table shows medians of three paired runs in one Linux aarch64 container.
Each pair compares the reviewed unoptimized executable with the optimized,
stripped release. The PATH wrapper counts external Git invocations and
`git init` calls. Linux wait4 reports maximum RSS in KiB and output in
512-byte blocks, including child processes and instrumentation. Filesystem
caching, other host activity and scheduling affect these small timings.

| Operation | Seconds before → after | RSS KiB | Git calls | Scratch repos | Output blocks | Ledger bytes |
| --- | --- | --- | --- | --- | --- | --- |
| Cold | 5.1927 → 2.8412 | 36,436 → 28,316 | 3,560 → 906 | 300 → 1 | 160,176 → 133,344 | 139,264 → 212,992 |
| Repeat | 0.0519 → 0.0334 | 29,480 → 20,284 | 2 → 2 | 0 → 0 | 744 → 1,000 | 139,264 → 212,992 |
| Incremental | 0.5317 → 0.3421 | 35,696 → 26,488 | 358 → 96 | 30 → 1 | 12,904 → 15,288 | 147,456 → 225,280 |
| Export | 0.0224 → 0.0132 | 29,148 → 16,984 | 0 → 0 | 0 → 0 | 304 → 488 | 147,456 → 225,280 |

Provenance costs 76 KiB at 330 commits and increases incremental and
snapshot writes. The scanner still walks reachable metadata and loads
completed keys per source. A persistent batch reader and bounded blob cache
replace individual object processes. Raw and numstat output replace patches.
The remaining three commands per changed commit prepare the historical index,
diff and check attribute files. These preserve isolation on Git 2.30, where
a missing attribute blob can silently change binary handling. Large trees,
large individual blobs and SQLite durability per commit remain potential costs.
Daily SQL grouping and a strict fold avoid loading all relationships at export.

## Release selection

For a comparison build, keep the same Cabal freeze and index, and use
the reviewed `cabal.project` for O0 or the revised project for O1.
Prepare dependencies first with `cabal build all --only-dependencies`.
In a fresh application build directory, time
`cabal build exe:auditor --disable-executable-dynamic`, locate it with
`cabal list-bin exe:auditor --disable-executable-dynamic`, and use
`strip -o /tmp/stripped "$binary"` on a copy. Run
`bash tests/benchmark.sh "$binary" /tmp/stripped` with absolute paths.
For the reviewed revision, supply the same benchmark script from this branch.
Times below are single observations, excluding dependency preparation.

| Revision | Build | Build + strip seconds | Bytes | Cold / repeat / incremental / export seconds |
| --- | --- | --- | --- | --- |
| Reviewed | O0 | 3.162 | 84,281,896 | 5.8564 / .0440 / .5836 / .0234 |
| Reviewed | O0 stripped | 3.162 + .084 | 50,775,976 | 5.1858 / .0620 / .6236 / .0226 |
| Reviewed | O1 | 8.168 | 88,896,400 | 6.2582 / .0422 / .6129 / .0133 |
| Reviewed | O1 stripped | 8.168 + .077 | 47,031,416 | 4.5612 / .0424 / .4918 / .0152 |
| Revised | O0 | 2.844 | 84,409,136 | 3.5135 / .0313 / .3212 / .0128 |
| Revised | O0 stripped | 2.844 + .065 | 50,851,880 | 3.8712 / .0437 / .4035 / .0120 |
| Revised | O1 | 8.005 | 88,995,832 | 3.7419 / .0332 / .3834 / .0133 |
| Revised | O1 stripped | 8.005 + .070 | 47,041,888 | 3.4168 / .0310 / .3328 / .0136 |

Use Cabal's default O1 and strip only the installed copy. O1 costs about five
extra seconds of application compilation here but reduces stripped size and
peak memory. The timing variation gives little evidence that stripping alone
improves speed. `readelf -SW` shows the large symbol and string tables.
The revised O1 binary loses 41,953,944 bytes when stripped. The required
libraries are linked into the executable. The Cabal plan contains 110 packages
in the executable closure. `nm -S` identifies substantial linked code from
base, vector, Aeson and the beam-sqlite → beam-migrate → haskell-src-exts
dependency chain. No unused direct package was identified. SQLite-specific
operations need sqlite-simple, and configuration decoding still needs Aeson.
All release variants use the glibc loader and system libraries, GMP and
SQLite with no Haskell shared libraries. Git is required to scan.
