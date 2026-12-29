# AGENTS.md

Guide for AI assistants and coding agents (Claude Code, Codex, Copilot, Cursor, Gemini CLI and others)
working with the Cinevia server. Humans are welcome to read it too.

There are two kinds of work. Pick the section that fits what your user asked for:

- **A. Helping a user** install, connect, run or troubleshoot Cinevia → sections 1–4.
- **B. Changing the code** of this repository → sections 5–8.

---

## 1. What Cinevia is

A media server for the Raspberry Pi and Linux (arm64, amd64). It catalogs films, Blu-ray and DVD backups
(files, folders and `.iso`/`.img` disc images) and delivers them byte for byte to clients such as the
Cinevia apps for Apple TV, iPhone, iPad and Mac. It never transcodes and never decrypts.

- Services (systemd): `cinevia-server`, optional converter `cinevia-converter`; system user `cinevia`.
- Data: `/var/lib/cinevia` (catalog, TLS key, tokens, backups), configuration: `/etc/cinevia/configuration.json`.
- Port 8443 (HTTPS with a self-signed certificate, key pinned by clients), web interface at `/web/`.
- REST at `/api/v2`, events at `/api/v2/events`, **MCP at `/mcp`** (Streamable HTTP, JSON-RPC 2.0).
  `/api/v1` is a compatibility layer for older apps.
- Discovery: Bonjour `_cinevia._tcp` (and the legacy `_filmhort._tcp` for older apps). <!-- language-check: german-data -->

## 2. Installing for a user

