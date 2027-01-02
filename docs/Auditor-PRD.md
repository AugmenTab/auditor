# Auditor — Product Requirements Document

**Date:** 28 December 2026  
**Status:** Archival specification, revised 1 January 2027
**Priority:** 0.1 archival release only

Auditor 0.1 is a standalone Haskell CLI. Later releases below describe roadmap context only. Library and framework discovery remains deferred indefinitely.

**Required implementation choices**

- Use `optparse-applicative` for commands, flags, validation of CLI syntax and generated help.
- Use `json-fleece` (`json-fleece-core` and `json-fleece-aeson`) for every JSON output. Define typed Fleece schemas and serialize through the Fleece backend. This applies to nested values, exports and any future API output. Never hand-roll JSON encoding or escaping, concatenate JSON fragments, or bypass the schemas with direct Aeson object construction, custom or derived `ToJSON` instances, or another encoder. Aeson may serve as the Fleece backend and as an independent test decoder.
- Use `beam-core` and `beam-sqlite` as specified in section 6.6. Verify all required dependencies together in the first build.

## 1. Summary

Auditor is a small, local-first personal engineering activity ledger. It examines existing Git history, recognizes the user's contributions and records dated additions and deletions by language. It distinguishes independent development from reviewed AI-assisted development and presents the underlying activity in a form useful for personal reference and integration with external tools.

The immediate purpose is preservation. Access to Git repositories and local clones can be lost over time, and useful evidence of engineering activity should not depend on continued access to those repositories. The initial release must preserve permitted historical activity statistics in a portable form that survives loss of access, disk failure or replacement of a machine. It must not depend on a dashboard, hosting, paid services or a functioning server.

Auditor is a standalone, single-user application. It should have a small operational footprint, require no continuously running infrastructure, and remain useful even if the first archival release is the only version ever deployed.

## 2. Problem and design rationale

GitHub profile statistics generally describe visible repositories rather than an individual's complete engineering history. Public-language breakdowns also conflate existing code with a person's own work. They cannot represent professional activity across private repositories, distinguish substantive use from an old untouched study repository, or account reliably for an AI-assisted workflow.

Auditor matches authors and co-authors, reads Git diff statistics, and inspects historical file contents locally. It preserves dated observations so summaries remain useful after repository access ends.

The application must avoid mutating repositories, matching arbitrary author mentions, guessing ambiguous languages, or relying on shared intermediate logs. Aggregate totals alone are not a replacement for dated historical records with durable deduplication.

## 3. Goals and explicit non-goals

### Goals

- Preserve a portable, independently queryable record of permitted personal engineering activity, including from repositories that will not remain available.
- Count distinct active days by language. Measure additions, deletions and net change only by language.
- Distinguish independent from AI-assisted work using simple, reviewable declarations.
- Separate measured activity from claims about competence or years of professional experience.
- Make repeated and interrupted scans safe, even after months offline.
- Support a single-user dashboard and machine-readable experience summaries without creating a large application.
- Provide external tools with appropriately scoped evidence for experience profiles, résumés, and job application workflows.
- Deliver a bounded, easily verified application with minimal operational and maintenance requirements.

### Non-goals

- Forensic authorship, line-by-line AI detection, surveillance of typing or editors, time tracking, or automatic assessment of whether somebody personally wrote a line of code.
- Perfect reconstruction of all branch, squash, rebase, cherry-pick, co-author and rename histories.
- Inferring expertise, seniority, mastery, or contractual years of experience from lines changed or repository age.
- Copying proprietary or third-party source code or reconstructing repositories from the ledger.
- A global developer leaderboard, social network, multi-user tenancy, public profile service, hosted SaaS, or commercialization.
- A scheduler, internal daemon, orchestration system, message broker, external database, Docker requirement, paid API, or cloud dependency.
- Integration with external applications or coding agents as a prerequisite for the archival release.
- Public-facing profile cards in the initial archival and dashboard releases.

## 4. User workflows

### 4.1 Initial preservation

