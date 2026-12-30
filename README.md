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

## Configuration

Try the synthetic [examples/auditor.json](examples/auditor.json) after building.
The sample needs no real clones or ledger.

```sh
cabal run auditor -- scan --config examples/auditor.json
cabal run auditor -- export --config examples/auditor.json
```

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
  `paths`. List duplicate clones as aliases under one ID. Keep that ID when
  moving a clone. Two IDs cannot own the same normalized path.
- Supply at least one entry across the `names` and `emails` arrays. These are
  exact Git author aliases, preserving case and whitespace. Use simple email
  addresses such as `casey@example.test`. `coAuthors` defaults to `false`.
  Set it to `true` to request matching the same aliases in standard parsed
  co-author trailers.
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
  a source must agree. Activity with no matching range and no default
  stays unassigned. `independent` means work without generative AI assistance.
  `ai-assisted` includes work produced by an AI agent and reviewed by you.
  These labels record the user's assessment and provide no forensic evidence.

To correct authorship for retained activity, edit the source declarations in
the configuration and run `scan` again. Auditor applies the changes using
stored UTC dates even when the source is unavailable. The scan still reports
incomplete coverage until the source is accessible again.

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

For a clean project rebuild and native installation, run the following with
`$HOME/.local/bin` on your PATH. Cabal can reuse its global dependency store.

```sh
cabal clean
cabal build all
install -Dm755 "$(cabal list-bin exe:auditor)" "$HOME/.local/bin/auditor"
auditor --help
```

The default build links dynamically to keep the executable small. Keep the
selected GHC installation, Cabal dependency store and SQLite runtime in place.
`cabal clean` removes project outputs safely. To move the executable to a
compatible Linux machine without the Haskell libraries, build with
`cabal build exe:auditor --disable-executable-dynamic` and locate it with
`cabal list-bin exe:auditor --disable-executable-dynamic`. The target still
needs the system libraries shown by `ldd` on that binary, including SQLite.

## Local history coverage

Auditor walks all parents of commits reachable from local branches
(`refs/heads/*`) and remote-tracking branches (`refs/remotes/*`) at the
configured paths. It never fetches. Remote-tracking refs reflect only the
last local update. Tag-only and detached-HEAD-only commits are outside coverage.
A shallow clone contributes its available history. Shallow, unavailable or
unreadable repositories leave their logical source incomplete for retry.

Each logical source counts a full commit ID once across branches and clone
aliases, skipping its completed ledger entries. Days use the author's UTC
instant. Merge traversal includes both sides, but history enumeration alone
cannot isolate contributions made only during merge conflict resolution.

Change extraction omits merge statistics to avoid counting changes from
both parents again. This can miss edits made only during merge conflict
resolution. Shallow or inaccessible history can leave changes incomplete
until the missing objects are restored locally.

Keep the logical source ID stable when moving a clone. List additional clones
under that same ID to share completion records. Every scan checks all reachable
history regardless of date. Removing a path or branch, or scanning an empty
repository, leaves captured activity intact. Rewriting or cherry-picking a
commit can give it a new ID, so the same work may count again.

The scan coordinator commits one result at a time. After interruption or
incomplete coverage, restore missing paths and objects and rerun to retry
unfinished reachable commits. Scans and exports require exclusive ledger access.