**If you can start local MCP servers** (Claude Code, Claude Desktop, Codex …), use
[cinevia-setup](https://github.com/cinevia-app/cinevia-setup): it works before the server exists and offers the
tools `explain`, `check_machine`, `install` (dry run by default), `find_servers`, `pair_device`, `status` and
`next_steps`. Each result says what to confirm with the user next.

```bash
claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup
```

Otherwise follow the install skill step by step:
[`.claude/skills/cinevia-install/SKILL.md`](.claude/skills/cinevia-install/SKILL.md)
(it is plain Markdown; agents other than Claude Code can read it as instructions).
Reference for humans: [docs/installation.md](docs/installation.md).

Ground rules while installing:

- **Show each command before you run it** and explain in one line what it does.
- **Ask before** anything that changes disks or mounts (`/etc/fstab`, `mkfs`, `mount`), firewall rules,
  users or existing services. **Never** format, repartition or delete anything on a disk with films.
- **Never forward the normal port (8443) to the internet**, no "exposed host", no DMZ, no tunnel to it. Watching away from
  home has its own way since 2.2.0: a separate port that only plays films, switched on by the user in the browser, never by
  you. Follow [docs/remote-access.md](docs/remote-access.md) (tool `help`, topic `remote_access`); a VPN works too.
- Verify downloads with `SHA256SUMS` before running them.

## 3. Connecting an assistant (MCP)

Getting started: [docs/mcp-getting-started.md](docs/mcp-getting-started.md). Certificates, Claude Desktop,
Codex and other clients: [docs/mcp-clients.md](docs/mcp-clients.md). Short version for Claude Code:

```bash
# on the server: a token with only the permissions you need (shown once)
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name claude --permissions read,control,maintain,manage
# on your computer: trust the server's certificate, then add the server
export NODE_EXTRA_CA_CERTS=~/.cinevia/certificate.pem
claude mcp add --transport http cinevia https://<server>:8443/mcp --header "Authorization: Bearer mh1_..."
```

**First call after connecting:** the prompt `cinevia_introduction` (what Cinevia is, the next steps for this
server: setup pending, no source, devices to pair, audio) or the tool `status` (version, setup, sources,
number of titles, waiting pairings, open hints, next steps). Both need only `read`. **Before you answer a how-to question, call
the tool `help`** (topics `installation`, `apps`, `pairing`, `remote_access`, `discs`, `sources`, `converter`, `companion_audio`, `backup`, `moving`, `update`, `privacy`;
`language` en or de): its texts fit the server version. The same texts are resources `cinevia://help/{topic}`.

Permissions: `read`, `play`, `control` (remote control), `maintain` (edit catalog, jobs), `convert` (converter),
`manage` (tokens, devices, settings, updates), `measure` (metrics). Give an assistant the least it needs.
`diagnose` and `create_report` need `manage`; without it, use `sudo cinevia-server diagnose [--json|--report]`
on the server.

## 4. Running and troubleshooting

Start with the prompt **`cinevia_troubleshooting`** or directly the MCP tool **`diagnose`**: system, service,
folders and permissions, network, Bonjour, disk space and recent errors in one answer, without secrets. Then,
as needed:

| Question | Tool or command |
|---|---|
| Where do I start? | prompt `cinevia_introduction`, tool `status` |
| Is it running? | `diagnose`; `systemctl status cinevia-server`; `journalctl -u cinevia-server -n 100` |
| Which titles need checking? | `open_matches`, then `set_match` / `confirm_match` with the user |
| A source shows nothing | `get_source_findings`, `list_source_content`, `scan_source` |
| A disc is read wrongly | `check_title`, `get_check_reports`; on the server `cinevia-server disc-image <image> --strict` |
| Converter queue | `jobs_overview`, `list_jobs`, `retry_job`, `cancel_job` |
| What is playing? Start a film in the living room | `list_devices`, `start_playback`, `control_playback` (the app must be open there) |
| How do I back up a DVD, Blu-ray, 4K UHD or HD DVD? | `help` topic `discs`; guide and tools: [cinevia-sichern](https://github.com/cinevia-app/cinevia-sichern) |
| Watching away from home | `help` topic `remote_access` |
| Pairing a device: where is the code? | web `https://<server>:8443/web/#/pairing`, `sudo cinevia-server pairing show` (`pairing confirm <code>` to approve, `web-link` for a one-time browser link); MCP `pending_pairings` only if the user enabled it (`"mcpPairing": true`) |
| Update available? | `check_update` (installing it: `install_update`, **only after the user agrees**) |

The full list with parameters: [protocol/mcp.md](protocol/mcp.md). For people, point to the support page:
[setting up the server](https://juergenkoller.software/en/cinevia/support/#server),
[pairing a device](https://juergenkoller.software/en/cinevia/support/#koppeln). <!-- language-check: german-data (anchor of the external support page) -->
The server's `instructions` (sent on `initialize`) describe the recommended order of calls.

**Bug reports:** call **`create_report`**. It returns a ready report (version, platform, redacted logs,
no tokens, no user names, no host name). **Show the full text to the user and ask for consent
before** you file it, e.g. with `gh issue create --repo cinevia-app/cinevia --title "…" --body-file report.md`,
or let the user paste it into the bug report form. Never file issues on your own initiative.

**Do not, without explicit consent:** confirm or lock matches in bulk, delete sources or sidecars
(`clean_up_source`), revoke tokens, install updates, change the converter settings (`set_settings`).

---

## 5. Building and testing

Swift 6 on macOS or Linux (Linux needs `libsqlite3-dev`). No other system dependencies for the server.

```bash
swift build                                      # server and converter
swift test                                       # server tests
for p in */Package.swift; do (cd "$(dirname "$p")" && swift test); done   # CineviaCore, CineviaProtocol, CineviaMCP, check
python3 -I scripts/docs-reconciliation.py        # endpoints in openapi.yaml vs. docs/server.md
ruby scripts/protocol-reconciliation.rb          # protocol consistency and MCP parity
python3 scripts/legacy-v1-map.py --check         # the /api/v1 name map is up to date
node scripts/language-check.mjs                  # everything in English (section 6)
(cd clients/reference-web && node --test test/*.test.mjs)   # reference web client
```

Run the tests that cover your change **before** you propose it, and paste the result into the pull
request. Tests needing real disc images look in `~/Testdaten` and are skipped without them; never add
real film material. Synthetic media: `check/test-media.sh` (ffmpeg).

Conformance test against a running server:
`swift run --package-path check proto-check --url https://127.0.0.1:8443 --insecure --token mh1_... --level B`.

## 6. Conventions

- **All code, identifiers, comments, docs and commit messages are English.** End-user guides may
  additionally exist in German as `*.de.md`. The only place for German wire names is `/api/v1` with the
  module `LegacyV1` (`Sources/cinevia-server/LegacyV1`, map in `protocol/legacy-v1-map.tsv`): wire-compat
  for app build 18. CI enforces this with `language-check` (`node scripts/language-check.mjs`).
- **Every error text has a message code** in `protocol/messages.md`; `MessageTests` enforces it.
- **Protocol changes** start in `protocol/openapi.yaml`; server, reference server (`CineviaMCP/`), MCP tool
  description (`protocol/mcp.md`) and conformance test (`check/`) change in the same pull request.
  Additive only until a new major version: old names stay as aliases.
- **No new dependencies** without an issue first. Today: swift-nio, swift-nio-ssl, swift-log,
  swift-argument-parser, system SQLite.
- **The server never decodes, transcodes or decrypts** media (image subtitles to PNG are the one
  exception). Decoding belongs to clients, conversion to the converter.
- Small commits, one topic each, tests with the change.

## 7. Pull requests from agents

Read [CONTRIBUTING.md](CONTRIBUTING.md). In short:

1. **One pull request at a time** per user/agent, one topic, no drive-by renames, reformatting or
   dependency bumps.
2. **Tests run and pasted.** Pull requests without a test run are closed.
3. **Fill in the template honestly**, including "tested on real hardware?" and "AI assistance".
4. **Sign-off is the human's**: the DCO line (`git commit -s`) certifies the human's right to contribute.
   Ask your user to sign off; do not invent a name or e-mail.
5. If an issue exists, link it. If not, and the change is more than a small fix, open (or ask the user to
   open) an issue first.

## 8. Never

- Add keys, key databases, drive firmware, decryption or copy-protection circumvention code.
- Commit real film content, posters or screenshots of copyrighted films.
- Print, log or commit tokens (`mh1_...`), private keys or the user's IP addresses and paths in reports.
- Add telemetry, phoning home, licence checks or accounts with third parties.
