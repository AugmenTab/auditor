# Auditor

Auditor is a local-first tool for preserving a personal record of engineering activity from Git history.

The first release will scan local repositories and export a SQLite snapshot and a JSON summary. It will report active days, activity span and average active days per year, with line counts by language and separate evidence of library and framework use.

## Native Linux installation

This bootstrap accepts `auditor scan` and `auditor export` and validates their
syntax. Each runs a synthetic in-memory backend check and prints a status
message. Neither reads repositories nor writes archives or export files. See
the [product requirements](docs/Auditor-PRD.md) for the planned release.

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