1. Install the executable on a supported Linux system, using a documented native build or release artifact.
2. Configure the database location, Git identities, explicit repository paths with stable source IDs, and file exclusions.
3. Include only sources that permit the standard ledger records described in section 6.6.
4. Invoke the scanner manually. It reads locally available history without requiring a remote connection or modifying any repository.
5. Review scan coverage, including missing sources, unresolved language counts, skipped content checks, supported language rule versions and errors.
6. Apply broad attribution declarations if known. Leave genuinely uncertain records unclassified.
7. Run `auditor export` after scanning. Verify the SQLite snapshot and versioned JSON summary, then preserve a copy off the machine.
8. The application may now be left unused for months. Its data remains useful without its original repositories or Auditor running.

### 4.2 Returning after a long hiatus

Re-run the scanner against the existing database and currently available repositories. Previously recorded commits are not counted again. Newly available eligible commits are ingested regardless of their age. Missing repositories are reported, not treated as instructions to delete their records.

The user can run this process manually whenever convenient. Continuous availability and a powered-on workstation are unnecessary.

### 4.3 Reviewing experience (dashboard release)

Start the server, open its local web dashboard, choose a date range, project, language, and authorship mode, and inspect recorded activity. Correct attribution through simple supported configuration declarations or, if useful, a small interface operating on the same records. View total active days and the independent/AI-assisted breakdown without confusing a long calendar span with continuous practice.

### 4.4 Future external integrations

An external application may read a documented local API or consume a versioned, deliberately scoped export. It can use activity summaries and selected project references to support an experience claim, but must not silently substitute a computed calendar span for the user's declared experience. No third party receives the underlying ledger or private repository metadata by default.

## 5. Product interface and lifecycle

Deliver one executable named `auditor`. Only scan and export belong to 0.1.

| Command | Responsibility | Lifecycle |
|---|---|---|
| `auditor scan` | Inspect explicitly configured repositories and record eligible activity. | 0.1. Runs to completion or interruption. |
| `auditor serve` | Local dashboard and read endpoints. Never starts scans implicitly. | 0.2 only. |
| `auditor export` | Write a private SQLite snapshot and a sanitized JSON summary. | 0.1. Run after scanning. |

Read JSON configuration from `auditor.json` or `--config FILE`. Resolve paths relative to the config file. The optional export flag `--summary-version 2` selects the extended report. Preserve version 1 by default.

`scan` and `export` are sufficient for the 0.1 archival release. `serve` is delivered in 0.2. Do not add a placeholder web service to the archival critical path.

The operating system owns scheduling. A later cron entry can call `scan` at any desired frequency; systemd can optionally manage `serve`. Neither needs to exist for the software to be useful. A cron schedule missed while the machine is powered down is not an error and requires no special catch-up daemon.

## 6. Functional requirements

### 6.1 Configured repositories and read-only ingestion

- Accept only explicitly configured local repository paths. Do not discover repositories or traverse directories looking for clones.
- Recognize the user's Git identity from explicitly configured names and/or email aliases. Prefer exact structured email matches where present; support exact structured author-name matching, explicitly listed historical address strings that are not valid emails, and optional exact parsed standard co-author trailers. Never count an arbitrary mention in a commit message as authorship.
- Scan all local branches and locally available remote-tracking branches. No ref selection options in 0.1. Record this policy. Read only locally present objects. Never fetch missing objects, contact remotes, switch branches, check out files, update refs, write to repositories or invoke hooks.
- Obtain added/deleted line counts from Git diff statistics, not from the current contents of a worktree. Root commits and ordinary non-merge commits must be supported. By default omit merge commits' diff statistics to avoid counting integrated changes again; retain qualifying ordinary commits reachable through the selected refs. Document that merge-only resolutions and inaccessible or shallow history may be missed.
- Use a structured, robust Git output format with unambiguous boundaries, including filenames containing whitespace; treat binary entries as non-line-based and do not invent line counts. Handle deletion-only commits. Classify a rename deliberately; an unchanged rename is not a code-writing day.
- Ignore Gitlink sides independently, without submodule traversal or synthetic line counts. Preserve ordinary sides of type changes and other files in mixed commits.
- Preserve records from all successful repositories even if another repository fails. Produce actionable, bounded diagnostics and a nonzero exit status for incomplete or failed scans; avoid printing private identifiers or commit messages by default.
- Never imply an unavailable upstream, shallow clone, or unscanned branch has been fully covered.

