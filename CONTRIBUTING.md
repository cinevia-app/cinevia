# Contributing to Cinevia

Thank you for helping. This guide is for people and for AI agents working on their behalf; agents
also read [AGENTS.md](AGENTS.md). Questions are welcome in
[Discussions](https://github.com/cinevia-app/cinevia/discussions).

## Before you start

- **Bugs:** open an issue with the bug report form. The most useful thing you can attach is the output
  of the MCP tool `create_report` (or `sudo cinevia-server diagnose --report` on the server): version,
  platform and redacted logs, without tokens, user names or host names. Look through it before you post it.
  Without either: `cinevia-server --version`, your platform and the relevant lines of
  `journalctl -u cinevia-server -n 200`.
- **Discs that are not recognized:** use the disc report form with the output of
  `cinevia-server disc-image <image> --strict`. Never upload disc images or parts of films.
- **Bigger changes and protocol changes:** open an issue or discussion first. Protocol changes start with
  the change to `protocol/openapi.yaml`; server, reference server and conformance test follow in the
  same pull request.
- **Security issues:** never in public, see [SECURITY.md](SECURITY.md).

## Build and test

macOS with Swift 6 (Xcode or swift.org toolchain) or Linux with Swift 6 and `libsqlite3-dev`:

```bash
swift build && swift test                        # server and converter
for p in */Package.swift; do (cd "$(dirname "$p")" && swift test); done   # CineviaCore, CineviaProtocol, CineviaMCP, check
python3 -I scripts/docs-reconciliation.py        # openapi.yaml against docs/server.md
ruby scripts/protocol-reconciliation.rb          # protocol consistency, MCP parity table
python3 scripts/legacy-v1-map.py --check         # the /api/v1 name map is up to date
node scripts/language-check.mjs                  # everything in English (see "Language")
(cd clients/reference-web && node --test test/*.test.mjs)
```

Tests that need real disc images look for them in `~/Testdaten` and are skipped otherwise. Synthetic test
media: `check/test-media.sh` (needs ffmpeg). CI runs the same steps
([.github/workflows/ci.yml](.github/workflows/ci.yml)).

## Pull requests

A pull request is ready when:

1. **CI is green** (Linux, macOS, protocol consistency and `language-check`).
2. **The change comes with tests**, and the conformance test still passes for protocol-visible changes.
3. **One topic per pull request**, small commits, a description of *why*.
4. **You answered the template honestly**, including "tested on real hardware?" and whether an AI
   assistant wrote part of the change. Both are fine; we only want to know.
5. **Commits are signed off** (Developer Certificate of Origin, <https://developercertificate.org>):
   `git commit -s`. By signing off you confirm you may submit the change under Apache-2.0.

### Rules for AI-assisted contributions

AI help is welcome. Mass-produced pull requests are not. Concretely:

- **No pull request without a test run.** Paste the relevant output of `swift test` (or say which tests
  you ran) in the description. A pull request whose tests were never run gets closed.
- **No drive-by sweeps:** no repository-wide renames, reformatting, "typo fixes" across many files,
  dependency bumps or generated refactorings unless an issue asked for them.
- **At most one open pull request per person (or agent) at a time** until the first one is merged.
- **Read before you write:** follow the existing style, the domain terms below and the message codes.
- **A human is responsible.** The person opening the pull request answers review questions themselves.
- Maintainers may close pull requests without giving reasons. Please do not take it personally.

## What is not accepted

- Code under GPL/LGPL or other licences incompatible with Apache-2.0.
- Anything that decrypts or circumvents copy protection (AACS, BD+, CSS), keys, key databases or drive
  firmware. The server plays files you already have.
- Real film content in tests, fixtures or screenshots (copyright). Use the synthetic media generators.
- New dependencies without prior discussion (today: swift-nio, swift-nio-ssl, swift-log,
  swift-argument-parser, system SQLite).
- Telemetry, phoning home, licence checks, accounts with third parties.

## Language

All code, identifiers, comments, docs and commit messages are English. End-user guides may additionally
exist in German as `*.de.md`. The only place for German wire names is `/api/v1` with the module `LegacyV1`
(`Sources/cinevia-server/LegacyV1`, map in `protocol/legacy-v1-map.tsv`): wire-compat for app build 18.
CI checks this with `language-check` (`node scripts/language-check.mjs`; exceptions in
`scripts/language-check/allow.txt`).

Some domain terms have a fixed meaning: a *title* is a film or episode in the catalog, a *source* is a folder
the server scans, a *match* assigns files to a title, a *variant* is one version or cut of a title, a
*disc image* is an `.iso`/`.img` file, and the *converter* runs *jobs*. Please write issues and pull requests
in English; questions in German are fine in Discussions.

## Where things are

| Directory | Contents |
|---|---|
| `Sources/` | server (`cinevia-server`) and converter (`cinevia-converter`) |
| `CineviaCore/` | disc and container parsing (UDF, ISO 9660, MPLS/CLPI, IFO, Matroska, MPEG-TS/PS), no dependencies; also used by the apps |
| `CineviaProtocol/` | protocol types, no dependencies |
| `CineviaMCP/` | MCP core and the reference server with a demo catalog |
| `protocol/` | OpenAPI, MCP tools, permissions, message codes, conformance points, `/api/v1` name map |
| `check/` | conformance test (`proto-check`), synthetic test media |
| `clients/reference-web/` | reference web client |
| `scripts/` | building (`build-linux.sh`), installation (`install-server.sh`, `update.sh`), checks |

## Code of conduct

Be kind and assume good intent: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
