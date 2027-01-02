# Auditor

Auditor is a local-first tool for preserving a personal record of engineering activity from Git history.

`auditor scan` records local Git activity by programming language. `auditor export`
reads the ledger offline, even after the original repositories are gone.

## Offline export and recovery

Follow the [tested recovery procedure and acceptance matrix](docs/Archival-Acceptance.md)
to verify a backup in a fresh directory before reconnecting repositories.

Run `auditor export` in a private directory with `auditor.json`, or use
`auditor export --config /path/to/auditor.json`. Both outputs go in the current
working directory. Keep the live ledger separate from these destinations.

* `snapshot.sqlite` is a **private** SQLite backup. SQLite's `VACUUM INTO`
  includes committed changes in the write-ahead log (WAL). The snapshot contains
  source identifiers, commit tokens, counts and authorship assignments. Protect
  it like the ledger. To restore offline, copy the snapshot alone to a fresh
  path, check it with `sqlite3 restored.sqlite 'PRAGMA integrity_check'` (expect
  `ok`), then set `ledger` in your config to the restored file. Never place it
  over a live database or alongside old SQLite sidecars.
* `summary.json` is a sanitized, versioned language-only JSON report for the
  full ledger. It includes UTC activity dates, line totals, authorship groups,
  classification versions and coverage, omitting source and commit identifiers.
  Review activity patterns before sharing. It cannot restore the ledger.

Export opens an existing Auditor ledger, schema 1 to 5, and never creates
one. It checks the table definitions, integrity and foreign keys before
staging either output. Only `scan` initializes or migrates a ledger. A missing,
empty file, unrelated database, corrupt input or unsupported version cannot
replace a good backup. A successfully initialized ledger with zero commits
is valid. Verify the configured path carefully. A different **valid** Auditor
ledger is indistinguishable from an intentional choice.

Both files are produced under one exclusive ledger lock. If the ledger is busy,
wait for the scan or export to finish and retry. Export replaces existing files
individually. On failure it exits with nonzero status. Treat the pair as incomplete,
check permissions and free space, and retry in a clean directory.

## Native Linux installation

