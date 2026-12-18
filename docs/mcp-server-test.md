# MCP on the server: test with Claude Code

As of 2026-11-08. Server from main (`c428feb` and the fix after it), Claude Code 2.1.319, macOS.
Description of the tools: `protocol/mcp.md`; implementation: docs/server.md, section MCP.
The names below are the current ones (protocol v2); the test itself ran with the earlier German names.

## Setup

A source in the scratchpad with five files:

- Dune (2021), Blade Runner 2049 (2017) and Mad Max Fury Road (2015) from `~/Testdaten/filme`, as
  hard links; this way the sidecars do not end up in `~/Testdaten`.
- Two test files of the app under invented names: `Amelie (2001).mkv` (HEVC HDR10) and
  `Bridge by the River.mkv` (MPEG-2).

```bash
cinevia-server token create --data $D --name "Claude Code" --permissions read,maintain
cinevia-server start --data $D --source $Q --address 127.0.0.1 --port 48765 --without-tls --log-level debug
claude mcp add --transport http -s local cinevia-test http://127.0.0.1:48765/mcp \
  --header "Authorization: Bearer mh1_..."
claude mcp list        # cinevia-test: ... (HTTP) - ✔ Connected
```

## Run 1: without TLS, token `read,maintain`

`claude -p` with the task of using all tools in turn (`--allowedTools mcp__cinevia-test`).
Claude Code works in revision 2026-07-28 (stateless, `server/discover` first); the log
shows only `tools/call ... -> ok`.

| Tool | Result |
|---|---|
| `open_matches` | 5 open, reason "only the file name is known" |
| `search_titles` "dune", "blade runner 2049" | 1 hit each, relevance 1 |
| `check_title` Dune | H.264 High 1920x1080, 23.976 frames/s, SDR; TrueHD 7.1 eng and deu, AC-3 5.1 eng and deu, AC-3 2.0 deu; 3 PGS |
| `set_match` tmdb_id 438631, year 2021, note | `suggestion`, note as evidence (source `user`), sidecar next to the file |
| `confirm_match` | `confirmed`, locked, `locked_by: MCP (claude-code)` |
| `create_job` convert_audio, Blade Runner, eac3 | `job-1` waiting; the server picks the DTS tracks 2, 3, 4 (`A_DTS`, DTS-HD MA according to the track name) |
| Resource `cinevia://sources` | `qu-source`, reachable, 5 files |
| `scan_source` qu-source | done: "6 files, 1 new" |

Two findings from Claude Code itself:

1. **The scan counted the sidecar as a file.** `set_match` had just written the sidecar next to
   Dune. Fixed: sidecars (`*.cinevia.json`) and partially uploaded results
   (`*.part`) are not files of the catalog (test in CatalogTests). The restart afterwards reports
   5 files again.
2. **Confirming without a TMDB lookup.** Dune could be confirmed although no evidence had been compared
   with TMDB. That is as described: confirming refuses only for `open` and for
   contradicting evidence. With the lookup (docs/offen.md 22) there would be matching or
   non-matching evidence.

## Run 2: TLS with a self-signed certificate, token `read` only

```bash
claude mcp add --transport http -s local cinevia-tls https://127.0.0.1:48766/mcp --header "Authorization: Bearer mh1_..."
claude mcp list                                              # ✘ UNABLE_TO_VERIFY_LEAF_SIGNATURE
NODE_EXTRA_CA_CERTS=$D/tls/certificate.pem claude mcp list   # ✔ Connected
```

The server's certificate names the host name, `localhost`, `<host>.local` and `127.0.0.1`.
Claude Code (Node) trusts it when `NODE_EXTRA_CA_CERTS` points to it. Claude Code has no
pinning.

| Tool | Result |
|---|---|
| `search_titles` "mad max" | Mad Max Fury Road (2015), relevance 0.95 |
| `check_title` | H.264 High 1920x1080, 23.976 frames/s, SDR, TrueHD 7.1 eng and deu |
| `set_match` year 2015 | error (isError): "set_match needs the permission 'maintain'; the token Claude Code TLS has read." |

Claude Code repeated the message verbatim and, on its own initiative, suggested `convert_audio` for the
TrueHD tracks, without creating the job.

## Automated tests

`Tests/CineviaServerTests/MCPTests.swift`, with curl against the server with TLS:

- **Authentication:** 401 without a token or with a wrong token, 403 for a foreign `Origin`, 403 for a
  token without `read`.
- **Discovery and lists:** `server/discover`, `tools/list` with the seven tools,
  `resources/list`, `resources/read` (title and unknown URI).
- **Permissions:** a token with only `read` may search, but not call `set_match`.
- **Matching:** set, confirm (idempotent), lock, unlock, sidecar on disk,
  `open_matches` before and after.
- **Scan:** `scan_source` as SSE with `notifications/progress`, then the new title in the
  search and the number of files in `cinevia://sources`.
- **Jobs:** `create_job` with smooth (default 60), duplicate, convert_audio without a
  DTS or TrueHD track, unknown kind.
- **Old revisions:** `initialize` (2025-06-18), `resources/read` with `Mcp-Session-Id`, `DELETE`.

## Open

- Playback tools (`start_playback`, `control_playback`) and the resource
  `cinevia://devices` come with devices and `/playback/negotiate`.
- The sidecar resource (now `cinevia://files/{file_id}/sidecar`) was still missing at the time; the sidecar lies next to the file.
- `scan_source` does not yet honor `path` and `checksums`; the scan is not stored as a job
  in the database (`job-scan-<time>` cannot be retrieved).
- Canceling a running tool when the client closes the stream (as in the example server).