### 6.2 Incremental behavior and durability

- Identify a repository as a stable configured logical source rather than solely by a mutable absolute directory path. A relocated clone of the same source can be associated with its existing identifier.
- Persist identifiers sufficient for deduplication and the associated activity transactionally. A commit reached through several selected refs must be counted once within its source; approved aliases for duplicate clones must reuse the same logical source. Keep any permitted identifiers needed for deduplication local.
- Retry unavailable commit data through other eligible aliases of the same source. Preserve incomplete status for failed enumeration or unrecoverable changes.
- Enumerate reachable commits, match configured identities and skip commits already completed for that source. Walking metadata again is acceptable. Never filter by last scan time or re-diff completed commits on an ordinary rescan. No graph index or traversal checkpoint is required.
- Commit language counts and the completion marker atomically in bounded transactions. If a required object, diff or historical file cannot be read, persist no partial activity or completion marker for that commit. Report incomplete coverage, return a nonzero scan status and retry it on the next scan where reachable. Keep other successful work. Successfully read but unrecognized content is a valid unclassified result and may be marked complete.
- Changes to branch ancestry, rebases, squash merges, imported forks, and cherry-picks can create new Git commit identities even where edits resemble old ones. Do not attempt universal patch-level equivalence. Document the limits and provide explicit logical-source aliasing rather than an elaborate deduplication engine. Preserve already captured historical activity after refs are rewritten or removed.
- Missing repositories, removed paths, an empty scan, and dormancy do not erase history. Do not automatically reconcile the ledger to the set of currently reachable commits or delete previous evidence. A user-requested cleanup facility is not needed for 0.1.
- Use SQLite uniqueness constraints and transactions for deduplication. Allow one scan at a time per ledger. Reject a second scan or an overlapping scan and export with a clear busy error. No queue, daemon or concurrent snapshot support is required.
- Preserve durable schema and export compatibility. Track the schema version and use explicit migrations rather than destructive resets.

### 6.3 Content-aware language detection (0.1)

Classify languages during the first scan of eligible history and on every newly ingested change. Read historical content locally through Git. Inspect the old version for deletions and the new version for additions, including renamed files. Never use the current checkout as a substitute. Report missing content as incomplete coverage.

**Language detection**

- Bundle a pinned GitHub Linguist language catalog with the executable. Use filenames and extensions to identify candidates. Apply small deterministic Haskell rules to historical content, including shebangs, modelines and distinguishing syntax for ambiguous extensions. A path lookup alone cannot resolve ambiguity. Explicit user overrides take precedence. The required examples are Mercury and Objective-C syntax in `.m` files, an inconclusive `.m` file, an extensionless script with a Python shebang and an explicit editor modeline. Do not port the full Linguist engine.
- Recognize Black by `.blk` through ordinary classification with explicit exclusions and overrides taking priority. Maintain its canonical color `#000000` separately from the generated catalog.
- Keep unresolved or conflicting results unclassified. Report their volume separately for coverage. Record the rule version and classification method. Assign each eligible addition or deletion to at most one language. Embedded-language splitting is out of scope.
- Support simple exclusions for generated files, build products, lockfiles, vendor directories, and other data that would distort a personal coding activity report. Allow configuration to override defaults. Do not infer that every change to a file was substantive programming.

Library and framework discovery is deferred indefinitely. Existing schema and interfaces may remain dormant. Do not build custom HTML or Haskell parsers.

### 6.4 Authorship mode

Only two substantive categories are supported:

- **Independent:** Development performed directly by the user without generative AI assistance.
- **AI-assisted:** Development with generative AI assistance, including code delegated to an agent that the user has reviewed. There is no separate AI-delegated experience category.

Git author identity alone cannot establish authorship mode. An unspecified record has no mode assigned; it is reported separately as unclassified activity, not silently cast into one of the two categories.

