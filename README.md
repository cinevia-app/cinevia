<div align="center">

<a href="https://cinevia-app.github.io"><img src="docs/images/logo.png" width="112" height="112" alt="Cinevia logo"></a>

# Cinevia

**Your films belong to you.**<br>
Your films, Blu-ray and DVD backups in full quality on Apple&nbsp;TV, iPhone, iPad and Mac,
served by an open media server on a Raspberry&nbsp;Pi or any Linux machine. No account, no transcoding. Speaks MCP.

**[Apps for Apple&nbsp;TV (tvOS), iPhone (iOS), iPad (iPadOS) and Mac (macOS)](https://github.com/cinevia-app/cinevia-apple)**

[![Licence: Apache-2.0](https://img.shields.io/github/license/cinevia-app/cinevia?color=7d3cc8)](LICENSE)
[![Release](https://img.shields.io/github/v/release/cinevia-app/cinevia?sort=semver&color=7d3cc8)](https://github.com/cinevia-app/cinevia/releases)
[![CI](https://github.com/cinevia-app/cinevia/actions/workflows/ci.yml/badge.svg)](https://github.com/cinevia-app/cinevia/actions/workflows/ci.yml)
[![Apps: tvOS 18, iOS 18, iPadOS 18, macOS 15](https://img.shields.io/badge/apps-tvOS%2018%20%C2%B7%20iOS%2018%20%C2%B7%20iPadOS%2018%20%C2%B7%20macOS%2015-555?logo=apple)](https://github.com/cinevia-app/cinevia-apple#requirements)
[![Server: Raspberry Pi, Linux arm64/amd64, Docker](https://img.shields.io/badge/server-Raspberry%20Pi%20%C2%B7%20Linux%20%C2%B7%20Docker-555)](docs/installation.md)
[![MCP server](https://img.shields.io/badge/MCP-server-7d3cc8)](docs/mcp-getting-started.md)
[![Glama MCP server](https://glama.ai/mcp/servers/cinevia-app/cinevia/badges/score.svg)](https://glama.ai/mcp/servers/cinevia-app/cinevia)

[Website](https://cinevia-app.github.io) ·
[Quick start](#quick-start) ·
[Apple apps](https://github.com/cinevia-app/cinevia-apple) ·
[MCP](#help-from-your-assistant-mcp) ·
[Docs](#documentation) ·
[Support](https://juergenkoller.software/en/cinevia/support/) ·
[German](README.de.md)

<a href="https://apps.apple.com/app/id6846833034"><img src="docs/images/app-store-badge-en.svg" height="54" alt="Download on the App Store"></a>

<img src="docs/images/devices.jpg" width="880" alt="Cinevia on Apple TV, Mac, iPad and iPhone (demo mode, invented titles)">

</div>

## What is Cinevia

- **Own, don't rent.** No account, no subscription, no region lock, no telemetry. Films stay on your disks.
- **Full quality.** The server never transcodes while you watch: a 4K UHD disc plays with its full bit rate.
  Only DVDs for Apple TV, iPhone and iPad and some audio formats get a suitable copy once. The client decodes; a Raspberry Pi only delivers bytes.
- **Disc images just work.** `.iso`/`.img` (UDF 2.50, ISO 9660), of DVD, Blu-ray, 4K UHD and HD DVD, Matroska,
  MPEG-TS, MP4: titles, chapters, audio and subtitle tracks are read directly, without mounting.
- **Matching you can check.** Every title shows where its identity came from (file name, disc, Wikidata,
  TMDB with your own key) and can be corrected and locked.
- **Open all the way.** Server, protocol and the Apple apps are Apache-2.0. Any client may use the
  protocol; the official app gets no private interface.

## What is in this repository

| Part | What it does |
|---|---|
| `cinevia-server` | catalog (SQLite), delivery per HTTP Range, HLS by remuxing (never re-encoding), devices, remote control, events, REST + MCP |
| `cinevia-converter` | optional converter on the same or another machine: audio (DTS/TrueHD → E-AC-3 …), DVD → H.264 next to the original, preview images; motion smoothing on a Mac |
| `CineviaCore`, `CineviaProtocol`, `CineviaMCP` | disc and container parsing, protocol types, MCP core and reference server (Swift packages, no dependencies) |
| `protocol/` | the open protocol: OpenAPI 3.1, MCP tools, permissions, message codes, conformance points |
| `check/` | conformance test for your own client or server (levels A–C, also as a container) |
| `clients/reference-web` | reference web client, served by the server at `/web/` |

Architecture in one line: **dumb server, smart client.** The server knows *what* is there and delivers
bytes; the client decides *how* to play it.

```mermaid
flowchart LR
  disks["Your films<br/>MKV · MP4 · ISO · Blu-ray/DVD folders"] --> server["cinevia-server<br/>Raspberry Pi · Linux · Docker"]
  server -- "HTTPS · bytes as they are" --> apps["Cinevia apps<br/>Apple TV · iPhone · iPad · Mac"]
  server -- "/web/" --> web["Web client"]
  server -- "MCP" --> ai["Your assistant<br/>(optional)"]
```

## Quick start

Raspberry Pi OS, Debian or Ubuntu on arm64 or amd64. Details, Docker and building from source:
[docs/installation.md](docs/installation.md) (German: [docs/installation.de.md](docs/installation.de.md)).

```bash
# download the installer and the checksums of the latest release, verify, run
curl -fsSLO https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh
curl -fsSLO https://github.com/cinevia-app/cinevia/releases/latest/download/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS && sudo bash install.sh
```

The installer checks the system, creates the system user `cinevia` and the `cinevia-server` service and asks
for your media folder (`--source DIR` skips the question, `--dry-run` only shows what would happen). Then open
`https://<your-pi>:8443/web/` once to finish the setup, open the Cinevia app, pick the server and tap "Pair".
The six-digit code is shown by the server, not the app: at `https://<your-pi>:8443/web/#/pairing` or with
`sudo cinevia-server pairing show`. Step by step:
[support page](https://juergenkoller.software/en/cinevia/support/#server) (setting up the server) and
[pairing](https://juergenkoller.software/en/cinevia/support/#koppeln). <!-- language-check: german-data (anchor of the external support page) -->

**Set up by your assistant?** [Quick start with your AI assistant](https://cinevia-app.github.io/en/quick-start/): what it does itself, what you do.

**Questions first?** The public help [cinevia-help](https://github.com/cinevia-app/cinevia-help) answers them in any
assistant that takes remote MCP servers, without an account; the same as a page: [help](https://cinevia-app.github.io/en/help/).

**With an assistant, even before there is a server:** [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) is a small local MCP server
that explains Cinevia, checks your machine over SSH, installs it (showing every command first, with a dry
run) and helps with pairing:

```bash
claude mcp add cinevia-setup -- npx -y github:cinevia-app/cinevia-setup
```

Then tell your assistant: *"Install Cinevia on my Raspberry Pi at 192.168.1.50."* Without the setup server it
finds the same steps in [AGENTS.md](AGENTS.md) and the [install skill](.claude/skills/cinevia-install/SKILL.md).

**Docker:**

```bash
FILMS=/srv/films docker compose -f compose.example.yml up -d
# or: docker run -d -p 8443:8443 -v cinevia_data:/data -v /srv/films:/films:ro ghcr.io/cinevia-app/cinevia-server \
#      start --data /data --source /films --without-bonjour
```

## Help from your assistant (MCP)

Cinevia speaks the [Model Context Protocol](https://modelcontextprotocol.io) at `https://<server>:8443/mcp`.
Search and match your films, start them on a device, run the converter, change settings, update and find errors: all of it works
through MCP tools. A few things stay with you on purpose, such as approving a device, inviting somebody or opening the
access from the internet; the assistant then tells you where to do it. Connect Claude Code, Claude Desktop or any other
MCP client and start with the prompt `cinevia_introduction` (what Cinevia is and what to do next on *your*
server) or the tool `status`; `cinevia_troubleshooting` walks through a diagnosis, and the tool `help`
has instructions from installing to watching away from home and backing up discs. Or just ask:

- *"Start Miami Vice in the living room."* (`start_playback`; the app must be open there)
- *"How do I get my HD DVDs into Cinevia?"* (`help`)
- *"Is my archive running? What went wrong last night?"* (`diagnose`)
- *"Which titles still need checking?"* and fix them together (`open_matches`, `set_match`)
- *"Write a bug report for this."* (`create_report`: version, platform, redacted logs, no tokens or names,
  shown to you before anything is filed)

Getting started: [docs/mcp-getting-started.md](docs/mcp-getting-started.md); certificates, Claude Desktop, Codex
and other clients: [docs/mcp-clients.md](docs/mcp-clients.md). No assistant? You do not need one: the web
interface, the docs and the apps work without.

## Apps

| Client | Platforms | Price | Licence |
|---|---|---|---|
| [Cinevia](https://github.com/cinevia-app/cinevia-apple) | Apple TV (tvOS 18), iPhone (iOS 18), iPad (iPadOS 18), Mac (macOS 15) | free to build yourself, [4.99 € in the App Store](https://apps.apple.com/app/id6846833034) | Apache-2.0 |
| Reference web client (`/web/`) | any browser | free | Apache-2.0 |
| *your client* | Android, Fire TV, Linux … | | |

You pay for convenience, not for freedom: the App Store version installs and updates itself on all your
devices, and buying it funds the work. To list your client here, open an issue with its conformance report.

## Protocol

- REST under `/api/v2` ([`protocol/openapi.yaml`](protocol/openapi.yaml)), errors as
  `application/problem+json` with stable codes ([`protocol/messages.md`](protocol/messages.md)).
  `/api/v1` stays available unchanged for older apps.
- Server-Sent Events at `/api/v2/events`, MCP (JSON-RPC 2.0, Streamable HTTP) at `/mcp`
  ([`protocol/mcp.md`](protocol/mcp.md)).
- Discovery via Bonjour/DNS-SD (`_cinevia._tcp`, and the legacy `_filmhort._tcp` for older apps). <!-- language-check: german-data -->
- Writing a client: [`docs/third-party-clients.md`](docs/third-party-clients.md); conformance:
  [`protocol/conformance.md`](protocol/conformance.md).

## Documentation

| Topic | Where |
|---|---|
| Installation (script, `.deb`, Docker, from source) | [docs/installation.md](docs/installation.md) · [German](docs/installation.de.md) |
| Running the server: folders, updates, backup, logs | [docs/operations.md](docs/operations.md) |
| Assistants and MCP | [docs/mcp-getting-started.md](docs/mcp-getting-started.md) · [docs/mcp-clients.md](docs/mcp-clients.md) · [AGENTS.md](AGENTS.md) |
| Protocol: REST, events, MCP tools, permissions | [protocol/openapi.yaml](protocol/openapi.yaml) · [protocol/mcp.md](protocol/mcp.md) · [protocol/permissions.md](protocol/permissions.md) |
| Writing your own client, conformance test | [docs/third-party-clients.md](docs/third-party-clients.md) · [protocol/conformance.md](protocol/conformance.md) |
| Converter (audio, DVD, previews) | [docs/converter.md](docs/converter.md) |
| Changes per version | [CHANGELOG.md](CHANGELOG.md) · [Releases](https://github.com/cinevia-app/cinevia/releases) |
| Help for people | [Support page](https://juergenkoller.software/en/cinevia/support/) · [Discussions](https://github.com/cinevia-app/cinevia/discussions) |

## Security

TLS by default with a pinned key, tokens with permissions per device, pairing with a six-digit code shown only
on the server (web page or `cinevia-server pairing show`), LAN only by default, no remote access preset.
Details and how to report a vulnerability: [SECURITY.md](SECURITY.md).

## Your discs, your decision

Cinevia plays files you already have. It does not decrypt anything and contains no keys. How to get from
the shelf to the archive (drives, DVD, Blu-ray, 4K UHD, checking, filing) and what the law says in some
countries is described in a separate project, [cinevia-sichern](https://github.com/cinevia-app/cinevia-sichern). <!-- language-check: german-data (repository name) -->
Whether you do it is up to you. Great films deserve to be bought: Cinevia makes bought films more
convenient, nothing else.

## Contributing

Welcome, from people and from people with assistants. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first;
agents start with [AGENTS.md](AGENTS.md). Pull requests need green CI, tests for the change and an honest
answer to "tested on real hardware?". All code, identifiers, comments, docs and commit messages are English.

## Licence

[Apache License 2.0](LICENSE). Third-party notices: [NOTICE](NOTICE),
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The licence does not grant rights to the name
"Cinevia" or its logo (Apache-2.0, section 6): forks are welcome under a different name.

Cinevia is made by Jürgen Koller Software GmbH. Imprint: <https://juergenkoller.software>. <!-- language-check: german-data (company name) -->