Use Linux with GHC 9.6.7, cabal-install 3.14.1.1 and SQLite 3.34.1 as recorded
in `toolchain.env`. Docker is only used for automated verification. On Debian
11, install the native prerequisites and select the compiler and Cabal with
[GHCup](https://www.haskell.org/ghcup/) installed for your user.

```sh
sudo apt-get update
sudo apt-get install build-essential git curl ca-certificates pkg-config libffi-dev libgmp-dev libncurses-dev zlib1g-dev sqlite3 libsqlite3-dev
. ./toolchain.env
ghcup install ghc "$GHC_VERSION" --set
ghcup install cabal "$CABAL_VERSION" --set
ghc --numeric-version
cabal --numeric-version
sqlite3 --version
pkg-config --modversion sqlite3
```

Check both SQLite versions against `SQLITE_VERSION`. The `systemlib` flag
selects this library for Beam through direct-sqlite 2.3.27. Later versions
require a newer SQLite header. In Cabal's user config
(`cabal path` shows its location, `cabal user-config init` creates it on a
fresh install), use `url: https://hackage.haskell.org/` under the Hackage
repository and leave secure index verification enabled.

## Build and verify

Run from the project root. Initial resolution needs network access to Hackage
and GitHub. `cabal.project` pins the Hackage index to 2026-12-28T22:47:25Z and
selects exact Git commits for both Fleece packages, shrubbery and bounded-text.
`cabal.project.freeze` records the resolved versions and flags for all components.
Keep both files unchanged for reproducible builds. A clean can require fetching
the pinned Git sources again. The smoke tests themselves use only synthetic data.

```sh
cabal update
cabal build all
cabal test all
cabal run auditor -- --help
cabal run auditor -- scan --help
cabal run auditor -- export --help
```

For the complete synthetic suite run `bash tests/verify.sh` with Docker. The shared image prepares dependencies once. Tests run with networking
disabled, including the pinned Git sources in Cabal's build tree. To run groups
independently, append names such as `remediation export`, `production`, or
`release`. The [acceptance matrix](docs/Archival-Acceptance.md) maps the checks.

Install the optimized build with Haskell libraries linked in. Cabal uses its
default optimization level 1. Strip the installed copy and keep the unstripped
build for diagnosis. Use the same flag
for building and locating the result. The default dynamic build needs the
matching GHC and Cabal store.

```sh
cabal build exe:auditor --disable-executable-dynamic
install -Ds -m755 "$(cabal list-bin exe:auditor --disable-executable-dynamic)" "$HOME/.local/bin/auditor"
export PATH="$HOME/.local/bin:$PATH"
ldd "$HOME/.local/bin/auditor"
auditor --help
```

Alternatively, install the locally generated release artifact `dist/auditor-linux` from `bash tests/verify.sh release` with
`install -Dm755 dist/auditor-linux "$HOME/.local/bin/auditor"` and repeat the
PATH, linkage and help checks. The tested Linux aarch64 build requires a
compatible glibc loader and libraries, GMP and SQLite (`libc6 libgmp10 libsqlite3-0`
on Debian), Git on PATH for scanning and the `sqlite3` CLI for manual checks.
Expect no `libHS` or `not found` entries. No Docker service, network or AI
model is needed for operation. Other architectures and fresh GHCup provisioning
are unverified. See the [release review](docs/Release-Review.md).

## Command reference

- `auditor scan [--config FILE]` imports matching history from one branch of every active source and applies mode declarations.
- `auditor scan --finish SOURCE_ID [--config FILE]` scans only that source, one last time. See [Finishing a source](#finishing-a-source).
- `auditor export [--config FILE] [--summary-version 1|2|3]` writes both full-ledger outputs offline. Version 1 remains the default. Choose 2 for historical rule and method totals, unresolved volume and local language metadata. Choose 3 to add active days by AI service, model and version.
- `auditor --help`, `auditor scan --help` and `auditor export --help` show usage.
  Invalid arguments and failed operations return nonzero.

## Configuration and synthetic walkthrough

From the project root after installation, copy [examples/auditor.json](examples/auditor.json)
into a fresh directory. Run in a clean shell with no Git identity overrides.

```sh
umask 077
demo=$(mktemp -d)
cp examples/auditor.json "$demo/auditor.json"
cd "$demo"
mkdir -p data repos/main
git init -q -b main repos/main
(
  cd repos/main
  git config user.name 'Casey Example'
  git config user.email casey@example.test
  printf 'x = 1\ny = 2\n' > sample.py
  git add sample.py
  git commit -qm root --date=2024-02-29T12:00:00Z
  printf 'x = 1\n' > sample.py
  git commit -qam deletion --date=2024-03-02T12:00:00Z
)
git clone -q repos/main repos/copy
auditor scan --config auditor.json
auditor scan
git -C repos/main log --root --numstat --format= -- sample.py
sqlite3 -readonly data/ledger.sqlite "SELECT sum(additions),sum(deletions) FROM language_counts WHERE language='Python';"
auditor export
```

Expect `2|1` across both clones and scans. In `summary.json` check two Python
days in 2024, one AI-assisted day inside the range and one independent deletion
day outside it. Follow the recovery procedure above before using real data.

Both commands look for `auditor.json` in the invocation directory. Pass
`--config FILE` after the subcommand to use only that file. Relative config
filenames start in the invocation directory. Inside the file, relative `ledger`
and clone `paths` start in the config file's directory. Absolute paths stay
rooted at `/`. Auditor collapses `.` and `..` lexically without following
symlinks. Use local Linux paths and avoid URLs, SSH addresses and network
shares. Missing clones are allowed.

Keep personal configuration, ledgers and exports outside public repositories.
For example, copy the sample to a private directory, restrict the file to your
user with `chmod 600 auditor.json`, and run `auditor scan` or `auditor export`
from there. The root configuration and both root export files are ignored by Git.

The top-level JSON object uses these fields. Omit optional settings to use
their defaults. Strings must be nonblank.

- `ledger` is the local SQLite filename. `sources` is a required array. Give
  each source a unique stable string `id` and a nonempty array of clone
  `paths`. **Order matters: the first path decides which history counts.** The
  others only supply objects missing from it. Keep the ID when moving a clone.
  Two IDs cannot own the same normalized path.
- Each source may name a `branch`, which defaults to `main`. Use the short name,
  such as `master` or `release/stable`. Full refs, names starting with
  `origin/`, `heads/`, `tags/` or `remotes/`, options, revisions and names Git
  itself forbids are rejected.
- Supply at least one entry across the `names`, `emails` and
  `authorAddressAliases` arrays. Names and emails are exact Git author aliases, preserving case and whitespace. Use simple email
  addresses such as `casey@example.test`. `coAuthors` defaults to `false`.
  Set it to `true` to request matching the same aliases in standard parsed
  co-author trailers.
- `authorAddressAliases` defaults to `[]`. Git records whatever address was
  configured, including typing errors such as `dev.example.test` or
  `dev@exa=mple.test`. List each of yours exactly as Git stored it, including
  case. They work like `emails` but need not be valid addresses. Auditor never
  corrects or guesses them. Blank entries, control characters, `<` and `>`
  are rejected.
- `aiServices` defaults to `[]`. Each object has a public `service` label,
  `emails` and `names` that identify it in trailers (at least one entry
  between them) and optional `models`. Labels use ASCII letters and digits
  joined by single spaces or hyphens, up to 40 characters. An identity cannot
  belong to two services or also be yours. See
  [AI assistance and services](#ai-assistance-and-services).
- `aiCoAuthorEmails` defaults to `[]`. It lists AI addresses without naming a
  service. Prefer `aiServices`.
- `fallbackMode` is an optional `independent` or `ai-assisted` mode for
  activity that no source declaration or detected trailer decides. Omit it
  to leave that activity unassigned.
- `exclusions` replaces the entire default array. Each entry matches a whole
  file or directory component anywhere in a path. For example, `["scratch"]`
  excludes `src/scratch/x` and allows `vendor/x`. Use `[]` to disable all
  exclusions. Defaults are `generated`, `build`, `dist`, `dist-newstyle`,
  `target`, `vendor`, `node_modules`, `package-lock.json`, `yarn.lock`,
  `pnpm-lock.yaml`, `Cargo.lock` and `poetry.lock`.
- `languages` defaults to `[]`. Each object pairs an exact repository-relative
  `path` (slash-separated, without `.` or `..` components) with a `language`
  label. This takes precedence over later detection for that file only.
  Conflicting labels for one file fail validation.
- Each source may declare a self-reported `default` mode of `independent` or
  `ai-assisted` and a `ranges` array. Each range gives `from` and `to` UTC
  calendar dates (`YYYY-MM-DD`, both inclusive) and a `mode` using the same
  choices. A matching range wins over the default. Overlapping ranges within
  a source must agree. `independent` means work without generative AI assistance.
  `ai-assisted` includes work produced by an AI agent and reviewed by you.
  These labels record the user's assessment and provide no forensic evidence.

Each commit takes its mode from the first rule that applies.

1. A matching source date range.
2. The source `default`.
3. A recorded AI trailer match, as `ai-assisted`.
4. The global `fallbackMode`.
5. Otherwise it stays unassigned.

To correct authorship for retained activity, edit the source declarations in
the configuration and run `scan` again. Auditor applies the changes using
stored UTC dates even when the source is unavailable. The scan still reports
incomplete coverage until the source is accessible again, unless it is finished.

## AI assistance and services

With AI identities configured, each newly recorded commit also stores whether
its trailers credit one, and which service, model and version they name. This
example marks one collection as AI-assisted throughout and lets trailers
decide the rest. All identities are placeholders.

```json
{
  "ledger": "data/ledger.sqlite",
  "emails": ["developer@example.test"],
  "authorAddressAliases": ["dev.example.test", "dev@exa=mple.test"],
  "coAuthors": true,
  "fallbackMode": "independent",
  "aiServices": [
    {
      "service": "Claude",
      "emails": ["one@example.test", "two@example.test"],
      "names": ["Claude Code"],
      "models": ["Opus", "Sonnet"]
    },
    {"service": "Codex", "emails": ["three@example.test"]},
    {"service": "Copilot", "names": ["Copilot"]}
  ],
  "sources": [
    {"id": "course", "paths": ["repos/course"], "default": "ai-assisted"},
    {"id": "personal", "paths": ["repos/personal"]}
  ]
}
```

### What counts as a credit

- `Co-authored-by` needs a name and a configured address.
- `Assisted-by` takes the same form, or only an address, with or without
  angle brackets, or only a name that exactly matches an entry in `names`. It
  never makes a commit yours.
- An address decides alone. A familiar name beside an unlisted address is
  not a credit.
- Keys match in any letter case. Addresses, names and model labels match
  exactly, including case. There are no wildcards, and a `*` before the `@`
  is taken literally.
- Every line in the final paragraph of the message must be a trailer, after a
  subject paragraph. This is stricter than Git. A note such as
  `(cherry picked from commit ...)` or `Generated with ...` in the same
  paragraph hides the trailers.
- Detection never decides which commits are yours. An agent identity cannot
  qualify a commit, even under your display name. Detection works with
  `coAuthors` on or off. A commit authored directly by an agent is not detected.

### Models and versions

The display name must read `[service] model [version]` from start to end, or
give the version before the model. The optional first part is the `service`
label or an entry in `names`. One closing note in parentheses is ignored. A
version is one to three dotted numbers of up to three digits, kept as text. A
hyphen may join the model and version.

Display name | Recorded as
--- | ---
`Claude Opus 5.6` or `Claude Opus 5.6 (note)` | Claude, Opus, 5.6
`Claude 3.5 Sonnet` | Claude, Sonnet, 3.5
`Claude Opus` | Claude, Opus, unknown version
`Claude Code` or `Claude` | Claude, unknown model
`Claude Opus Mini 5.6` or `Claude Haiku 4` | Claude, unknown model

The last row names models missing from `models`. Auditor keeps the service and
never guesses the rest, so **list every model label you want before scanning**.

### What is kept

- The ledger holds whether the commit matched, did not match or was never
  checked, plus the configured service and model labels and the version. It
  holds no addresses, names, trailers or messages. Labels appear in reports.
- Every distinct service, model and version on a commit is kept. Repeats
  across keys, aliases and branches collapse.
- Evidence is stored apart from the mode, even when a declaration decides the
  mode. An `independent` override hides a commit's services from reports, and
  removing it restores them without the repository.
- A qualifying commit whose message is not valid UTF-8 cannot be checked. The
  scan reports incomplete history and retries it each time. Correcting the
  message in a private local copy gives the commit a new ID.
- **Results are final per commit.** Changing these settings affects only
  commits recorded afterwards. Commits recorded without AI identities, or by
  an older version, stay unchecked. They can take `fallbackMode`, which is
  policy and not evidence of inspection.
- `aiCoAuthorEmails` still works. A match found only there is AI-assisted
  with an unknown service. An address in both lists uses its service.

### Check the identities before the first scan

Auditor has no built-in identities. List the ones your clones actually contain.
Run this in Bash for the **first path** of each source, setting `clone` to it and
`branch` to the source's branch. Keep the output private, because it can
name other people. It reads local history only and never fetches missing objects.
Keep every line, because they make Git select the same branch and read the same
commits, trailers and text encoding as Auditor, whatever your Git settings or
replacement refs say.

```bash
(
  set -o pipefail
  clone=/path/to/clone
  branch=main
  export GIT_ALLOW_PROTOCOL='' GIT_NO_LAZY_FETCH=1 GIT_GRAFT_FILE=/dev/null \
    GIT_CONFIG_NOSYSTEM=1 HOME=/dev/null XDG_CONFIG_HOME=/dev/null
  if [ -e "$clone/.git" ]; then clone=$clone/.git; fi
  # Print the commit of one exact ref, or nothing if there is no such ref.
  tip() {
    found=$(git --git-dir="$clone" for-each-ref --format='%(objectname) %(refname) %(symref)' "$1/$branch" 2>&1) || return
    case $found in *': '*) return 1 ;; esac
    # A symbolic ref must stay beside the ref that was asked for.
    found=$(printf '%s\n' "$found" | awk -v space="$1/" -v ref="$1/$branch" \
      '$2 == ref { print ($3 == "" || index($3, space) == 1) ? $1 : "elsewhere" }')
    if [ -n "$found" ]; then
      # The listing can hide an unreadable ref behind an older packed one.
      exact=$(git --git-dir="$clone" -c core.warnAmbiguousRefs=false rev-parse --verify "$1/$branch") || return
      [ "$exact" = "$found" ] || return
      printf '%s\n' "$found"
    else
      # Only a path that does not exist, or a folder, means there is no such ref.
      file=$(git --git-dir="$clone" rev-parse --git-path "$1/$branch") || return
      if state=$(LC_ALL=C ls -d "$file" 2>&1); then [ -d "$file" ] && [ ! -L "$file" ]; return; fi
      case $state in *'No such file'* | *'Not a directory'*) ;; *) return 1 ;; esac
    fi
  }
  select_tip() {
    remotes=$(git --git-dir="$clone" remote) && bare=$(git --git-dir="$clone" rev-parse --is-bare-repository) || return
    if [ -z "$remotes" ]; then tip refs/heads; return; fi
    selected=$(tip refs/remotes/origin) || return
    if [ -z "$selected" ] && [ "$bare" = true ]; then selected=$(tip refs/heads) || return; fi
    printf '%s\n' "$selected"
  }
  listing() {
    git --no-replace-objects -c trailer.separators=: \
      -c advice.graftFileDeprecated=false --git-dir="$clone" \
      log --no-merges --encoding=UTF-8 --format="$1" "$commit" -- |
      sort | uniq -c | sort -rn
  }
  commit=$(select_tip) && [ -n "$commit" ] &&
    [ "$(git --git-dir="$clone" cat-file -t "$commit")" = commit ] &&
    listing '%an <%ae>' &&
    listing '%(trailers:key=Co-authored-by,key=Assisted-by,unfold)' ||
    { echo 'FAILED: discard this listing' >&2; exit 1; }
)
```

**If it fails, discard everything it printed**, even if some identities appear.
A partial listing can miss one, and recorded commits are never rechecked.
Check the branch name, restore the missing history and run it again before
continuing. It reads only this one clone, so it fails where a scan could borrow
an object from another configured path.

1. The first list shows authors. Copy your own ordinary addresses into
   `emails`. Copy any malformed spelling of yours exactly into
   `authorAddressAliases`. Check the co-author trailers for more of them.
2. The second list shows trailers. Add each confirmed agent address to its
   service in `aiServices`, and each `Assisted-by` value without an address
   to `names`. Add the model labels you see. Never add your own identity.
3. Point `ledger` at a new disposable file, run `auditor scan` and run the
   queries below. In the first, `1` is a match, `0` is checked without a match
   and blank is unchecked. Expect no blanks in a new ledger. The second lists
   what was recognized. Look for services with missing models or versions.
4. Compare the matches with the listing, but do not expect equal totals. The
   listing counts trailers by any author on the selected branch. The first query counts
   your qualifying commits once per source, and reports count distinct days.
   Repeated trailers, alias clones and two agents on one commit all make the
   listing higher. Investigate any other difference for the rules above.
5. Delete the disposable ledger, restore the real path and scan.

```sql
SELECT source, matched, count(*) FROM commits
LEFT JOIN co_author_checks USING(source, token) GROUP BY source, matched;
SELECT source, service, model, version, count(*) FROM service_credits
GROUP BY source, service, model, version;
```

## Local history coverage

Each source counts the commits reachable from one branch, `main` unless the
source names another `branch`. The first configured path decides where that
branch is read.

First path | Ref read for branch `B`
--- | ---
No configured remote | `refs/heads/B`
Ordinary clone or linked worktree with a remote | `refs/remotes/origin/B`
Bare clone with a remote | `refs/remotes/origin/B` if present, otherwise `refs/heads/B`

Auditor resolves that ref once and walks all parents of the resulting commit.
Commits merged from side branches count. Commits on unmerged branches, tags or a
detached HEAD do not, and neither do unpushed commits in an ordinary clone. The
checked-out branch and `origin/HEAD` are ignored. Auditor never fetches, so
`origin/B` is only as current as your last fetch. A missing, broken or unreadable
ref leaves the source incomplete. Nothing else is used in its place.

Any configured remote counts as a remote in this table, whatever its name, but
Auditor only looks under `refs/remotes/origin/`. An ordinary clone whose only
remote has another name is therefore incomplete. A bare one reads `refs/heads/B`.

A second clone never adds its own branches. Every accessible path of the same
source and Git object format can supply objects missing from the first, even
when it has no pending commits. Each configured path must still be available and
complete. A shallow first path contributes its available history. Shallow, unavailable or
unreadable paths leave the source incomplete for retry. If you no longer
need a clone, remove its path from `paths` and scan again. If it was the first
path, check that the next one has the branch you want.

**Older ledgers keep their wider scope.** Earlier versions counted every local and
remote-tracking branch. Those commits stay recorded and nothing marks them. For
totals limited to the selected branches, start with a fresh ledger.

Each source counts a full commit ID once and skips its completed ledger entries.
Days use the author's UTC instant. Merge traversal includes both sides, but history enumeration alone
cannot isolate contributions made only during merge conflict resolution.

Change extraction omits merge statistics to avoid counting changes from
both parents again. Gitlinks (mode 160000) are ignored independently on
each side. Transitions keep the ordinary file or symlink side, and symlinks
use the stored link text. No submodule checkout or fetch occurs. This can miss edits made only during merge conflict
resolution. Shallow or inaccessible history can leave changes incomplete
until the missing objects are restored locally.

Keep the logical source ID stable when moving a clone. List additional clones
under that same ID to share completion records. Every scan checks all reachable
history regardless of date. Removing a path, force-pushing or changing the
branch leaves captured activity intact and can add commits with new IDs. Rewriting or cherry-picking a
commit can give it a new ID, so the same work may count again.

The scan coordinator commits one result at a time. After interruption or
incomplete coverage, restore missing paths and objects and rerun to retry
unfinished reachable commits. Scans and exports require exclusive ledger access.

Forks and projects built on each other can contain the same commits. The ledger
records a shared commit under every source, so each source stays complete.
Reports count it once, from a single copy. A copy with recorded language activity
is preferred over one without, such as an older scan that could not recognize the
language. Among the rest, the source whose ID sorts first is used. That copy alone
supplies the lines, mode, AI services and classification history, even if another
copy holds different evidence. Queries on the ledger itself still see every copy.
Rebases, squashes and copied files create new commit IDs and count again. There is
no patch equivalence check. Matching a co-author credits the whole observed
commit as shared activity without fractional splits or claims of exclusivity.
Only include reviewed agent work when assigning assistance. Dates alone cannot
establish assistance. A missing AI trailer does not prove independent work. There are no per-commit or mixed-line mode overrides.

## Finishing a source

When you will lose a repository for good, such as on leaving a job, finish its
source while you still have the clone. Remote access is not needed.

```sh
auditor scan --finish old-job
```

This runs a full scan of that source alone, even if an earlier one succeeded. Only
if everything succeeds does it mark the source finished. Otherwise the source
stays active, keeps its progress and can be retried. An unknown ID is rejected
before the ledger is opened. Finishing covers the selected history available in
the local clone and says nothing about whether upstream has newer commits.

- Later scans never read a finished source's repository, even if the path is
  gone or has new commits. It no longer counts as missing. Repeating the
  request reports that it is already finished.
- Its records stay in every export. Editing its mode declarations still works.
  Leave the source in the configuration, with its old paths, for that.
- Auditor never finishes a source on its own. An active source whose clone is
  missing stays incomplete. Removing a source from the configuration keeps its
  records and its state.
- There is no way to reopen a finished source.

Before you give up the clone, follow the
[finishing procedure](docs/Archival-Acceptance.md#finish-a-source-before-losing-its-clone)
to confirm that a **restored** backup holds the finished state and final activity.
The ledger cannot restore code, other branches, stashes or uncommitted work.

## How language counts work

Git supplies textual line statistics for roots and ordinary changes. Auditor
uses the historical new path and blob for additions and the old ones for
deletions, including detected renames. Binary entries, excluded sides and
unchanged renames contribute no lines. An exact language override wins on
eligible paths. Otherwise `auditor-5` uses the bundled GitHub Linguist catalog
(see `src/Auditor/Linguist/Catalog.hs` for the pinned revision).

Auditor adds **Black** (`.blk`, canonical color `#000000`) locally in
`src/Auditor/Language.hs`. The generated upstream catalog stays unchanged.
Use `auditor export --summary-version 2` and find the entry with
`language == "Black"` in `provenance.localLanguages` to read its `color`.
No parser or override is required.

1. Look for a literal filename, falling back to the longest known suffix.
2. Intersect available candidates with recognized interpreter hints from a
   first-line shebang (including `#!/usr/bin/env python3` on a script without
   an extension) and Emacs or Vim modelines in the first or last five lines.
3. For ambiguous `.m`, look for declarations such as Mercury `:- module demo.`
   or Objective-C `@interface Demo`. An item such as `fn`, `use` or `pub`, or
   an attribute, can identify Rust for ambiguous `.rs`.
   These limited syntax checks mask comments and quoted strings and can
   miss valid constructs.
4. If several languages still fit, apply Linguist's own content rules for the
   extension to the first 50 KiB. For example, `.ts` is XML with a `<TS` tag
   and TypeScript otherwise. The usual language counts as `extension` evidence
   and a content match as `syntax`. Auditor covers `.cs`, `.ex`, `.gd`,
   `.h`, `.html`, `.json`, `.md`, `.php`, `.pl`, `.properties`, `.rs`, `.sol`,
   `.sql`, `.ts`, `.tsx`, `.txt`, `.vim`, `.yaml` and `.yml`. An OpenAPI file gets Linguist's own label, such as `OASv3-yaml`.
   Other shared extensions stay unresolved without clear hints.

Rule sets before `auditor-5` left some or all of these unresolved. Recorded commits keep
their earlier result, so start a fresh ledger to apply the new rules to them.

Only a unique compatible result earns a language. Missing hints, unresolved
ambiguity or conflicts leave lines unclassified when no single answer remains.
The scan reports unresolved volume. Successfully read uncertain files are
complete. Missing required blobs need repair and retry. The ledger records
method and rule version. Ordinary repeats skip completed commits even after
rule or exclusion changes. There is no embedded-language splitting or full
Linguist analysis.

## Ledger versions and reports

Before upgrading, export the older ledger to a fresh directory, verify the
copy and keep it separately. The first scan, including `--finish`, migrates
schemas 1 to 4 to schema 5 in an exclusive transaction without replacing any existing records. Schema 3
added `co_author_checks`, with one row per commit inspected for AI trailers.
Schema 4 adds `service_credits`, with one row per recognized service, model and
version on a commit. Empty text there means unknown. Schema 5 adds
`finished_sources`, with one row per finished source. Migration adds no rows to
these tables, so earlier matches keep an unknown service and every source stays
active, whatever its last status. `classification_runs`
records the rule version for each newly completed commit. `classifications`
groups its additions and deletions by method and language. An empty language
with method `unclassified` represents unresolved volume. Neither table stores
file names or contents. Join both on `(source, token)` to inspect a private
sample. A missing run means the earlier scanner retained no evidence. Its
unresolved volume is unknown. Old counts remain available and unchanged.
Exporting an older ledger alone preserves its schema. Older binaries cannot
read schema 5. Restore the verified original separately if needed.

In the [JSON report](docs/summary-v1.md), a nonzero addition or deletion makes
that UTC author date active for the language. Overall days count the union
across sources and modes. A date can qualify in both modes. The span runs
from first to last active day. Average days per year divides distinct days by
inclusive calendar years, counting partial and intervening zero years. Empty
groups have zero days and null span and average. Version 3 applies the same
measures to AI-assisted days by service, model and version. One commit can
count under several services, so their days do not add up to the overall total. Gaps may reflect incomplete
coverage. Moves, generated code and refactoring can inflate churn. These
measures cannot establish productivity, effort or years of experience.

## Troubleshooting and privacy

- For incomplete scans, check each configured alias, permissions, shallow
  boundaries and local object availability. Git warnings can also fail reads.
  Repair the local history separately and retry. An unavailable alias can
  leave coverage incomplete even if other work succeeded. Remove an obsolete one
  from `paths`.
- For a missing branch, check the source's `branch` and the
  [ref Auditor reads](#local-history-coverage) in its first path. Fetching is up
  to you.
- For unexpected totals, check exact aliases, ref reachability, UTC dates,
  exclusions and unresolved volume. Test changed rules with a separate empty
  ledger while keeping the original safe.
- For busy or blocked export, close competing tools and use a fresh writable
  directory. Never remove live SQLite sidecars to clear a lock.
- Use opaque source IDs and non-sensitive language labels (labels appear in
  JSON). Protect config, diagnostics and backups from shared logs and public
  repositories. Exclude sources whose terms prohibit keeping commit identifiers
  or activity records. No private data is needed for project verification.