Support repository defaults and explicit date ranges within each repository. A matching range takes precedence over the repository default. Reject conflicting overlapping ranges. Below both, a retained match between a valid `Co-authored-by` or `Assisted-by` trailer and an exact configured AI identity means AI-assisted. An optional global fallback mode comes last. Leave unmatched activity unassigned.

Record the trailer result once per commit, separately from the effective mode, as matched, checked without a match, or unchecked. Keep it when a declaration overrides it, when configuration changes and after the repository disappears. AI identities never make a commit eligible. Store no address, trailer name or message. One narrow exception covers public labels: for a recognized credit, store the configured service label and, when the trailer states them in the documented form, a configured model label and a numeric version. Treat undecodable evidence as incomplete coverage. Do not infer assistance from dates or assume unreviewed automated activity qualifies. No per-commit overrides in 0.1.

Store or apply these declarations independently from immutable imported line counts. Updating a classification should change the applicable breakdown without creating new activity, and must remain possible for already imported records even after the original repository disappears. The config plus the existing scanner may provide this workflow; no extra CLI command or elaborate audit log is required. Individual lines and mixed-mode contributions need not be split. The interface must document that mode labels are self-reported or based on explicitly supplied evidence, not forensic truth.

### 6.5 Activity metrics

Compute the same three measures for each language. The 0.1 JSON summary covers the full ledger with authorship breakdowns. In 0.2, apply dashboard and query filters before computing these measures.

1. **Active days.** Count distinct reporting dates with qualifying changes.
2. **Activity span.** Show the first and most recent qualifying dates as a range. A single date is both endpoints. Gaps within the range remain visible in the yearly breakdown.
3. **Average active days per year.** Divide active days by the number of calendar years from the first through the most recent date, inclusive. Include intervening years with zero observed days. Count partial endpoint years once each without extrapolating. Round only for display. With no activity, return zero days and null span and average.

For example, five active days in 2021 and 25 in 2026 give 30 active days across six calendar years, averaging 5 days per year. Show the actual endpoint dates. A yearly breakdown can show 5, 0, 0, 0, 0, 25. Flag known coverage gaps so a lack of observations is not mistaken for confirmed inactivity.

Additional detail
- Only language records may carry additions, deletions and optional net change.
- Show independent and AI-assisted activity, plus counts not yet assigned a mode.
- Include coverage limitations. Reserve project detail for local use.

A language day requires a nonzero textual addition or deletion in that language. Deletion-only days qualify. Count a date once across commits and projects for the selected subject. A date can appear in both authorship modes. Use the union for overall totals.

Derive activity dates from Git author timestamps in UTC. Use UTC for declaration ranges and year boundaries, independent of the host timezone. No timezone setting is needed.

Report the same measures, without churn, for effectively AI-assisted activity by service, by model within a service and by version within a model. A commit counts under every service it credits. Compute each parent from the union of its dates. Keep assistance with no known service separate.

These statistics describe observed Git activity. Neither the span, the number of calendar years touched nor the average establishes duration of experience. Do not compute years of experience or equivalent full-time effort. Keep any future self-assessments separate from measured activity.

Line changes measure churn, not original source written, code quality, difficulty, or productivity. Generated files, whole-file moves, refactors and shared authorship can distort totals. For a positively matched co-author, the observed commit's churn is shared contribution evidence, not a claim of exclusive authorship; do not invent fractional splits.

### 6.6 Persistence, export, privacy and recovery

Use SQLite for the single-user local ledger. It is a reasonable default for transactional inserts, indexed queries, straightforward corrections and portable backup; a columnar database is unnecessary at this scale. DuckDB/Parquet are possible future analysis/export tools, not prerequisites.

**Database access:** Use [`beam-core`](https://hackage.haskell.org/package/beam-core) with the [`beam-sqlite`](https://hackage.haskell.org/package/beam-sqlite) backend. Define typed table records, keys, schema descriptors and composable queries through Beam's Generics-based model. Do not introduce Persistent or Esqueleto, or require Template Haskell-generated schema/query declarations in Auditor. This is a deliberate implementation decision, not merely a library suggestion. Use focused lower-level SQLite operations where needed for connection settings, transactions, consistent backup, or SQLite-specific behavior; do not force operational primitives through the query DSL. Keep schema migrations explicit, versioned and reviewed; the implementation plan may choose Beam migration facilities or simple checked SQL migrations without adding unnecessary infrastructure. Validate package compatibility with the selected GHC and SQLite versions during project setup.

The minimal conceptual model is logical repositories/sources, qualifying commits (or permitted deduplication tokens), per-commit language counts, authorship declarations, and schema/scan metadata. Exact schema is an implementation decision. Persist no source blobs, patch contents, raw commit messages, or full file paths as ordinary activity data. Avoid retaining unrelated contributor identities. Exclude sources that do not permit this standard record set. No aggregate-only ingestion or alternative retention model in 0.1. Respect access, confidentiality, licensing and contractual limits.

- Keep database, local config and exports out of public Git repositories; never log sensitive data to shared CI, PRs, or external service calls.
- Store only permitted identifiers needed to recognize already processed commits; use source aliases or redaction where repository names are sensitive. Private data stays local unless the user explicitly authorizes a particular transfer.
- Export requires a valid, existing ledger. Rejected inputs must leave previous exports intact. Preserve initialized zero-activity ledgers. Scans migrate v1, v2 and v3 to v4 transactionally. Keep earlier methods, rule versions and unresolved volumes unknown when never recorded.
- After scanning, produce a consistent SQLite snapshot using a supported backup method. Never blindly copy a database with uncheckpointed transactions. The snapshot is private and must restore independently of source repositories.
- Also produce one sanitized, versioned JSON summary through the required Fleece schemas. Include UTC, metric definitions, rule versions, coverage limitations, the three metrics and authorship breakdowns. Include churn only for languages. Exclude project identifiers, paths, commit identifiers, personal details and source text. V1 describes the running classifier. V2 also reports historical method and version counts, known unresolved volume, unknown legacy commit count and local language metadata. V3 adds AI-assisted activity by service, model and version. No CSV, selectable scopes or export filters in 0.1.
- Document and test a backup-and-restore procedure into a fresh location, with source repos absent; records and metrics must survive. Recommend a verified off-device copy using already available storage, under the user's control. No cloud account, upload, or purchase is required.
- Keep operational cost zero for ordinary local use; neither scanning nor exporting requires the network or an AI model.
- Defer consistent reads during active scans to the 0.2 service. Export remains an offline operation.

## 7. User interface (0.2)

A small single-user web interface, not a complex analytics product. Default binding is loopback; do not expose it publicly or add remote account management. A future LAN deployment can be explicitly configured with an appropriately protected access path.

Suggested views:

1. **Overview.** Show active days, activity span and average active days per year for each language. Filter by date, source and mode.
2. **Detail.** Show yearly active days including gaps, authorship breakdown and related projects. Show churn only for languages.
3. **Source/status:** Last scan result, source coverage, missing repositories and unclassified activity. Provide a straightforward way to discover configuration instructions and, if appropriate, correct coarse attribution.

Use legible tables, basic time-series or calendar visualization where it conveys activity, accessible controls, and clear empty/error states. The interface should identify overlapping mode/day counts and avoid portraying unclassified evidence as independent development.

Use the existing Haskell executable and Beam/SQLite ledger. Defer cross-platform packaging, ARM builds and microserver deployment.

All frontend PRs, including any relevant revisions, must include actual rendered screenshots of the affected UI uploaded to the corresponding GitHub PR using `gh`. Verify rendered views against the approved wireframes where applicable. Do not approve UI work without this evidence.

## 8. Delivery plan and acceptance criteria

### 0.1 — archival release

Deliver a native Linux executable with `scan` and `export`. Organize the work around five demonstrable milestones. These do not prescribe a PR count.

1. Build the minimal CLI with the required dependencies, configuration and versioned SQLite schema.
2. Ingest read-only Git history with identity matching, deduplication and retry behavior.
3. Classify historical content, apply exclusions and aggregate language counts.
4. Apply authorship declarations and produce the three metrics and sanitized Fleece JSON summary.
5. Verify snapshot creation, independent restoration and the end-to-end archival workflow.

Required acceptance evidence using synthetic or authorized non-sensitive fixtures:

1. An initial scan records the exact expected added/deleted counts and distinct days for known author aliases, ordinary commits and root commits; unrelated authors, message-only mentions, binary changes and configured exclusions are handled as specified.
2. Multiple branches referencing the same commit and repeat scans do not inflate counts. A newly added commit with an older author date is discovered. A repeat unchanged scan does not re-diff all previously processed commits.
3. Interrupt a scan after some transactions, rerun it, and compare the final records and totals with an uninterrupted reference run. A failed batch cannot be marked complete.
4. Missing/unreadable sources report incomplete coverage without removing previously recorded records or preventing other sources from succeeding. Relocation through a configured alias and ref removal/rewrite do not silently erase or duplicate known history.
5. Two changes on one day, a deletion-only change, distinct days, overlapping authorship modes, and a repository date-range override all yield correct totals. A deleted source can still have existing retained records relabeled without rescanning its Git history.
6. Verify both export products offline. Decode the JSON independently and assert the documented schema, including null metrics, escaped strings, Unicode and omission of private fields. Review the actual encoding path. Reject hand-built JSON or any bypass of Fleece even if the output parses. Check generated CLI help and rejection of invalid arguments through `optparse-applicative`.
7. Reject a second scan and an overlapping export clearly without disturbing the active scan. After scanning completes, export and restore into a clean directory without repositories. Compare records, totals and mode assignments.
8. Demonstrate actual read-only operation on a Git fixture; no checkout, ref changes, hooks or writes to the worktree/.git. Exercise odd filenames, ambiguous extensions, shallow/unavailable histories and the documented merge policy.
9. Provide reproducible build, verification and usage instructions, a sample config, and a release artifact or practical native build path. Unit and integration tests run without live provider calls.
10. The user can conduct a local, authorized preservation run and check a small sample of independently verifiable counts and backup integrity. Never send private repository data to an agent environment for this check.
11. Resolve Mercury and Objective-C files sharing the same `.m` extension using historical syntax. Leave an inconclusive example unclassified. Recognize an extensionless script from its Python shebang and another file from a modeline. Test deletion after a rename with the source absent from the checkout.
12. Deferred indefinitely. Library and framework discovery is out of scope.
13. Repeat and resume scans, then restore without repositories. Verify dated language counts, mode breakdowns and all three metrics survive without duplicates, source text or raw messages. Test the six-year example in section 6.5, a single-day selection and an empty selection.
14. Simulate a missing historical blob for an eligible commit. Verify incomplete coverage, nonzero exit, no partial counts and no completion marker for that commit. Restore the blob locally. Rescan twice and compare with an uninterrupted reference run. The recovered commit must appear exactly once. A successfully read ambiguous file must remain unclassified without triggering retries.

The first release is useful even if no further development occurs. Completing an actual local preservation run is a user-side milestone separate from validating the software. Synthetic tests establish product behavior, not that a particular user’s repository history has been preserved.

### 0.2 — dashboard and query service

Deliver the third command, `serve`, and the minimal UI described in section 7. Expose read-only, documented local query endpoints useful to external applications; application-specific integrations can wait. Prove consistency during scanning, correct recalculation of all three measures after filtering and correct mode/day aggregation, meaningful handling of missing data, and that web activity never initiates an implicit scan. Supply rendered screenshots and functional UI regression tests. This release is deliberately independent of the initial archival milestone.

### 0.3 — optional integration and deployment

When useful, support external consumers of the documented summaries, improve language classification, package the binary for additional architectures, and document optional OS-level cron/systemd configuration. Automatic ingestion of trusted coding-agent attribution could be considered later, but it must feed the same two-category model. Do not introduce an application-managed scheduler or server dependency. A public profile card, external hosting or any larger feature requires a separate product decision.

### Implemented — metrics by AI service

Status: implemented for 0.1, pending independent review. Sections 6.4 to 6.6 hold the requirements.

`aiServices` maps exact addresses and names to a service label and its model labels. `Co-authored-by` and `Assisted-by` trailers are both credited. Ledger schema 4 keeps the recognized service, model and version, and `--summary-version 3` reports their activity. Recorded commits are never re-examined, so complete this configuration before the first real preservation scan.

Model and version are both recorded, and `Assisted-by` is recognized. Both were open questions in the proposal.

### Implemented — malformed author addresses

Status: implemented for 0.1, pending independent review. `authorAddressAliases` lists historical address strings exactly as Git stored them, such as `dev.example.test` or `dev@exa=mple.test`. Ordinary addresses stay strictly validated. Settle the list before the first real preservation scan as well.

### Proposed — server-hosted collection

Status: proposed, not approved. Where approved, this supersedes the "no fetching" and "no server dependency" statements above for hosted use only. Running `scan` and `export` locally must keep working without a server or network.

**Goal.** A private, single-user server collects activity on a schedule, without relying on repositories being on the user's own machines. Sources include the user's repositories and those of current and future employers.

**Collection**

- The server keeps a persistent bare clone of every active source and fetches only new history. Clones are not deleted between scans.
- Fetching is a separate step that runs before `scan`. The scanner stays offline and read-only. Only the fetch step has network access and credentials.
- Credentials are read-only and separate for each employer or owner, so that one can be revoked alone. Keep them out of the configuration file, ledger, logs and exports.
- The operating system schedules the work, for example with a systemd timer. Auditor does not gain its own scheduler.
- Only pushed work is visible. Unpushed branches and stashes on other machines are outside coverage.
- Each fetch names its refs explicitly, mapping the selected upstream branch to the ref that `scan` reads, for example `+refs/heads/main:refs/remotes/origin/main`. A plain `git fetch` in a bare clone can succeed without moving any branch. A fetch counts as successful only when that ref matches the upstream tip it reported, including after an upstream force-push.
- A failed fetch leaves the clone and recorded activity untouched. Record the last successful fetch for each source and report a source as out of date, rather than presenting old data as current.

**Source lifecycle**

1. *Active.* Fetched and scanned on schedule. A missing clone or failed fetch is a problem to report.
2. *Finished.* Set by the user, for example on leaving an employer. First fetch once more if access remains, then scan. The source is finished only if that scan is complete for the selected ref. The ledger records the finished state and the commit at which the final scan ended. A failed last fetch does not prevent this, but the failure, or an unknown last fetch, stays on record permanently.
3. *Removed.* The user has deleted a finished source's clone. Recorded activity stays, and later scans do not report the missing clone as incomplete coverage. Any last-fetch failure or unknown freshness remains visible as history.

**Backup check.** For a finished source, Auditor can report only that its *final measurement is backed up*. This requires a restored snapshot that contains the finished state and the results of that specific final scan. A valid snapshot that merely contains the source, such as one taken before the final scan, does not qualify.

Auditor never says that a clone is safe to delete. The ledger cannot restore source files, unpushed branches, stashes or uncommitted changes, and the clone may hold the only copy. Checking for these and deciding whether to delete are the user's separate task.

Deleting a clone is a one-way step for measurement. Later changes to language rules, identities or AI service labels cannot be applied to its commits without another copy of the repository.

**Sources that can no longer be fetched.** Scan these where the clones already are, mark them finished, and use the resulting ledger to start the server's. Their repositories are never copied to the server.

**Branches.** Decided: count only the main branch of every source, including employers'. There is no option to count other branches. Work that is never merged is not counted, and the user accepts losing a few days of unmerged work if access ends suddenly. This avoids counting abandoned drafts, and side-branch originals whose squashed or rebased replacement reached the main branch. It does not undo activity already recorded from a main branch that is later rewritten; section 6.2 keeps those records, and the replacement commits count as new.

- Each source has exactly one scan tip: one full ref in one authoritative clone. The default ref is `refs/remotes/origin/main`. A source may name another remote or branch, such as `master` in older repositories. Other remotes are ignored.
- If the selected ref does not exist, report the source as incomplete and never guess a substitute. In particular, do not fall back to a local `main`, which can lag behind the remote or hold unpushed commits. Do not rely on the default branch recorded in a clone (`origin/HEAD`), which can still name a branch abandoned years ago.
- A local branch such as `refs/heads/main` supplies the tip only when the user explicitly designates the source as local-only.
- The first configured path of a source is its authoritative clone. If it is missing and the source is not finished, report the source as incomplete until the user corrects the path or the order. Other paths may supply missing objects but never add tips, even where their refs differ.
- This applies to local scans as well as hosted ones, and replaces the all-branches policy in section 6.1.

**Protection.** The server holds employers' code while a source is active, and its ledger holds source names, commit identifiers, dates and line counts. Require an encrypted disk, no public access, and encrypted backups of the ledger stored elsewhere. Add an employer's repositories only where that employer permits both the copy and the retained records.

**Before the first real scan.** Recorded activity is never removed automatically, so build the branch rule and the finished status first. Fetching and scheduling can follow.

**Acceptance evidence.** Use synthetic remotes to show that:

- an unchanged repeat run adds nothing, and advancing the remote between runs moves the scanned ref and adds exactly the new commits, in both bare and ordinary clones;
- a failed fetch is reported and loses nothing;
- an incomplete final scan cannot finish a source;
- deleting a finished clone changes no totals, raises no coverage warning and keeps any last-fetch failure visible;
- a valid snapshot taken before the last qualifying commit fails the backup check, and a restored snapshot taken after finishing passes;
- a ledger created on one machine continues on another under the same source IDs without double counting;
- an unmerged branch is not counted, and a missing tracking ref beside a local `main` with unpushed commits is reported as incomplete without counting them;
- a second remote, or another clone of the same source with a different tip, adds no commits;
- on a fresh scan, a side-branch draft whose squashed or rebased replacement reached the main branch counts only the replacement;
- when the main branch is rewritten between scans, the earlier record is kept and each new eligible commit is ingested once;
- no credential appears in the ledger, logs or exports.

## 9. Implementation and verification

- Use synthetic or explicitly authorized, non-sensitive test fixtures, not proprietary repository contents or real private activity data.
- Define the archival release as the first complete target rather than making the full roadmap a prerequisite.
- Independently review changes against the requirements, architecture, tests, local data constraints and acceptance evidence. Withhold approval where correctness or required evidence is missing.
- Verify a fresh local installation, archival fixture, and backup/restore before using any real repositories.
- Do not report successful archival of a user's actual history based solely on successful implementation tests.

## 10. Risks, choices and remaining decisions

| Issue | Treatment |
|---|---|
| Loss of access to Git history or local storage | Archive authorized statistics early, verify an off-device copy. No server dependency. |
| Private data disclosure | Default local, minimal retention, sanitized export, synthetic fixtures, no unauthorized data transfer. |
| Git history is incomplete or duplicated by rewrite | Document coverage and simple identity-based deduplication; do not build universal patch equivalence or claim completeness. |
| AI attribution cannot be proven from Git | Use declarations, leave uncertainty visible; only independent and AI-assisted substantive modes. |
| Sparse activity mistaken for experience | Pair dates with active days and average days per year. Keep declared experience separate. |
| Scope creep | Limit initial detection to documented language rules. Defer semantic analysis and external integrations. |
| Intermittent machine availability | Manual invocations and durable catch-up; optional OS scheduling later. |
| Operational cost | Run on existing hardware and storage with no required paid dependency or cloud infrastructure. |

Before archival use, specify permitted sources, identities, exclusions and any authorship declarations, and choose an off-device backup location. The required dependencies and release boundaries are fixed. This document does not authorize access to restricted repositories.

## 11. Definition of success

The first and decisive success criterion is that a user can run a small executable on a supported machine, preserve a reliable record of permitted engineering activity, validate an independently recoverable copy, and leave the application dormant until it is needed again.

At any future date, Auditor can be installed again, pointed at its existing database, and run against currently available repositories without double-counting or losing records of the past. An always-on deployment is an option, not an obligation.
