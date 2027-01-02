# MCP interface (protocol 1.0.0-rc.1)

The server offers an MCP server at `/mcp` (Model Context Protocol, JSON-RPC 2.0 over Streamable
HTTP). The tools cover the same functions as the REST API (`openapi.yaml`), so that the media
library can be maintained and controlled from a language model, e.g. from Claude Code: "match The
Divide to TMDB ID 38541 and play it in the living room" (docs/analyse.md section 8).

Tool and resource names are product-neutral. Reference implementation: `CineviaMCP/` (core) and
`CineviaMCP/Sources/ExampleCatalog` (tools against an in-memory catalog).

## 1. Transport

The server speaks two eras side by side (dual era per MCP `basic/versioning`). The stateless
revision `2026-07-28` is preferred. The revisions with `initialize` and a session remain as a
fallback for older clients.

| Item | Definition (both eras) |
|---|---|
| Endpoint | `https://<host>:<port>/mcp`, JSON-RPC 2.0 over Streamable HTTP |
| Protocol versions | `2026-07-28` (preferred, stateless), `2025-11-25`, `2025-06-18`, `2025-03-26` (with session) |
| Authentication | `Authorization: Bearer <token>` with a token from pairing or from `POST /api/v2/tokens` (see `openapi.yaml`). Without a valid token: `401` with `WWW-Authenticate: Bearer`. The token's permissions apply as with REST (column "Permission" in section 2); the example server knows only one token with all permissions. OAuth per MCP authorization is not planned; a home server has no authorization server. |
| Origin | Requests with an `Origin` header are accepted only from configured origins (default: localhost, 127.0.0.1, [::1]), otherwise `403`. Protection against DNS rebinding; requests without `Origin` (no browser) are allowed. |
| Tool errors | Domain errors and invalid tool input are returned as a result with `isError: true` and a readable message, so that the model can correct itself. HTTP errors unrelated to JSON-RPC (token, origin, `Accept`, `Content-Type`) are returned as `application/problem+json` with `code`. |
| Images | A tool may return images (such as a screenshot of an app): one `content` item per image, `{"type": "image", "data": "<Base64>", "mimeType": "image/png"}` per the MCP specification, after the text and before the JSON text of the structure. Base64 without line breaks; if the text is empty, only the images are sent. Core: `ToolResult.images` with `ToolImage(data:mimeType:)` (section 6.3). |
| Progress | If the client sends a `progressToken` and accepts `text/event-stream`, the server responds with SSE: first `notifications/progress`, then the response, after which the stream ends. Otherwise `application/json`. |

### 1.1 Revision 2026-07-28 (stateless)

| Item | Definition |
|---|---|
| Detection | A request belongs to `2026-07-28` if `params._meta` carries the key `io.modelcontextprotocol/protocolVersion` (or the method is `server/discover` or `subscriptions/listen`). `initialize` always leads into the old era. |
| No handshake, no session | No `initialize`, no `Mcp-Session-Id`, no `ping`, no `logging/setLevel`, no `resources/subscribe`, no GET stream, no `DELETE` (both `405` without a session). |
| `_meta` per request | Required: `io.modelcontextprotocol/protocolVersion`, `io.modelcontextprotocol/clientCapabilities`. Recommended: `io.modelcontextprotocol/clientInfo` (the name ends up in `locked_by`, e.g. `MCP (claude-code)`). `io.modelcontextprotocol/logLevel` is accepted, but the example server sends no log messages. If a required key is missing: `400` with `-32602`. |
| Headers per request | `MCP-Protocol-Version` (equal to the version in `_meta`), `Mcp-Method` (equal to `method`), and for `tools/call` and `resources/read` also `Mcp-Name` (tool name or URI). Values outside ASCII as `=?base64?<Base64>?=`. If a header is missing or does not match the body: `400` with `-32020` (HeaderMismatch). |
| Methods | `server/discover`, `tools/list`, `tools/call`, `resources/list`, `resources/templates/list`, `resources/read`, `subscriptions/listen`, `prompts/list`, `prompts/get`. Any other method: `404` with `-32601`. |
| `server/discover` | Returns `supportedVersions` (all four, newest first), `capabilities` (as below, without `logging`), `instructions` and `_meta["io.modelcontextprotocol/serverInfo"]` (`name: "cinevia"`). May be called before any other request, or not at all. |
| Results | Every result carries `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`. |
| Caching | `ttlMs` and `cacheScope` for: `server/discover` 3 600 000 / `public`; `tools/list`, `resources/templates/list` and `prompts/list` 300 000 / `public`; `resources/list` 30 000 / `private`; `resources/read` 0 / `private` (catalog data can change at any time and depends on the token). |
| `subscriptions/listen` | Replaces the GET stream and `resources/subscribe`. The response is an SSE stream; the first message is `notifications/subscriptions/acknowledged` with `_meta["io.modelcontextprotocol/subscriptionId"]` (= ID of the request) and the accepted filter. The server accepts only `resourceSubscriptions` (a list of URIs); `toolsListChanged`, `promptsListChanged` and `resourcesListChanged` are dropped because the lists do not change. After that, `notifications/resources/updated` with the same `subscriptionId`, and a keep-alive every 15 s as an SSE comment. On an orderly end (server shutting down), the response to `subscriptions/listen` arrives with `resultType: "complete"`. |
| SSE | No event IDs, no resumption. `X-Accel-Buffering: no`, so that intermediaries do not buffer. If the client closes the stream, the request counts as canceled (not yet implemented in the example server, see `mcp-test.md`). |
| Protocol errors | `-32700` parse, `-32600` invalid, `-32601` unknown method (`404`), `-32602` parameters (unknown tool, unknown resource, missing `_meta`), `-32020` header mismatch (`400`), `-32022` version not supported (`400`, `data: {supported, requested}`). |
| Fallback | A client that supports only old revisions sends `initialize` and gets the old era. A client following `2026-07-28` gets `400` without a known error code from an old server and falls back to `initialize` on its own. |

### 1.2 Revisions 2025-11-25, 2025-06-18, 2025-03-26 (with session)

| Item | Definition |
|---|---|
| Version | On `initialize`, the server responds with the requested version if it supports it, otherwise with `2025-11-25`. An `MCP-Protocol-Version` header with an unknown version results in `400`. |
| Session | `initialize` returns `Mcp-Session-Id`; all further requests carry it. If it is missing: `400`; if unknown or expired (1 h without activity and without an open stream): `404`, and the client initializes again. `DELETE /mcp` ends the session (`204`). |
| POST | One JSON-RPC message (with `2025-03-26` also a batch). Only notifications or responses: `202` without content. |
| GET | `Accept: text/event-stream` opens the stream for messages from the server (`notifications/resources/updated`, `notifications/message`). Keep-alive every 15 s as an SSE comment. Without `text/event-stream` in `Accept`: `405`. No resumption via `Last-Event-ID` (event IDs are set anyway). |
| Protocol errors | As above, but an unknown method with `200`/`-32601` and an unknown resource with `-32002`. |

Capabilities (`capabilities` in `server/discover` or in the `initialize` response):

```json
{
  "tools": { "listChanged": false },
  "resources": { "subscribe": true, "listChanged": false },
  "prompts": { "listChanged": false },
  "logging": {}
}
```

`logging` only in the old era, `prompts` only on the server (section 2.3), not in the example catalog. In addition,
`serverInfo` (`name: "cinevia"`) and `instructions` with the recommended flow (see 4).

Claude Code 2.1.319 starts with `server/discover` and then works in `2026-07-28` (see
`mcp-test.md`, test 2).

## 2. Tools at a glance

| Tool | REST counterpart | Permission | Kind |
|---|---|---|---|
| `search_titles` | `GET /titles` (search, genre, year_from, year_to, fsk, sort, language, conversion, available) | read | read-only |
| `check_title` | `GET /titles/{id}` (with metadata, `language`) and `GET /progress/{title_id}` | read | read-only |
| `set_match` | `PUT /titles/{id}/identity` (without `status`) | maintain | modifying, idempotent |
| `confirm_match` | `PUT /titles/{id}/identity` with `status: confirmed` | maintain | modifying, idempotent |
| `scan_source` | `POST /sources/{id}/scan` | maintain | modifying, reports progress |
| `start_playback` | `POST /playback/negotiate` + `POST /devices/{id}/playback` | control | modifying |
| `control_playback` | `POST /devices/{id}/commands` | control | modifying |
| `list_devices` | `GET /devices` (without capabilities) | read | read-only |
| `list_jobs` | `GET /jobs` (status, kind, limit, after) | read | read-only |
| `help` | none: answers a question or returns a topic, `cinevia://help/{topic}` and the shared help | read | read-only |
| `continue_watching` | `GET /progress?watched=false`, with the titles | read | read-only |
| `read_log` | none: the last log lines from memory, redacted | manage | read-only |
| `read_performance` | `GET /performance/machine` and `GET /performance/reports` | read | read-only |
| `prepare_action` | none: link to the page `#/confirm` of the web interface, where the user confirms | read | read-only |
| `open_matches` | `GET /review` | read | read-only |
| `create_job` | `POST /jobs` | maintain | modifying |
| `create_jobs` | `POST /jobs/batch` | maintain | modifying, idempotent |
| `enqueue_dvds` | `POST /jobs/enqueue` (`?probe=1`) | maintain | modifying, idempotent |
| `get_settings` | `GET /settings` | manage | read-only |
| `set_settings` | `PATCH /settings` | manage | modifying, idempotent |
| `clean_up_source` | `POST /sources/{id}/cleanup` (`?probe=1`) | maintain | modifying, idempotent |
| `list_source_content` | `GET /sources/{id}/content` (path, media_kind, sidecar, after) | manage | read-only |
| `get_source_findings` | `GET /sources/{id}/findings` (orphaned sidecars with candidate and suggestion) | manage | read-only |
| `get_check_reports` | `GET /titles/{id}/check-reports` | read | read-only |
| `list_genres` | `GET /genres` | read | read-only |
| `list_series` | `GET /series` | read | read-only |
| `list_episodes` | `GET /series/{id}/episodes` | read | read-only |
| `get_offset` | `GET /files/{id}/offset` | read | read-only |
| `set_offset` | `PUT /files/{id}/offset` | play | modifying, idempotent |
| `decide_duplicates` | `POST /review/duplicates` | maintain | modifying |
| `get_watchlist` | `GET /lists/watchlist` | read | read-only |
| `set_watchlist` | `PUT`/`DELETE /lists/watchlist/{title_id}` | play | modifying, idempotent |
| `list_profiles` | `GET /profiles` | read | read-only |
| `jobs_overview` | `GET /jobs/overview` | read | read-only |
| `cancel_job` | `DELETE /jobs/{id}` | maintain | modifying |
| `retry_job` | `POST /jobs/{id}/retry` | maintain | modifying, idempotent |

Old tool names, v1 (old): the server and the example server still accept the German tool names of
protocol v1 (for example `titel_suchen` for `search_titles`; full list in `protocol/legacy-v1-map.tsv`, <!-- language-check: german-data -->
category `tool`) as hidden aliases in `tools/call`. They are not listed in `tools/list`; new clients
use only the English names.

`recognize_subtitles` (image track to text via OCR, drafted in server session 34, implemented in 46,
docs/converter.md 11) is part of the server's `kind` enumeration of `create_job` (input `file_id`,
`parameter.track`, `parameter.language`); the example server does not know this kind and does not offer it.

The server (`/mcp` on the real catalog) offers all tools of the table. In addition it has `help`, `continue_watching`, `read_log`, `prepare_action`, `read_performance`, `list_devices`,
`list_jobs`, `status`, `diagnose`, `create_report` and `pending_pairings`, which the example server does not offer.
`start_playback` and `control_playback` send `device.command` to the event stream of the paired app and wait a moment
(12 s and 3 s) for the state it reports; if the app does not carry the command out in that time, the result is an error. `create_jobs` creates jobs per title of a
list or per episode of a series (episode DVDs); `enqueue_dvds` does so for all DVD titles with
`conversion: possible` (movies first, limit per call, preview with `probe`; with `thumbnails: true`
also one `thumbnail` job per DVD title without a poster, the example server creates none);
`get_settings`/`set_settings` handle the night window, order and limits of the converter (the example
server keeps them in memory only); `jobs_overview`, `cancel_job` and `retry_job` handle the queue like
the REST routes. The tools from `list_genres` on, `create_jobs`, `enqueue_dvds`, the settings tools and
the three job tools have schema, description and permission in one place (`ToolData.Schema` and the
shared descriptions in `ToolData` in CineviaProtocol); a test on the server checks that it offers them
exactly that way. The server's `tools/list` is kept as a golden file in
`Tests/CineviaServerTests/Golden/mcp-tools-list.json`; changes show up in the diff
(`CINEVIA_GOLDEN=write swift test --filter MCPGoldenTests` rewrites it).

Rules that apply to all tools:

- A tool never confirms on its own. `set_match` always results in `suggestion`; only
  `confirm_match` sets `confirmed` (and locks). If the evidence does not fit, it refuses, unless
  `despite_conflict: true` is given (the model should ask the user first).
- `set_match` changes locked titles only with `unlock: true`.
- `decide_duplicates` only after asking the user; candidates are listed in `open_matches` under
  `duplicates` (like `GET /review`).
- Lists (`search_titles`, `list_series`, `list_episodes`, `get_watchlist`) return `next` when there is
  more; the next page is fetched with `after` set to this value (like `after` in REST). `from` (number of
  items already read) is deprecated since 1.0.0-rc.1 (`deprecated: true` in the schema) and still works
  until 1.0.0; if both are sent, `after` wins.
- With MCP, `locked_by` is `MCP (<clientInfo.name>)`, so that it stays traceable who confirmed.
- `start_playback` negotiates the variant using the device's stored capabilities
  (same rules as `POST /playback/negotiate`, including `capabilities.rules`, e.g. no DTS from 2160p on
  webOS; a reason caused by a rule names `rule`). If nothing fits, the result is an error with a
  reason and a conversion suggestion; devices that are not connected report "not reachable" immediately.
- Every result has a short text for humans and `structuredContent` according to `outputSchema`;
  the JSON is also included as a second text block in `content` (for clients before `2025-06-18`).
- Devices are addressed by ID or name (case and diacritics are ignored).
- Inputs and outputs are types from `CineviaProtocol` (`ToolData.TitleSearchInput` etc.); where
  there is a REST counterpart, the output is its schema (`search_titles` returns `SearchResult` with
  `items`, `open_matches` returns `ReviewList`). A test in the package `CineviaMCP` checks that schemas
  and types name the same fields.

### 2.1 Parity with REST

Every operation in `openapi.yaml` has an MCP counterpart (tool or resource) or a justified
exception; both are recorded on the operation (`x-mcp`, `x-mcp-exception`). `ruby scripts/protocol-reconciliation.rb`
checks this in CI (job `test:protocol`) together with the consistency of the description (permissions,
401/403, `after`/`next`, `*_values`, deprecated names, version) and, with `--write`, writes this table.
The exceptions follow three lines: media and images are bytes for players and screens; pairing,
tokens, and profiles with PIN and age rating stay with the human at the device; routes for other
programs (converter, test device, health check, Prometheus, event stream) have their own counterpart.

<!-- parity:start (generated: ruby scripts/protocol-reconciliation.rb --write; source x-mcp/x-mcp-exception in openapi.yaml) -->
134 operations: 50 with a tool, 2 with a resource only, 82 justified exceptions, 0 gaps.
45 tools (45 on the server), 8 resources and templates.

| Operation | Permission | MCP counterpart or exception |
|---|---|---|
| `GET /server` | none | Exception: self-description before pairing; an MCP client gets its own in server/discover or initialize |
| `GET /health` | none | Exception: operations endpoint for health checks and reachability probes, nothing for a language model |
| `POST /setup` | none | Exception: issues the first token with all permissions; only from the browser in the local network, nothing for a language model |
| `GET /setup/drives` | manage | Exception: setup in the browser; a language model does not need the computer's drives and folders |
| `GET /update` | manage | `check_update` |
| `POST /update/check` | manage | `check_update` |
| `POST /update/install` | manage | `install_update` |
| `GET /update/channel/certificate` | manage | Exception: trusting a certificate is decided by a human who compared the fingerprint themselves; a language model should neither prepare nor set this |
| `PUT /update/channel/trust` | manage | Exception: trusting a certificate is decided by a human who compared the fingerprint themselves; a language model should neither prepare nor set this |
| `DELETE /update/channel/trust` | manage | Exception: trusting a certificate is decided by a human who compared the fingerprint themselves; a language model should neither prepare nor set this |
| `GET /metrics` | measure | Exception: operational data for Prometheus with its own permission measure; not part of the protocol |
| `GET /pairing` | manage | `pending_pairings` |
| `POST /pairing` | none | Exception: pairing needs the code on the device and issues a token; a language model should not pair devices |
| `GET /pairing/{pairing_id}` | none | Exception: pairing needs the code on the device and issues a token; a language model should not pair devices |
| `POST /pairing/{pairing_id}/confirm` | none | Exception: pairing needs the code on the device and issues a token; a language model should not pair devices |
| `POST /pairing/{pairing_id}/approve` | manage | Exception: approving pairs a device; that is decided by a human who compared the identifier on the device (route A: MCP only reads) |
| `GET /invitations` | invite or manage | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `POST /invitations` | invite or manage | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `DELETE /invitations/{invitation_id}` | invite or manage | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `POST /invitations/{invitation_id}/approve` | manage | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `POST /invitations/challenge` | none | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `POST /invitations/redeem` | none | Exception: an invitation gives somebody access; link and code must not end up in a model's history |
| `GET /away` | manage | Exception: setting up the router is done by a human at the router |
| `PATCH /away` | manage | Exception: opening the home to the internet is decided by a human |
| `POST /away/check` | manage | Exception: setting up the router is done by a human at the router |
| `GET /performance/machine` | read | `read_performance` |
| `POST /performance/runs` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `GET /performance/runs/{run_id}` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `DELETE /performance/runs/{run_id}` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `POST /performance/runs/{run_id}/disks` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `GET /performance/runs/{run_id}/memory` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `GET /performance/runs/{run_id}/film` | play | Exception: measures between the server and the device that asks; a person starts it in the app |
| `GET /performance/reports` | read | `read_performance` |
| `POST /performance/reports` | play | Exception: written by the app after a check or a playback |
| `DELETE /performance/reports` | play | Exception: deleting the history is decided by a human in the app |
| `GET /me` | token | Exception: information about the caller's own token; with MCP, every tool error names the permissions, and list_profiles names the active profile (active) |
| `PATCH /me` | control | Exception: switching profiles with a PIN belongs on the device's screen; otherwise the PIN would end up in the model's history |
| `GET /profiles` | read | `list_profiles` |
| `POST /profiles` | maintain | Exception: profiles with age rating and PIN are created by the user on the device; a model should not change any rating |
| `GET /profiles/{profile_id}` | read | `list_profiles` |
| `PATCH /profiles/{profile_id}` | maintain | Exception: profiles with age rating and PIN are changed by the user on the device; a model should not change any rating |
| `DELETE /profiles/{profile_id}` | maintain | Exception: deleting a profile also removes its progress and watchlist; only the user on the device |
| `GET /kids` | read | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `PATCH /kids` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `POST /kids/unlock` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `DELETE /kids/unlock` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `GET /kids/unrated` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `POST /kids/profiles` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `PATCH /kids/profiles/{profile_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `DELETE /kids/profiles/{profile_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `GET /kids/today` | read | Exception: time rules are decided by parents on the device; a model should not extend the time of a child |
| `GET /kids/profiles/{profile_id}/today` | control | Exception: time rules are decided by parents on the device; a model should not extend the time of a child |
| `PATCH /kids/profiles/{profile_id}/today` | control | Exception: time rules are decided by parents on the device; a model should not extend the time of a child |
| `GET /kids/profiles/{profile_id}/releases` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `GET /kids/releases/titles/{title_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `PUT /kids/releases/titles/{title_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `GET /kids/releases/series/{series_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `PUT /kids/releases/series/{series_id}` | control | Exception: releases and the parent PIN are decided by parents on the device; a model should neither know the PIN nor release anything |
| `POST /me/away` | play | Exception: the token belongs to the device that asks; it must not end up in a model's history |
| `POST /me/renew` | token | Exception: renews the caller's token; the client does this itself before expiry, not the model |
| `GET /audit` | manage | Exception: security log with addresses and token names; stays out of a model's history, even with manage |
| `GET /tokens` | manage | Exception: only the human issues and revokes tokens: a model that issues tokens to itself extends its own permissions |
| `POST /tokens` | manage | Exception: only the human issues and revokes tokens: a model that issues tokens to itself extends its own permissions |
| `DELETE /tokens/{token_id}` | token, own or manage | Exception: only the human issues and revokes tokens: a model that issues tokens to itself extends its own permissions |
| `GET /titles` | read | `search_titles`, `cinevia://catalog` |
| `GET /export` | manage | Exception: the whole catalog as a file for moving and backup (megabytes); the resource cinevia://catalog gives the overview |
| `GET /settings` | manage | `get_settings` |
| `PATCH /settings` | manage | `set_settings` |
| `GET /genres` | read | `list_genres` |
| `GET /series` | read | `list_series` |
| `GET /series/{series_id}/episodes` | read | `list_episodes` |
| `GET /series/{series_id}/images/{image_kind}` | read | Exception: images are bytes for display, not conversation content; the addresses are in the lists (poster, backdrop, logo) |
| `GET /titles/{title_id}` | read | `check_title`, `cinevia://titles/{title_id}` |
| `GET /titles/{title_id}/identity` | read | `check_title` |
| `PUT /titles/{title_id}/identity` | maintain | `set_match`, `confirm_match` |
| `GET /titles/{title_id}/check-reports` | read | `get_check_reports` |
| `PUT /titles/{title_id}/check-reports` | maintain | Exception: check reports are submitted by a device in check mode with its measurements; a model has none |
| `GET /titles/{title_id}/variants` | read | `check_title` |
| `GET /titles/{title_id}/images/{image_kind}` | read | Exception: images are bytes for display, not conversation content; the addresses are in the lists (poster, backdrop, logo) |
| `GET /titles/{title_id}/candidates/{candidate}/image` | read | Exception: images are bytes for display, not conversation content; the address is in the review list (candidates[].image) |
| `GET /review` | read | `open_matches`, `cinevia://review_list` |
| `POST /review/duplicates` | maintain | `decide_duplicates` |
| `GET /files/{file_id}` | read | `check_title`, `cinevia://files/{file_id}/sidecar` (example server only) |
| `GET /files/{file_id}/stream` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `HEAD /files/{file_id}/stream` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/content/{inner_path}` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/title-stream` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/hls/{hls_path}` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/subtitles` | play | `check_title` |
| `GET /files/{file_id}/subtitles/{track}` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/subtitles/{track}/images/{number}` | play | Exception: media (bytes via Range) is played by a player, not a language model; start_playback sends it to a device |
| `GET /files/{file_id}/chapters` | play | Exception: chapter marks are needed by the player; check_title names chapter_count per variant |
| `GET /files/{file_id}/offset` | read | `get_offset` |
| `PUT /files/{file_id}/offset` | play | `set_offset` |
| `GET /sources` | read | `cinevia://sources` |
| `POST /sources` | manage | Exception: folders on the server are chosen by the operator during setup in the browser, not by a language model |
| `GET /sources/{source_id}` | read | `cinevia://sources` |
| `DELETE /sources/{source_id}` | manage | Exception: folders on the server are chosen by the operator during setup in the browser, not by a language model |
| `POST /sources/{source_id}/cleanup` | maintain | `clean_up_source` |
| `GET /sources/{source_id}/content` | manage | `list_source_content` |
| `GET /sources/{source_id}/findings` | manage | `get_source_findings` |
| `GET /stills` | manage | `open_stills` |
| `GET /stills/{title_id}/image` | manage | Exception: images are bytes for display, not conversation content; the address is in open_stills (image) |
| `POST /stills/{title_id}/approve` | manage | `approve_still` |
| `POST /stills/{title_id}/discard` | manage | `discard_still` |
| `POST /sources/{source_id}/scan` | maintain | `scan_source` |
| `POST /playback/negotiate` | play | `start_playback` |
| `GET /devices` | read | `list_devices`, `cinevia://devices` |
| `GET /devices/{device_id}` | read | `list_devices`, `cinevia://devices` |
| `PATCH /devices/{device_id}` | read, own or manage | Exception: devices are named by the user; a model only needs the list (cinevia://devices) |
| `DELETE /devices/{device_id}` | read, own or manage | Exception: unpairing revokes the device's tokens; only the user |
| `POST /devices/{device_id}/playback` | control | `start_playback` |
| `POST /devices/{device_id}/commands` | control | `control_playback` |
| `PUT /devices/{device_id}/state` | token, only the device itself | Exception: reported only by the device itself (its own token) |
| `GET /progress` | read | Exception: the continue-watching list is shown by the app; check_title names the progress per title |
| `GET /progress/{title_id}` | read | `check_title` |
| `PUT /progress/{title_id}` | play | Exception: progress is reported by the player during playback; a model does not set it |
| `DELETE /progress/{title_id}` | play | Exception: progress is reported by the player during playback; a model does not set it |
| `GET /lists/{list}` | read | `get_watchlist` |
| `GET /lists/{list}/{title_id}` | read | `get_watchlist` |
| `PUT /lists/{list}/{title_id}` | play | `set_watchlist` |
| `DELETE /lists/{list}/{title_id}` | play | `set_watchlist` |
| `GET /events` | read | Exception: event stream (SSE) for clients; MCP clients subscribe to resources (subscriptions/listen or resources/subscribe) |
| `GET /jobs` | read | `list_jobs`, `cinevia://jobs` |
| `POST /jobs` | maintain | `create_job` |
| `GET /jobs/{job_id}` | read | `list_jobs`, `cinevia://jobs` |
| `DELETE /jobs/{job_id}` | maintain | `cancel_job` |
| `POST /jobs/{job_id}/retry` | maintain | `retry_job` |
| `POST /jobs/claim` | convert | Exception: converter route (permission convert) between two programs, not a case for a language model |
| `POST /jobs/batch` | maintain | `create_jobs` |
| `POST /jobs/enqueue` | maintain | `enqueue_dvds` |
| `GET /jobs/overview` | read | `jobs_overview` |
| `PUT /jobs/{job_id}/progress` | convert | Exception: converter route (permission convert) between two programs, not a case for a language model |
| `PUT /jobs/{job_id}/result` | convert | Exception: converter route (permission convert) between two programs, not a case for a language model |
<!-- parity:end -->

### 2.2 Server only: help for operations (work order 77)

These tools exist only on the real server, not in the example catalog (`ToolData.Name.onlyServer`; schemas in
`CineviaProtocol/ToolSchemas.swift`). `status` (section 2.3) needs the permission `read`, the three here the
permission `manage`; none of them changes anything; `diagnose` and `create_report` reveal no secrets,
`pending_pairings` (below) reveals pairing codes and is therefore off by default. Described for users in
`docs/installation.md`, section "Help via MCP".

| Tool | Input | Result |
|---|---|---|
| `diagnose` | none | `version`, `system`, `time`, `problems`, `hints`, `points` (each with `area` system/service/folder/network/bonjour/memory/log, `name`, `state` ok/hint/problem, `text`, `next_step`) and `warnings` (last 15 warnings and errors from the log, redacted). Text: one sentence with the first three problems, then all points. |
| `create_report` | `description` (optional, in the user's words) | `title` (suggestion for the issue) and `text`: Markdown with description, environment, diagnosis as a table and a log excerpt. Redacted: tokens (`mh1_***`), bearer values, pairing codes, key values, user names in `/home/...` and `/Users/...`, the host name (`<host>`), IPv4 except for the first byte. The model shows the text and lets the user submit it themselves. |

The same without a running service, on the machine: `cinevia-server diagnose` (exit 2 on problems), `--json` (same
shape as the tool), `--report [--description TEXT]`. The command also reads `systemctl is-active cinevia-server` and
the warnings in the journal (as root).

**`pending_pairings`** (route A, approved by the owner on 26.11., server session 86; permission `manage`, read-only,
no input): the devices that are currently waiting for their code, like `GET /pairing` (`items` each with `id`,
`device_name`, `device_kind`, `platform`, `code`, `identifier`, `valid_until`, `approved`). Text: per device the
name, code, identifier and remaining time. The model states the code and identifier; the user compares the
identifier with the one on the device and enters the code there. The tool cannot approve or pair
(`POST /pairing/{id}/approve` stays with the human). Because the code is enough to pair, the tool is
**off by default** on the server: `"mcpPairing": true` in configuration.json plus a restart turns it on; otherwise
it responds with a tool error that says so and names `sudo cinevia-server pairing`. Every read is recorded in the
audit log (`pairings_read_mcp`).

### 2.3 Getting started: `status`, prompts and help (work order 87)

So that Cinevia can be fully explained, set up and operated via MCP, the server has an entry point for models
and humans. Everything with the permission `read`, without secrets, language `de` or `en`: argument `language`
(or `?language=en` on the help URI), otherwise the `Accept-Language` of the HTTP request, otherwise `de`. Described
for users in [docs/mcp-getting-started.md](../docs/mcp-getting-started.md).

**`status`** (read-only, input `language`): `version`, `setup` (`done`/`open` as in `GET /server`), `sources`
(each with `id`, `name`, `reachable`, `files`), `title` (count), `to_check` (status open or suggestion),
`pending_pairings` (count, **without** code), `companion_audio` (`automatic`, `with`, `affected`), `hints` (points
of the diagnosis with `snapshot` problem or hint, problems first, without log excerpt, redacted like
`create_report`) and `next_steps` (sentences in the chosen language: fix problems, set up, choose a source,
pair a device, companion audio, check matches). Text: one overview line, hints, numbered steps.

**Prompts** (`prompts/list`, `prompts/get`; capability `prompts` with `listChanged: false`; in `2026-07-28` with
`ttlMs` 300000 and `cacheScope` public for the list; there, `prompts/get` needs `Mcp-Name` with the prompt name):

| Prompt | Arguments | Message (one, role `user`) |
|---|---|---|
| `cinevia_introduction` | `language` | What Cinevia is, what an assistant can do here, how it proceeds (explain the state, offer `next_steps` one at a time, ask before making changes), list of help resources; below that, the current text of `status`. |
| `cinevia_troubleshooting` | `description` (the user's words, redacted), `language` | Flow: `diagnose`, problems before hints, per point the cause and `next_step`, help resources, finally show `create_report` and let the user submit it themselves. If the token lacks `manage`, the prompt names the route on the machine (`sudo cinevia-server diagnose`). Below that, the text of `status`. |

Unknown prompt, missing required argument, or an argument that is not text: JSON-RPC error -32602.

**Help resources** (`text/markdown`): `cinevia://help/{topic}` as a template and per topic in `resources/list`; topics
`pairing`, `sources`, `companion_audio`, `backup`, `update`, `privacy`; the language is chosen with
`?language=en|de`. Short versions of `docs/installation.de.md` (de), `docs/installation.md` (en) and
`docs/operations.md`; `HelpTests` checks that commands, settings and tools in the texts exist there. Unknown
topic: like any unknown resource.

## 3. Resources

| URI | Content |
|---|---|
| `cinevia://catalog` | `{snapshot, title}`: all titles in short form (`TitleSummary`) |
| `cinevia://review_list` | like `open_matches` (`ReviewList`), up to 500 items |
| `cinevia://devices` | list `{items}` of the devices with `connected`, capabilities and playback state |
| `cinevia://sources` | list `{items}` of the sources with reachability and measured bandwidth |
| `cinevia://jobs` | list `{items}` of the jobs, newest first |
| `cinevia://titles/{title_id}` (template) | title as in `check_title.title` |
| `cinevia://files/{file_id}/sidecar` (template, also per file in `resources/list`) | content of the sidecar file next to the file (a disc image with several episodes: one sidecar with all titles) |
| `cinevia://help/{topic}` (template, also per topic in `resources/list`; server only) | help as Markdown (section 2.3) |

All as `application/json`, help as `text/markdown`. Subscribing works in `2026-07-28` via `subscriptions/listen` with
`resourceSubscriptions`, in the old era via `resources/subscribe`; changes (match, scan, playback state) arrive
as `notifications/resources/updated` over the respective stream. For large catalogs, `resources/list` does not
list the sidecars individually, only the template.

Old URIs, v1 (old): the server still reads `mediathek://katalog`, `mediathek://pruefliste`, <!-- language-check: german-data -->
`mediathek://quellen`, `mediathek://auftraege`, `mediathek://titel/{titel_id}` and <!-- language-check: german-data -->
`cinevia://hilfe/{thema}` (with the old topic names and `?sprache=`) and maps them to the URIs above; <!-- language-check: german-data -->
the content then uses the v1 names.

Sidecar (portable match that survives moving the files): one file per video or disc image, containing
`file` (kind, size, optional SHA-256, all paths of the same bytes) and a list `title`. A movie has
one item, a disc image with several episodes one per episode with `playlist` (decided 08.11.2026).

```json
{
  "format": "cinevia-sidecar",
  "version": 1,
  "file": { "kind": "img", "size": 46871150592, "paths": ["Series/Game of Thrones/S01_D1.img"] },
  "title": [
    { "title_id": "tit-0002", "kind": "episode", "playlist": "00001.mpls", "duration": 3711,
      "identity": { "tmdb_id": 1399, "title": "Winter Is Coming", "year": 2011, "status": "confirmed",
                    "series": { "tmdb_id": 1399, "title": "Game of Thrones", "season": 1, "episode": 1 },
                    "origin": "existing", "locked": true, "evidence": [ "..." ] } },
    { "title_id": "tit-0003", "kind": "episode", "playlist": "00002.mpls", "duration": 3358,
      "identity": { "title": "The Kingsroad", "status": "suggestion", "origin": "disc", "locked": false,
                    "series": { "title": "Game of Thrones", "season": 1, "episode": 2 }, "evidence": [ "..." ] } }
  ],
  "written_at": "2026-11-08T17:59:36Z"
}
```

A complete example is in the schema `Sidecar` in `openapi.yaml`.

File name of the sidecar: `<file>.cinevia.json` next to the video file or disc image, e.g.
`The Divide (2011).mkv.cinevia.json` or `S01_D1.img.cinevia.json` (`WireProtocol.sidecarSuffix`).
Sidecars written before 2.0 (`<file>.mediathek.json`, `format: mediathek-sidecar`) are still read (LegacyV1).
Schema `Sidecar` in `openapi.yaml`. <!-- language-check: german-data -->

## 4. Recommended flow (also in `instructions`)

0. At the start of a conversation, `status` (on the server); explanations from `cinevia://help/{topic}`
1. `search_titles` -> ID
2. `check_title` -> read evidence and hints
3. `set_match` -> status `suggestion`, new evidence
4. Show the evidence to the user; only then `confirm_match`
5. Playback: `start_playback` with the device name, then `control_playback`
6. If no variant fits: offer `create_job` with `kind: conversion` (the server never transcodes)
7. If negotiation suggests `request_smoothing` (device with `frame_rate_smoothing: upfront`, no
   smoothed variant yet): offer `create_job` with `kind: smooth` and the `job` from the suggestion.
   If the variant already exists, a tool error is returned (REST: 409 `variant_present`); recompute only on
   explicit request with `parameter.renew: true`. If a variant lacks a language that another file has,
   the offer attaches it as `audio[].file_id`/`url`; a separate audio job (`kind: convert_audio`) is
   needed only if no playable codec is available.

Converters (cinevia-converter, a Pi with ffmpeg) fetch their jobs via REST (`POST /jobs/claim`
with `supports.kinds`); MCP only creates them. Finished jobs show up as the event `job.done`, and the
resource `cinevia://jobs` and the title change (`notifications/resources/updated`).
A job that is briefly `running` in `cinevia://jobs` and then `waiting` again with the message "Converter
did not confirm receipt, waiting again" is not an error: the converter stopped while claiming it, and the
server hands it out again (`confirm_receipt`, server session 52). A model does not need to do anything, not even
retry; the example server (`--converter-demo`) confirms receipt like the real converter.

## 5. Tools in detail

The following schemas are generated from `tools/list` of the reference server, so they are exactly
what a client sees:

```bash
cd CineviaMCP
swift run mcp-example-server --tools | python3 scripts/tools-after-mcp-md.py ../protocol/mcp.md
```

### `search_titles` (Search titles)

Searches movies and series episodes across all sources, tolerantly (case, umlauts and accents, punctuation and articles don't matter; word starts, partial words, one typo from four characters on, also written together like "bladerunner2049"). Searches title, original title, series, episode title, cast, director and description; a year in search filters ("Running Man 1987"), s01e02 filters episodes. Hits ordered by quality, match_reason per item (title, title_start, title_words, title_partial, original_title, series, cast, director, typo, content). Without search: all titles. Filters genre (from list_genres), year_from, year_to, fsk, sort, conversion and available as in GET /titles; further pages with after (the value next of the response). Returns a short form with id, match status, availability, genres and runtime.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "after": {
      "description": "Next page: the value of next from the previous response (like after in REST)",
      "type": "string"
    },
    "available": {
      "description": "true: only playable titles; false: only the others, with available_reason",
      "type": "boolean"
    },
    "conversion": {
      "description": "Only DVD titles in this state; possible finds those for which create_job with convert_video is worthwhile",
      "items": {
        "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
        "enum": [
          "possible",
          "waiting",
          "running",
          "done"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "damaged": {
      "description": "true: only titles with a file that has places the disc could not be read (read the disc again); false: only the others",
      "type": "boolean"
    },
    "descending": {
      "default": false,
      "type": "boolean"
    },
    "format": {
      "description": "Only titles with a variant in one of these formats (by resolution: uhd 4K, bluray HD, hddvd HD DVD, dvd SD)",
      "items": {
        "enum": [
          "uhd",
          "bluray",
          "hddvd",
          "dvd"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "from": {
      "default": 0,
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: index of the first item. New: after",
      "minimum": 0,
      "type": "integer"
    },
    "fsk": {
      "description": "Only titles with a known FSK rating up to and including",
      "enum": [
        0,
        6,
        12,
        16,
        18
      ],
      "type": "integer"
    },
    "genre": {
      "description": "Genre family from list_genres (id or name, e.g. science-fiction or Comedy) or a genre within it (Q-ID, e.g. Q471839)",
      "type": "string"
    },
    "hdr": {
      "description": "true: only titles with an HDR variant; false: only those without",
      "type": "boolean"
    },
    "kind": {
      "enum": [
        "movie",
        "episode",
        "extra"
      ],
      "type": "string"
    },
    "language": {
      "default": "de",
      "description": "Language of the texts (genres, description)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "search": {
      "description": "Search text, e.g. \"divide\" or \"thrones 2011\"; also matches cast, director and description",
      "type": "string"
    },
    "sort": {
      "description": "Omitted: by relevance with search, otherwise by name",
      "enum": [
        "name",
        "year",
        "added",
        "runtime"
      ],
      "type": "string"
    },
    "status": {
      "description": "Only titles with this match status",
      "items": {
        "enum": [
          "confirmed",
          "suggestion",
          "open"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "year_from": {
      "type": "integer"
    },
    "year_to": {
      "type": "integer"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "available": {
            "type": "boolean"
          },
          "available_reason": {
            "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
            "enum": [
              "disc_image_missing",
              "source_unreachable",
              "being_copied"
            ],
            "type": "string"
          },
          "backdrop": {
            "description": "Landscape image (path), for landscape cards",
            "type": "string"
          },
          "conversion": {
            "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
            "enum": [
              "possible",
              "waiting",
              "running",
              "done"
            ],
            "type": "string"
          },
          "damaged": {
            "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
            "type": "boolean"
          },
          "formats": {
            "description": "Formats of the reachable variants by resolution, best first",
            "items": {
              "enum": [
                "uhd",
                "bluray",
                "hddvd",
                "dvd"
              ],
              "type": "string"
            },
            "type": "array"
          },
          "genres": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "hdr": {
            "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "kind": {
            "enum": [
              "movie",
              "episode",
              "extra"
            ],
            "type": "string"
          },
          "logo": {
            "description": "Title logo (path, PNG with transparent background)",
            "type": "string"
          },
          "match_reason": {
            "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
            "enum": [
              "title",
              "title_start",
              "title_words",
              "title_partial",
              "original_title",
              "series",
              "cast",
              "director",
              "typo",
              "content",
              "year"
            ],
            "type": "string"
          },
          "original_title": {
            "type": "string"
          },
          "poster": {
            "type": "string"
          },
          "relevance": {
            "type": "number"
          },
          "resolution": {
            "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
            "type": "string"
          },
          "runtime": {
            "description": "Seconds, from the metadata",
            "type": "number"
          },
          "runtime_expected": {
            "type": "number"
          },
          "series": {
            "type": "object"
          },
          "status": {
            "enum": [
              "confirmed",
              "suggestion",
              "open"
            ],
            "type": "string"
          },
          "title": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "watchlisted": {
            "description": "On the account's watchlist",
            "type": "boolean"
          },
          "year": {
            "type": "integer"
          }
        },
        "required": [
          "id",
          "kind",
          "title",
          "status",
          "available"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "next": {
      "type": "string"
    },
    "total": {
      "type": "integer"
    }
  },
  "required": [
    "items",
    "total"
  ],
  "type": "object"
}
```

### `check_title` (Check title)

Shows a title in full: identity with status and evidence (e.g. year in the library vs. TMDB, playlist runtime vs. TMDB), metadata (description, genres, director, cast, FSK) in language, all variants with storage locations and technical details, playback progress. Plus an assessment with hints on what to do.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "language": {
      "default": "de",
      "description": "Language of the texts (genres, description)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "progress": {
      "description": "Saved playback position (openapi.yaml, schema PlaybackProgress)",
      "properties": {
        "changed_at": {
          "type": "string"
        },
        "device_id": {
          "type": "string"
        },
        "duration": {
          "type": "number"
        },
        "file_id": {
          "type": "string"
        },
        "position": {
          "type": "number"
        },
        "title_id": {
          "type": "string"
        },
        "watched": {
          "type": "boolean"
        }
      },
      "required": [
        "title_id",
        "position",
        "watched",
        "changed_at"
      ],
      "type": "object"
    },
    "rating": {
      "properties": {
        "evidence_items_without_comparison": {
          "type": "integer"
        },
        "hints": {
          "items": {
            "type": "string"
          },
          "type": "array"
        },
        "matching_evidence_items": {
          "type": "integer"
        },
        "mismatched_evidence": {
          "type": "integer"
        },
        "status": {
          "enum": [
            "confirmed",
            "suggestion",
            "open"
          ],
          "type": "string"
        }
      },
      "required": [
        "status",
        "hints"
      ],
      "type": "object"
    },
    "title": {
      "properties": {
        "id": {
          "type": "string"
        },
        "identity": {
          "description": "Identity as in openapi.yaml (schema Identity)",
          "properties": {
            "evidence": {
              "items": {
                "type": "object"
              },
              "type": "array"
            },
            "locked": {
              "type": "boolean"
            },
            "locked_at": {
              "type": "string"
            },
            "locked_by": {
              "type": "string"
            },
            "origin": {
              "type": "string"
            },
            "original_title": {
              "type": "string"
            },
            "runtime_expected": {
              "type": "number"
            },
            "series": {
              "type": "object"
            },
            "status": {
              "enum": [
                "confirmed",
                "suggestion",
                "open"
              ],
              "type": "string"
            },
            "title": {
              "type": "string"
            },
            "tmdb_id": {
              "type": "integer"
            },
            "wikidata_id": {
              "type": "string"
            },
            "year": {
              "type": "integer"
            }
          },
          "required": [
            "title",
            "status",
            "evidence",
            "locked"
          ],
          "type": "object"
        },
        "kind": {
          "type": "string"
        },
        "metadata": {
          "description": "Metadata as in openapi.yaml (schema Metadata): description, genres, runtime, director, cast, fsk, sources ...",
          "type": "object"
        },
        "variants": {
          "items": {
            "type": "object"
          },
          "type": "array"
        }
      },
      "required": [
        "id",
        "kind",
        "identity",
        "variants"
      ],
      "type": "object"
    }
  },
  "required": [
    "title",
    "rating"
  ],
  "type": "object"
}
```

### `set_match` (Set match)

Sets the identity of a title (TMDB ID, Wikidata ID, title, year, for episodes series with season/episode). The server fetches the data and renews the evidence. The result is always status suggestion, never confirmed: then check the evidence and call confirm_match. Locked titles only with unlock: true.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "note": {
      "description": "Reason, appears as evidence",
      "type": "string"
    },
    "original_title": {
      "type": "string"
    },
    "series": {
      "description": "Only for series episodes",
      "properties": {
        "episode": {
          "minimum": 0,
          "type": "integer"
        },
        "episode_title": {
          "type": "string"
        },
        "season": {
          "minimum": 0,
          "type": "integer"
        },
        "title": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        }
      },
      "required": [
        "title",
        "season",
        "episode"
      ],
      "type": "object"
    },
    "title": {
      "type": "string"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-0001",
      "type": "string"
    },
    "tmdb_id": {
      "description": "TMDB ID of the movie or series",
      "minimum": 1,
      "type": "integer"
    },
    "unlock": {
      "default": false,
      "description": "Required if the title is confirmed and locked",
      "type": "boolean"
    },
    "wikidata_id": {
      "description": "e.g. Q12345",
      "type": "string"
    },
    "year": {
      "maximum": 2100,
      "minimum": 1880,
      "type": "integer"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "hint": {
      "type": "string"
    },
    "identity": {
      "description": "Identity as in openapi.yaml (schema Identity)",
      "properties": {
        "evidence": {
          "items": {
            "type": "object"
          },
          "type": "array"
        },
        "locked": {
          "type": "boolean"
        },
        "locked_at": {
          "type": "string"
        },
        "locked_by": {
          "type": "string"
        },
        "origin": {
          "type": "string"
        },
        "original_title": {
          "type": "string"
        },
        "runtime_expected": {
          "type": "number"
        },
        "series": {
          "type": "object"
        },
        "status": {
          "enum": [
            "confirmed",
            "suggestion",
            "open"
          ],
          "type": "string"
        },
        "title": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        },
        "wikidata_id": {
          "type": "string"
        },
        "year": {
          "type": "integer"
        }
      },
      "required": [
        "title",
        "status",
        "evidence",
        "locked"
      ],
      "type": "object"
    },
    "title_id": {
      "type": "string"
    }
  },
  "required": [
    "title_id",
    "identity"
  ],
  "type": "object"
}
```

### `confirm_match` (Confirm match)

Confirms the suggested identity of a title and locks it (default) so that scans and enrichment no longer change it. Refuses if the status is open or evidence does not match (then despite_conflict: true, only after asking the user).

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "despite_conflict": {
      "default": false,
      "description": "Confirm even if evidence does not match",
      "type": "boolean"
    },
    "lock": {
      "default": true,
      "type": "boolean"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "identity": {
      "description": "Identity as in openapi.yaml (schema Identity)",
      "properties": {
        "evidence": {
          "items": {
            "type": "object"
          },
          "type": "array"
        },
        "locked": {
          "type": "boolean"
        },
        "locked_at": {
          "type": "string"
        },
        "locked_by": {
          "type": "string"
        },
        "origin": {
          "type": "string"
        },
        "original_title": {
          "type": "string"
        },
        "runtime_expected": {
          "type": "number"
        },
        "series": {
          "type": "object"
        },
        "status": {
          "enum": [
            "confirmed",
            "suggestion",
            "open"
          ],
          "type": "string"
        },
        "title": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        },
        "wikidata_id": {
          "type": "string"
        },
        "year": {
          "type": "integer"
        }
      },
      "required": [
        "title",
        "status",
        "evidence",
        "locked"
      ],
      "type": "object"
    },
    "title_id": {
      "type": "string"
    }
  },
  "required": [
    "title_id",
    "identity"
  ],
  "type": "object"
}
```

### `scan_source` (Scan source)

Re-reads a source (or a subfolder) and creates a scan job. Waits for the end and reports progress along the way (notifications/progress) if the client sends a progressToken. Sources: resource cinevia://sources.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "checksums": {
      "default": false,
      "description": "Recompute SHA-256 (slow)",
      "type": "boolean"
    },
    "path": {
      "description": "Only this subfolder, relative to the source",
      "type": "string"
    },
    "source_id": {
      "description": "e.g. qu-raid-zuhause or qu-lakeside",
      "type": "string"
    }
  },
  "required": [
    "source_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "job": {
      "properties": {
        "created_at": {
          "type": "string"
        },
        "editor": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "id": {
          "type": "string"
        },
        "kind": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "progress": {
          "type": "number"
        },
        "result_file_id": {
          "type": "string"
        },
        "source_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "waiting",
            "running",
            "done",
            "error",
            "canceled"
          ],
          "type": "string"
        },
        "target": {
          "type": "object"
        },
        "title_id": {
          "type": "string"
        }
      },
      "required": [
        "id",
        "kind",
        "status",
        "created_at"
      ],
      "type": "object"
    }
  },
  "required": [
    "job"
  ],
  "type": "object"
}
```

### `start_playback` (Start playback)

Starts a title on a device (e.g. "Living Room"); whatever plays there is replaced, so ask first if something else is running (list_devices). The Cinevia app must be open on the device and paired with this server. The server compares the variants with the device capabilities (original first, never transcoding) and sends the command; the app then plays the variant that suits it best, state.file_id names it. Error if the device is not connected or no variant fits; the result then says why and whether a conversion would help.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "audio_language": {
      "description": "Any form: de, ger, deu or de-DE; responses use ISO 639-2/B (ger)",
      "type": "string"
    },
    "device": {
      "description": "Device ID or name, e.g. \"Living Room\" (list: list_devices or resource cinevia://devices)",
      "type": "string"
    },
    "file_id": {
      "description": "Force a specific variant (check_title lists them), e.g. the Blu-ray instead of the 4K disc",
      "type": "string"
    },
    "position": {
      "description": "Seconds; omitted = saved position, 0 = from the start",
      "minimum": 0,
      "type": [
        "number",
        "null"
      ]
    },
    "subtitle_language": {
      "description": "Like audio_language",
      "type": "string"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-12",
      "type": "string"
    }
  },
  "required": [
    "title_id",
    "device"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "command_id": {
      "type": "string"
    },
    "device_id": {
      "type": "string"
    },
    "offer": {
      "description": "Best offer from capability matching (openapi.yaml, schema Offer)",
      "type": "object"
    },
    "state": {
      "properties": {
        "audio_track": {
          "type": "integer"
        },
        "duration": {
          "type": "number"
        },
        "file_id": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "position": {
          "type": "number"
        },
        "status": {
          "enum": [
            "empty",
            "loading",
            "playing",
            "paused",
            "finished",
            "error"
          ],
          "type": "string"
        },
        "subtitle_track": {
          "type": "integer"
        },
        "time": {
          "type": "string"
        },
        "title_id": {
          "type": "string"
        },
        "volume": {
          "type": "number"
        }
      },
      "required": [
        "status",
        "time"
      ],
      "type": "object"
    },
    "title": {
      "type": "string"
    }
  },
  "required": [
    "command_id",
    "device_id",
    "offer",
    "state"
  ],
  "type": "object"
}
```

### `control_playback` (Control playback)

Controls the current playback on a device: pause, next (= play on after a pause; NOT the next episode: for that, list_episodes and start_playback), stop, jump (position in s), relative (seconds, negative = back), chapters (number), audio_track (track), subtitles (track, null = off), volume (value 0..1). Track numbers: check_title, tech.audio and tech.subtitles of the variant that is playing (state.file_id).

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "chapters": {
      "minimum": 1,
      "type": "integer"
    },
    "command": {
      "enum": [
        "pause",
        "next",
        "stop",
        "jump",
        "relative",
        "chapters",
        "audio_track",
        "subtitles",
        "volume"
      ],
      "type": "string"
    },
    "device": {
      "description": "Device ID or name, e.g. \"Living Room\" (list: list_devices or resource cinevia://devices)",
      "type": "string"
    },
    "position": {
      "minimum": 0,
      "type": "number"
    },
    "seconds": {
      "type": "number"
    },
    "track": {
      "minimum": 0,
      "type": [
        "integer",
        "null"
      ]
    },
    "value": {
      "maximum": 1,
      "minimum": 0,
      "type": "number"
    }
  },
  "required": [
    "device",
    "command"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "command_id": {
      "type": "string"
    },
    "device_id": {
      "type": "string"
    },
    "state": {
      "properties": {
        "audio_track": {
          "type": "integer"
        },
        "duration": {
          "type": "number"
        },
        "file_id": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "position": {
          "type": "number"
        },
        "status": {
          "enum": [
            "empty",
            "loading",
            "playing",
            "paused",
            "finished",
            "error"
          ],
          "type": "string"
        },
        "subtitle_track": {
          "type": "integer"
        },
        "time": {
          "type": "string"
        },
        "title_id": {
          "type": "string"
        },
        "volume": {
          "type": "number"
        }
      },
      "required": [
        "status",
        "time"
      ],
      "type": "object"
    }
  },
  "required": [
    "command_id",
    "device_id",
    "state"
  ],
  "type": "object"
}
```

### `open_matches` (Open matches)

List of titles still to be checked (status open and/or suggestion), open first, within that mismatched evidence first. With a reason per title. Plus duplicates: titles that may be the same movie (same ID, different file name), for decide_duplicates.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "limit": {
      "default": 50,
      "maximum": 200,
      "minimum": 1,
      "type": "integer"
    },
    "status": {
      "default": [
        "open",
        "suggestion"
      ],
      "items": {
        "enum": [
          "open",
          "suggestion"
        ],
        "type": "string"
      },
      "type": "array"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "duplicates": {
      "items": {
        "properties": {
          "reason": {
            "type": "string"
          },
          "reason_code": {
            "type": "string"
          },
          "reason_values": {
            "type": "object"
          },
          "title": {
            "items": {
              "properties": {
                "available": {
                  "type": "boolean"
                },
                "available_reason": {
                  "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
                  "enum": [
                    "disc_image_missing",
                    "source_unreachable",
                    "being_copied"
                  ],
                  "type": "string"
                },
                "backdrop": {
                  "description": "Landscape image (path), for landscape cards",
                  "type": "string"
                },
                "conversion": {
                  "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
                  "enum": [
                    "possible",
                    "waiting",
                    "running",
                    "done"
                  ],
                  "type": "string"
                },
                "damaged": {
                  "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
                  "type": "boolean"
                },
                "formats": {
                  "description": "Formats of the reachable variants by resolution, best first",
                  "items": {
                    "enum": [
                      "uhd",
                      "bluray",
                      "hddvd",
                      "dvd"
                    ],
                    "type": "string"
                  },
                  "type": "array"
                },
                "genres": {
                  "items": {
                    "type": "string"
                  },
                  "type": "array"
                },
                "hdr": {
                  "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
                  "items": {
                    "type": "string"
                  },
                  "type": "array"
                },
                "id": {
                  "type": "string"
                },
                "kind": {
                  "enum": [
                    "movie",
                    "episode",
                    "extra"
                  ],
                  "type": "string"
                },
                "logo": {
                  "description": "Title logo (path, PNG with transparent background)",
                  "type": "string"
                },
                "match_reason": {
                  "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
                  "enum": [
                    "title",
                    "title_start",
                    "title_words",
                    "title_partial",
                    "original_title",
                    "series",
                    "cast",
                    "director",
                    "typo",
                    "content",
                    "year"
                  ],
                  "type": "string"
                },
                "original_title": {
                  "type": "string"
                },
                "poster": {
                  "type": "string"
                },
                "relevance": {
                  "type": "number"
                },
                "resolution": {
                  "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
                  "type": "string"
                },
                "runtime": {
                  "description": "Seconds, from the metadata",
                  "type": "number"
                },
                "runtime_expected": {
                  "type": "number"
                },
                "series": {
                  "type": "object"
                },
                "status": {
                  "enum": [
                    "confirmed",
                    "suggestion",
                    "open"
                  ],
                  "type": "string"
                },
                "title": {
                  "type": "string"
                },
                "tmdb_id": {
                  "type": "integer"
                },
                "watchlisted": {
                  "description": "On the account's watchlist",
                  "type": "boolean"
                },
                "year": {
                  "type": "integer"
                }
              },
              "required": [
                "id",
                "kind",
                "title",
                "status",
                "available"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "wikidata_id": {
            "type": "string"
          }
        },
        "required": [
          "title",
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "items": {
      "items": {
        "properties": {
          "mismatched_evidence": {
            "type": "integer"
          },
          "reason": {
            "type": "string"
          },
          "title": {
            "properties": {
              "available": {
                "type": "boolean"
              },
              "available_reason": {
                "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
                "enum": [
                  "disc_image_missing",
                  "source_unreachable",
                  "being_copied"
                ],
                "type": "string"
              },
              "backdrop": {
                "description": "Landscape image (path), for landscape cards",
                "type": "string"
              },
              "conversion": {
                "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
                "enum": [
                  "possible",
                  "waiting",
                  "running",
                  "done"
                ],
                "type": "string"
              },
              "damaged": {
                "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
                "type": "boolean"
              },
              "formats": {
                "description": "Formats of the reachable variants by resolution, best first",
                "items": {
                  "enum": [
                    "uhd",
                    "bluray",
                    "hddvd",
                    "dvd"
                  ],
                  "type": "string"
                },
                "type": "array"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "hdr": {
                "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "kind": {
                "enum": [
                  "movie",
                  "episode",
                  "extra"
                ],
                "type": "string"
              },
              "logo": {
                "description": "Title logo (path, PNG with transparent background)",
                "type": "string"
              },
              "match_reason": {
                "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
                "enum": [
                  "title",
                  "title_start",
                  "title_words",
                  "title_partial",
                  "original_title",
                  "series",
                  "cast",
                  "director",
                  "typo",
                  "content",
                  "year"
                ],
                "type": "string"
              },
              "original_title": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevance": {
                "type": "number"
              },
              "resolution": {
                "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
                "type": "string"
              },
              "runtime": {
                "description": "Seconds, from the metadata",
                "type": "number"
              },
              "runtime_expected": {
                "type": "number"
              },
              "series": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "confirmed",
                  "suggestion",
                  "open"
                ],
                "type": "string"
              },
              "title": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "watchlisted": {
                "description": "On the account's watchlist",
                "type": "boolean"
              },
              "year": {
                "type": "integer"
              }
            },
            "required": [
              "id",
              "kind",
              "title",
              "status",
              "available"
            ],
            "type": "object"
          }
        },
        "required": [
          "title",
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "per_status": {
      "properties": {
        "open": {
          "type": "integer"
        },
        "suggestion": {
          "type": "integer"
        }
      },
      "type": "object"
    },
    "total": {
      "type": "integer"
    }
  },
  "required": [
    "items",
    "total",
    "per_status"
  ],
  "type": "object"
}
```

### `create_job` (Create job)

Creates a background job: conversion (for the optional converter, e.g. MPEG-2 or VC-1 to HEVC/H.264, or UHD for narrow links; target optional), smooth (interpolated frames to target.frame_rate, e.g. 59.94, yields a second MP4 variant next to the original; parameter.mode highQuality|lowLatency, parameter.renew recomputes an existing variant), convert_audio (audio tracks target.tracks to target.audio eac3|aac in a separate MKA file), convert_video (DVD image with MPEG-2 to H.264 in MKV; parameter.crf 10 to 30, parameter.only_seconds for a sample), import (parameter.format bestand_csv|nfo|jellyfin, parameter.path), enrichment (fetch metadata again), checksum (SHA-256). Without file_id, smooth, convert_audio, convert_video and conversion take the original of the title. Scans via scan_source.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "file_id": {
      "type": "string"
    },
    "kind": {
      "enum": [
        "conversion",
        "smooth",
        "convert_audio",
        "convert_video",
        "import",
        "enrichment",
        "checksum"
      ],
      "type": "string"
    },
    "parameter": {
      "description": "Kind-specific",
      "type": "object"
    },
    "target": {
      "additionalProperties": false,
      "description": "For conversion, smooth (frame_rate required) and convert_audio (audio required)",
      "properties": {
        "audio": {
          "description": "Target audio codec; for convert_audio eac3 or aac",
          "enum": [
            "aac",
            "ac3",
            "eac3",
            "alac",
            "pcm"
          ],
          "type": "string"
        },
        "container": {
          "enum": [
            "mp4",
            "mkv",
            "hls"
          ],
          "type": "string"
        },
        "frame_rate": {
          "description": "Target frame rate for smooth, e.g. 59.94 or 50",
          "maximum": 120,
          "minimum": 1,
          "type": "number"
        },
        "max_bitrate": {
          "minimum": 500000,
          "type": "integer"
        },
        "tracks": {
          "description": "Audio tracks for convert_audio; all if omitted",
          "items": {
            "minimum": 1,
            "type": "integer"
          },
          "type": "array"
        },
        "video": {
          "enum": [
            "hevc",
            "h264",
            "av1"
          ],
          "type": "string"
        }
      },
      "type": "object"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "kind"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "job": {
      "properties": {
        "created_at": {
          "type": "string"
        },
        "editor": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "id": {
          "type": "string"
        },
        "kind": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "progress": {
          "type": "number"
        },
        "result_file_id": {
          "type": "string"
        },
        "source_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "waiting",
            "running",
            "done",
            "error",
            "canceled"
          ],
          "type": "string"
        },
        "target": {
          "type": "object"
        },
        "title_id": {
          "type": "string"
        }
      },
      "required": [
        "id",
        "kind",
        "status",
        "created_at"
      ],
      "type": "object"
    }
  },
  "required": [
    "job"
  ],
  "type": "object"
}
```

### `create_jobs` (Create jobs for several titles)

Like create_job, but one job per title of a list (title_ids) or per episode of a series (series_id: series.id of an episode from search_titles or id from GET /series, optionally only season), in play order. For DVD series: kind convert_video with series_id and season converts each episode (per DVD title) separately; episodes with conversion done or without a DVD variant are listed in rejected with a reason. Identical open jobs are not created twice. At most 500 titles.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "kind": {
      "enum": [
        "smooth",
        "convert_audio",
        "convert_video"
      ],
      "type": "string"
    },
    "parameter": {
      "description": "like create_job, the same for every title",
      "type": "object"
    },
    "season": {
      "description": "Only this season (with series_id)",
      "minimum": 0,
      "type": "integer"
    },
    "series_id": {
      "description": "id of the series (series.id of an episode), e.g. ser-1408; instead of title_ids",
      "type": "string"
    },
    "target": {
      "description": "like create_job",
      "type": "object"
    },
    "title_ids": {
      "items": {
        "description": "Title ID from search_titles, e.g. tit-12",
        "type": "string"
      },
      "maxItems": 500,
      "type": "array"
    }
  },
  "required": [
    "kind"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "created_at": {
            "type": "string"
          },
          "editor": {
            "type": "string"
          },
          "file_id": {
            "type": "string"
          },
          "id": {
            "type": "string"
          },
          "kind": {
            "type": "string"
          },
          "message": {
            "type": "string"
          },
          "parameter": {
            "type": "object"
          },
          "progress": {
            "type": "number"
          },
          "result_file_id": {
            "type": "string"
          },
          "source_id": {
            "type": "string"
          },
          "status": {
            "enum": [
              "waiting",
              "running",
              "done",
              "error",
              "canceled"
            ],
            "type": "string"
          },
          "target": {
            "type": "object"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "kind",
          "status",
          "created_at"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "new": {
      "type": "integer"
    },
    "rejected": {
      "items": {
        "properties": {
          "reason": {
            "type": "string"
          },
          "reason_code": {
            "type": "string"
          },
          "reason_values": {
            "type": "object"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "title_id",
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    }
  },
  "required": [
    "items",
    "new",
    "rejected"
  ],
  "type": "object"
}
```

### `get_settings` (Get converter settings)

When and how much the converter computes (like GET /settings): night window, queue order, how many convert_video at the same time and how many per day, plus the daily backup of the data folder; origin says per field whether the value comes from configuration.json, from the API or is the default. Requires the manage permission.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "backup_checked": {
      "description": "Read-only: dry run restoring the newest snapshot (snapshot, at, result ok or error, finding, finding_code); missing until one has run",
      "type": "object"
    },
    "backup_daily": {
      "description": "HH:MM: back up the data folder daily at this time (backup_keep snapshots); missing = off",
      "type": "string"
    },
    "backup_folder": {
      "description": "Folder of the backups (configuration.json or API); missing on older servers",
      "type": "string"
    },
    "backup_keep": {
      "description": "this many snapshots are kept (default 7); missing on older servers",
      "type": "integer"
    },
    "backup_restored": {
      "description": "Read-only: from which snapshot (snapshot, at, version; ISO 8601) the data folder was last restored; missing if never",
      "type": "object"
    },
    "companion_audio_automatic": {
      "description": "Companion audio queue: for each variant with only DTS/TrueHD in a language the server creates one E-AC-3 audio file after another (default off); missing on older servers",
      "type": "boolean"
    },
    "conversion_concurrent": {
      "description": "at most this many convert_video at the same time; missing = no limit",
      "type": "integer"
    },
    "conversion_night_window": {
      "description": "e.g. 23:00-06:30 (server local time); missing = any time",
      "type": "string"
    },
    "conversion_order": {
      "enum": [
        "continue_watching",
        "created"
      ],
      "type": "string"
    },
    "conversion_per_day": {
      "description": "at most this many convert_video start per day (with night window: per night); missing = no limit",
      "type": "integer"
    },
    "conversions_per_day": {
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: old name of conversion_per_day",
      "type": "integer"
    },
    "ingest": {
      "description": "Read-only: ingest status (running_since, step files/tech/completion, tech_done, tech_total, throttle stream/load/stream_and_load, last, last_seconds, last_tech)",
      "type": "object"
    },
    "last_backup": {
      "description": "Time and folder of the last daily backup since startup",
      "type": "string"
    },
    "next_backup": {
      "description": "Start of the next daily backup (ISO 8601); missing when off",
      "type": "string"
    },
    "night_window_open": {
      "type": "boolean"
    },
    "origin": {
      "description": "per field standard, configuration or api",
      "type": "object"
    },
    "still_approval": {
      "description": "Show stills from own files as backdrop only after approval (open_stills, approve_still); missing on older servers",
      "type": "boolean"
    },
    "subtitle_automatic": {
      "description": "Recognize subtitles automatically at night: in the night window the server creates recognize_subtitles for image-based tracks on its own (watch history, watchlist, then everything); missing on older servers",
      "type": "boolean"
    },
    "subtitle_per_day": {
      "description": "at most this many self-created recognize_subtitles per night; missing = no limit",
      "type": "integer"
    },
    "tmdb_key_set": {
      "description": "whether an own TMDB key is set (posters and second runtime from TMDB); set only in the web client or with PATCH /settings, not via MCP; missing on older servers",
      "type": "boolean"
    }
  },
  "required": [
    "conversion_order",
    "origin"
  ],
  "type": "object"
}
```

### `set_settings` (Change settings)

Changes the converter settings immediately and permanently (like PATCH /settings): missing fields stay, null switches off (no night window, no limit); reset true discards all values set via the API (then configuration.json applies). Running conversions finish. The own TMDB key (posters) cannot be set here, because it would end up in the conversation: the user enters it in the browser, https://<host>.local:8443/web/, Settings. Only change when the user wants it. Requires the manage permission.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "backup_daily": {
      "description": "HH:MM (local time), e.g. 03:30; null = no daily backup",
      "type": [
        "string",
        "null"
      ]
    },
    "backup_folder": {
      "description": "absolute path on a drive under /srv, /mnt, /media, /run/media or in the data folder; the server creates the last component and checks that it may write; null = folder from configuration.json",
      "type": [
        "string",
        "null"
      ]
    },
    "backup_keep": {
      "description": "this many snapshots are kept; null = number from configuration.json",
      "maximum": 90,
      "minimum": 3,
      "type": [
        "integer",
        "null"
      ]
    },
    "companion_audio_automatic": {
      "description": "Companion audio queue on or off (default off); only switch on when the user explicitly asks (computes for days, needs 200 GB free)",
      "type": "boolean"
    },
    "conversion_concurrent": {
      "description": "null = no limit",
      "maximum": 16,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "conversion_night_window": {
      "description": "HH:MM-HH:MM, e.g. 23:00-06:30; null = any time",
      "type": [
        "string",
        "null"
      ]
    },
    "conversion_order": {
      "enum": [
        "continue_watching",
        "created"
      ],
      "type": "string"
    },
    "conversion_per_day": {
      "description": "null = no limit",
      "maximum": 1000,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "conversions_per_day": {
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: old name of conversion_per_day",
      "maximum": 1000,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "reset": {
      "description": "Discard values from the API, before the other fields",
      "type": "boolean"
    },
    "still_approval": {
      "description": "Show stills only after approval on or off (default on); when off, the server shows them right away",
      "type": "boolean"
    },
    "subtitle_automatic": {
      "description": "Recognize subtitles automatically at night on or off",
      "type": "boolean"
    },
    "subtitle_per_day": {
      "description": "null = no limit per night",
      "maximum": 1000,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "backup_checked": {
      "description": "Read-only: dry run restoring the newest snapshot (snapshot, at, result ok or error, finding, finding_code); missing until one has run",
      "type": "object"
    },
    "backup_daily": {
      "description": "HH:MM: back up the data folder daily at this time (backup_keep snapshots); missing = off",
      "type": "string"
    },
    "backup_folder": {
      "description": "Folder of the backups (configuration.json or API); missing on older servers",
      "type": "string"
    },
    "backup_keep": {
      "description": "this many snapshots are kept (default 7); missing on older servers",
      "type": "integer"
    },
    "backup_restored": {
      "description": "Read-only: from which snapshot (snapshot, at, version; ISO 8601) the data folder was last restored; missing if never",
      "type": "object"
    },
    "companion_audio_automatic": {
      "description": "Companion audio queue: for each variant with only DTS/TrueHD in a language the server creates one E-AC-3 audio file after another (default off); missing on older servers",
      "type": "boolean"
    },
    "conversion_concurrent": {
      "description": "at most this many convert_video at the same time; missing = no limit",
      "type": "integer"
    },
    "conversion_night_window": {
      "description": "e.g. 23:00-06:30 (server local time); missing = any time",
      "type": "string"
    },
    "conversion_order": {
      "enum": [
        "continue_watching",
        "created"
      ],
      "type": "string"
    },
    "conversion_per_day": {
      "description": "at most this many convert_video start per day (with night window: per night); missing = no limit",
      "type": "integer"
    },
    "conversions_per_day": {
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: old name of conversion_per_day",
      "type": "integer"
    },
    "ingest": {
      "description": "Read-only: ingest status (running_since, step files/tech/completion, tech_done, tech_total, throttle stream/load/stream_and_load, last, last_seconds, last_tech)",
      "type": "object"
    },
    "last_backup": {
      "description": "Time and folder of the last daily backup since startup",
      "type": "string"
    },
    "next_backup": {
      "description": "Start of the next daily backup (ISO 8601); missing when off",
      "type": "string"
    },
    "night_window_open": {
      "type": "boolean"
    },
    "origin": {
      "description": "per field standard, configuration or api",
      "type": "object"
    },
    "still_approval": {
      "description": "Show stills from own files as backdrop only after approval (open_stills, approve_still); missing on older servers",
      "type": "boolean"
    },
    "subtitle_automatic": {
      "description": "Recognize subtitles automatically at night: in the night window the server creates recognize_subtitles for image-based tracks on its own (watch history, watchlist, then everything); missing on older servers",
      "type": "boolean"
    },
    "subtitle_per_day": {
      "description": "at most this many self-created recognize_subtitles per night; missing = no limit",
      "type": "integer"
    },
    "tmdb_key_set": {
      "description": "whether an own TMDB key is set (posters and second runtime from TMDB); set only in the web client or with PATCH /settings, not via MCP; missing on older servers",
      "type": "boolean"
    }
  },
  "required": [
    "conversion_order",
    "origin"
  ],
  "type": "object"
}
```

### `enqueue_dvds` (Enqueue all DVDs for conversion)

Creates convert_video for all DVD titles with conversion possible (like POST /jobs/enqueue): movies first (started ones, then by year, newer first), then series season by season in play order; at most cap titles per call (default 100, at most 500), a season is never split. With probe true it only counts and shows the order. The converter picks up the jobs only in the night window (night_window in the response). remaining says how many DVD titles are still left afterwards (next call). With thumbnails true it also creates a thumbnail job for each DVD title without a poster (one frame at 10 % of the runtime as poster fallback; no cap and no night window, takes seconds).

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "cap": {
      "description": "At most this many titles (default 100)",
      "maximum": 500,
      "minimum": 1,
      "type": "integer"
    },
    "parameter": {
      "description": "like create_job for convert_video (crf, preset), the same for every title",
      "type": "object"
    },
    "probe": {
      "description": "Only count and show the order, create nothing",
      "type": "boolean"
    },
    "thumbnails": {
      "description": "Also thumbnail for all DVD titles without a poster",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "duration": {
      "description": "Sum of the runtimes in seconds",
      "type": "number"
    },
    "episodes": {
      "type": "integer"
    },
    "message": {
      "type": "string"
    },
    "message_code": {
      "type": "string"
    },
    "message_values": {
      "type": "object"
    },
    "movies": {
      "type": "integer"
    },
    "new": {
      "type": "integer"
    },
    "night_window": {
      "type": "string"
    },
    "night_window_open": {
      "type": "boolean"
    },
    "possible": {
      "type": "integer"
    },
    "probe": {
      "type": "boolean"
    },
    "rejected": {
      "items": {
        "properties": {
          "reason": {
            "type": "string"
          },
          "reason_code": {
            "type": "string"
          },
          "reason_values": {
            "type": "object"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "title_id",
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "remaining": {
      "type": "integer"
    },
    "skipped": {
      "description": "Why DVD images are not included (already_converted, skipped_disc_image_missing, skipped_same_file ...)",
      "items": {
        "properties": {
          "episodes": {
            "type": "integer"
          },
          "path": {
            "type": "string"
          },
          "reason": {
            "type": "string"
          },
          "reason_code": {
            "type": "string"
          },
          "reason_values": {
            "type": "object"
          },
          "source_id": {
            "type": "string"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "thumbnails": {
      "description": "With thumbnails: newly created thumbnail jobs (with probe: possible ones)",
      "type": "integer"
    },
    "title": {
      "items": {
        "properties": {
          "duration": {
            "type": "number"
          },
          "episode": {
            "type": "integer"
          },
          "job_id": {
            "type": "string"
          },
          "season": {
            "type": "integer"
          },
          "series_id": {
            "type": "string"
          },
          "space": {
            "type": "integer"
          },
          "title": {
            "type": "string"
          },
          "title_id": {
            "type": "string"
          },
          "year": {
            "type": "integer"
          }
        },
        "required": [
          "title_id",
          "title"
        ],
        "type": "object"
      },
      "type": "array"
    }
  },
  "required": [
    "probe",
    "possible",
    "new",
    "remaining",
    "movies",
    "episodes",
    "duration",
    "title",
    "rejected",
    "message"
  ],
  "type": "object"
}
```

### `jobs_overview` (Converter queue)

How far along the converter's jobs are (like GET /jobs/overview): count per status, when the next convert_video starts (next_start) and why not right away (waiting_on: night_window, concurrent, daily_limit), since when one has been running (running_since) and when it will be done (next_done), remaining time and expected end of the queue (eta), used and free space, which converters report in (converter, with missing: [ffmpeg] if one lacks the tool) and how many variants have companion audio (companion_audio: with of affected, queue on/off, paused). For questions like 'how much longer will the Pi compute' or 'why is nothing being converted'. Individual jobs: resource cinevia://jobs.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "companion_audio": {
      "properties": {
        "affected": {
          "description": "Variants that need companion audio (including with)",
          "type": "integer"
        },
        "automatic": {
          "type": "boolean"
        },
        "error": {
          "type": "integer"
        },
        "invalid": {
          "type": "integer"
        },
        "paused": {
          "enum": [
            "off",
            "space",
            "playback"
          ],
          "type": "string"
        },
        "running": {
          "type": "integer"
        },
        "waiting": {
          "type": "integer"
        },
        "with": {
          "description": "Variants with a valid audio file",
          "type": "integer"
        }
      },
      "required": [
        "with",
        "affected",
        "invalid",
        "waiting",
        "running",
        "error",
        "automatic"
      ],
      "type": "object"
    },
    "concurrent": {
      "type": "integer"
    },
    "converter": {
      "description": "Converters of the last 15 minutes; missing[] names missing tools (ffmpeg)",
      "items": {
        "properties": {
          "converter": {
            "type": "object"
          },
          "kinds": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "last": {
            "type": "string"
          },
          "missing": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "name": {
            "type": "string"
          }
        },
        "required": [
          "name",
          "last",
          "kinds"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "count": {
      "description": "per status, all kinds",
      "type": "object"
    },
    "eta": {
      "type": "string"
    },
    "free": {
      "items": {
        "properties": {
          "free": {
            "type": "integer"
          },
          "source_id": {
            "type": "string"
          }
        },
        "required": [
          "source_id",
          "free"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "measured": {
      "type": "integer"
    },
    "message": {
      "type": "string"
    },
    "message_code": {
      "type": "string"
    },
    "message_values": {
      "type": "object"
    },
    "movie_seconds": {
      "type": "number"
    },
    "next_done": {
      "type": "string"
    },
    "next_start": {
      "type": "string"
    },
    "night_window": {
      "type": "string"
    },
    "night_window_open": {
      "type": "boolean"
    },
    "per_day": {
      "type": "integer"
    },
    "remaining_time": {
      "description": "Compute time of the queue in seconds",
      "type": "number"
    },
    "running_since": {
      "type": "string"
    },
    "space_estimated": {
      "type": "integer"
    },
    "speed": {
      "description": "Seconds of movie per second of compute time",
      "type": "number"
    },
    "started_today": {
      "type": "integer"
    },
    "used": {
      "type": "integer"
    },
    "used_video": {
      "type": "integer"
    },
    "video": {
      "description": "only convert_video, per status",
      "type": "object"
    },
    "waiting_on": {
      "enum": [
        "night_window",
        "concurrent",
        "daily_limit"
      ],
      "type": "string"
    }
  },
  "required": [
    "count",
    "video",
    "started_today",
    "movie_seconds",
    "measured",
    "used",
    "used_video",
    "free",
    "message"
  ],
  "type": "object"
}
```

### `cancel_job` (Cancel job)

Cancels a waiting or running job (like DELETE /jobs/{id}); a running converter stops at its next report, its intermediate state is discarded. Canceling a finished job is an error. Only at the user's request; retry afterwards with retry_job.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "job_id": {
      "description": "Job, e.g. job-12 (resource cinevia://jobs)",
      "type": "string"
    }
  },
  "required": [
    "job_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "job": {
      "properties": {
        "created_at": {
          "type": "string"
        },
        "editor": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "id": {
          "type": "string"
        },
        "kind": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "progress": {
          "type": "number"
        },
        "result_file_id": {
          "type": "string"
        },
        "source_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "waiting",
            "running",
            "done",
            "error",
            "canceled"
          ],
          "type": "string"
        },
        "target": {
          "type": "object"
        },
        "title_id": {
          "type": "string"
        }
      },
      "required": [
        "id",
        "kind",
        "status",
        "created_at"
      ],
      "type": "object"
    }
  },
  "required": [
    "job"
  ],
  "type": "object"
}
```

### `retry_job` (Retry job)

Recreates a job with error or canceled (like POST /jobs/{id}/retry), with the same kind, file, target and parameters; convert_video reads the DVD title again. If an identical job is already open, that one is returned (new false). Waiting or done jobs cannot be retried.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "job_id": {
      "description": "Job, e.g. job-12 (resource cinevia://jobs)",
      "type": "string"
    }
  },
  "required": [
    "job_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "job": {
      "properties": {
        "created_at": {
          "type": "string"
        },
        "editor": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "id": {
          "type": "string"
        },
        "kind": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "progress": {
          "type": "number"
        },
        "result_file_id": {
          "type": "string"
        },
        "source_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "waiting",
            "running",
            "done",
            "error",
            "canceled"
          ],
          "type": "string"
        },
        "target": {
          "type": "object"
        },
        "title_id": {
          "type": "string"
        }
      },
      "required": [
        "id",
        "kind",
        "status",
        "created_at"
      ],
      "type": "object"
    },
    "new": {
      "type": "boolean"
    }
  },
  "required": [
    "job",
    "new"
  ],
  "type": "object"
}
```

### `list_source_content` (Files of a source)

Files of a source as they are on the storage medium (like GET /sources/{id}/content), sorted by path: size, media kind, assigned variants (file_ids), sidecar state (sidecar: present, missing, orphaned for a sidecar without its file) and available_reason. For setup and troubleshooting ('why is this file missing from the catalog', 'which sidecars are orphaned'). Filters path (subfolder), media_kind, sidecar; pages with after. Permission manage.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "after": {
      "description": "Next page: the value of next from the previous response (like after in REST)",
      "type": "string"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "media_kind": {
      "items": {
        "enum": [
          "video",
          "disc_image",
          "audio",
          "subtitles",
          "other"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "path": {
      "description": "Only this subfolder, relative to the source",
      "type": "string"
    },
    "sidecar": {
      "enum": [
        "present",
        "missing",
        "orphaned"
      ],
      "type": "string"
    },
    "source_id": {
      "description": "Source, e.g. qu-media (GET /sources)",
      "type": "string"
    }
  },
  "required": [
    "source_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "available_reason": {
            "enum": [
              "disc_image_missing",
              "source_unreachable",
              "being_copied"
            ],
            "type": "string"
          },
          "changed_at": {
            "type": "string"
          },
          "file_ids": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "media_kind": {
            "type": "string"
          },
          "path": {
            "type": "string"
          },
          "sidecar": {
            "enum": [
              "present",
              "missing",
              "orphaned"
            ],
            "type": "string"
          },
          "size": {
            "type": "integer"
          }
        },
        "required": [
          "path",
          "size",
          "changed_at",
          "media_kind"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "next": {
      "type": "string"
    }
  },
  "required": [
    "items"
  ],
  "type": "object"
}
```

### `get_source_findings` (Findings of a source)

Orphaned sidecars of a source as findings (like GET /sources/{id}/findings): per case the expected path of the missing file, reason (disc_image_missing: titles are still in the catalog; sidecar_orphaned: only the sidecar), the titles, a candidate (file with the same name or same size in one of the sources, matches: name_and_size, name, size) and a suggestion (move, recompute, keep, sidecar_orphan) with suggestion_text. Information only, changes nothing; cleaning up is done with clean_up_source. Permission manage.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "source_id": {
      "description": "Source, e.g. qu-media (GET /sources)",
      "type": "string"
    }
  },
  "required": [
    "source_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "disc_image_missing": {
      "type": "integer"
    },
    "findings": {
      "items": {
        "properties": {
          "candidate": {
            "properties": {
              "file_ids": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "matches": {
                "enum": [
                  "name_and_size",
                  "name",
                  "size"
                ],
                "type": "string"
              },
              "path": {
                "type": "string"
              },
              "size": {
                "type": "integer"
              },
              "source_id": {
                "type": "string"
              }
            },
            "required": [
              "source_id",
              "path",
              "size",
              "matches"
            ],
            "type": "object"
          },
          "candidates": {
            "type": "integer"
          },
          "kind": {
            "type": "string"
          },
          "missing_since": {
            "type": "string"
          },
          "path": {
            "type": "string"
          },
          "reason": {
            "enum": [
              "disc_image_missing",
              "sidecar_orphaned"
            ],
            "type": "string"
          },
          "size": {
            "type": "integer"
          },
          "suggestion": {
            "enum": [
              "move",
              "recompute",
              "keep",
              "sidecar_orphan"
            ],
            "type": "string"
          },
          "suggestion_code": {
            "type": "string"
          },
          "suggestion_text": {
            "type": "string"
          },
          "suggestion_values": {
            "type": "object"
          },
          "title": {
            "items": {
              "properties": {
                "attached": {
                  "items": {
                    "type": "string"
                  },
                  "type": "array"
                },
                "id": {
                  "type": "string"
                },
                "in_catalog": {
                  "type": "boolean"
                },
                "series": {
                  "type": "object"
                },
                "title": {
                  "type": "string"
                },
                "year": {
                  "type": "integer"
                }
              },
              "required": [
                "id",
                "title",
                "in_catalog"
              ],
              "type": "object"
            },
            "type": "array"
          }
        },
        "required": [
          "path",
          "reason",
          "title",
          "candidates",
          "suggestion",
          "suggestion_text"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "read_at": {
      "type": "string"
    },
    "sidecar_orphaned": {
      "type": "integer"
    },
    "source_id": {
      "type": "string"
    },
    "suggestions": {
      "additionalProperties": {
        "type": "integer"
      },
      "type": "object"
    },
    "titles_in_catalog": {
      "type": "integer"
    },
    "with_candidate": {
      "type": "integer"
    }
  },
  "required": [
    "source_id",
    "read_at",
    "disc_image_missing",
    "sidecar_orphaned",
    "titles_in_catalog",
    "with_candidate",
    "suggestions",
    "findings"
  ],
  "type": "object"
}
```

### `open_stills` (Open stills)

Stills from own files that nobody has looked at yet (like GET /stills): per title the image address (image, fetchable with the token), dimensions and the position in the runtime. As long as a still is unchecked, the server does not show it as a backdrop (setting still_approval, default on; approval_needed). With all, the approved ones too. Approve with approve_still, discard with discard_still; both only after the user has viewed it. Permission manage.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "all": {
      "description": "also approved stills (default only unchecked ones)",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "approval_needed": {
      "type": "boolean"
    },
    "items": {
      "items": {
        "properties": {
          "approval": {
            "enum": [
              "unchecked",
              "approved"
            ],
            "type": "string"
          },
          "checked_at": {
            "type": "string"
          },
          "created_at": {
            "type": "string"
          },
          "discarded": {
            "type": "integer"
          },
          "height": {
            "type": "integer"
          },
          "image": {
            "description": "Path to the image (permission manage), also before approval",
            "type": "string"
          },
          "job_id": {
            "type": "string"
          },
          "second": {
            "type": "number"
          },
          "title": {
            "type": "string"
          },
          "title_id": {
            "type": "string"
          },
          "width": {
            "type": "integer"
          },
          "year": {
            "type": "integer"
          }
        },
        "required": [
          "title_id",
          "title",
          "image",
          "approval",
          "created_at",
          "discarded"
        ],
        "type": "object"
      },
      "type": "array"
    }
  },
  "required": [
    "items",
    "approval_needed"
  ],
  "type": "object"
}
```

### `approve_still` (Approve still)

Approves the still of a title (like POST /stills/{title_id}/approve): afterwards the server shows it as a backdrop. Only when the user has seen the image and wants it; the image can show any scene of the movie. Permission manage.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "title_id": {
      "description": "Title, e.g. tit-12 (open_stills)",
      "type": "string"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "approval": {
      "enum": [
        "unchecked",
        "approved"
      ],
      "type": "string"
    },
    "checked_at": {
      "type": "string"
    },
    "created_at": {
      "type": "string"
    },
    "discarded": {
      "type": "integer"
    },
    "height": {
      "type": "integer"
    },
    "image": {
      "description": "Path to the image (permission manage), also before approval",
      "type": "string"
    },
    "job_id": {
      "type": "string"
    },
    "second": {
      "type": "number"
    },
    "title": {
      "type": "string"
    },
    "title_id": {
      "type": "string"
    },
    "width": {
      "type": "integer"
    },
    "year": {
      "type": "integer"
    }
  },
  "required": [
    "title_id",
    "title",
    "image",
    "approval",
    "created_at",
    "discarded"
  ],
  "type": "object"
}
```

### `discard_still` (Discard still)

Discards the still of a title (like POST /stills/{title_id}/discard): the image is deleted, the position remembered, and a new backdrop_image job avoids all discarded positions (job). If no other position is left, job is missing and reason says why. Only at the user's request. Permission manage.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "title_id": {
      "description": "Title, e.g. tit-12 (open_stills)",
      "type": "string"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "discarded_seconds": {
      "items": {
        "type": "number"
      },
      "type": "array"
    },
    "job": {
      "properties": {
        "created_at": {
          "type": "string"
        },
        "editor": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "id": {
          "type": "string"
        },
        "kind": {
          "type": "string"
        },
        "message": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "progress": {
          "type": "number"
        },
        "result_file_id": {
          "type": "string"
        },
        "source_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "waiting",
            "running",
            "done",
            "error",
            "canceled"
          ],
          "type": "string"
        },
        "target": {
          "type": "object"
        },
        "title_id": {
          "type": "string"
        }
      },
      "required": [
        "id",
        "kind",
        "status",
        "created_at"
      ],
      "type": "object"
    },
    "reason": {
      "type": "string"
    },
    "title_id": {
      "type": "string"
    }
  },
  "required": [
    "title_id",
    "discarded_seconds"
  ],
  "type": "object"
}
```

### `check_update` (Check for server update)

State of the self-update (like GET /update): running version, channel, whether a newer version is available, and how the last run ended (state, reason). With now true the server reads the release list immediately (otherwise daily in the night window). Nothing is installed. Requires the manage permission.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "now": {
      "description": "Read the release list now",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "available": {
      "description": "newer version: version, date, hint",
      "type": [
        "object",
        "null"
      ]
    },
    "channel": {
      "description": "Address of the release list; null = off",
      "type": [
        "string",
        "null"
      ]
    },
    "detail": {
      "type": "string"
    },
    "hint": {
      "type": "string"
    },
    "last_checked": {
      "type": [
        "string",
        "null"
      ]
    },
    "mode": {
      "enum": [
        "automatic",
        "self",
        "manual"
      ],
      "type": "string"
    },
    "percent": {
      "type": "integer"
    },
    "reason": {
      "description": "why it failed (channel_unreachable, checksum_wrong, signature_wrong ...)",
      "type": "string"
    },
    "restart_at": {
      "description": "Step announcement: from then on the server installs and restarts",
      "type": "string"
    },
    "restart_needed": {
      "type": "boolean"
    },
    "state": {
      "enum": [
        "none",
        "available",
        "running",
        "done",
        "failed"
      ],
      "type": "string"
    },
    "step": {
      "type": "string"
    },
    "version": {
      "description": "running version",
      "type": "string"
    },
    "waiting_until": {
      "description": "Step wait: the server waits at most this long for the streams to end",
      "type": "string"
    }
  },
  "required": [
    "version",
    "state",
    "mode"
  ],
  "type": "object"
}
```

### `install_update` (Install new server version)

Downloads the available version, checks SHA-256 and signature and installs it (like POST /update/install); the server restarts in the process. If a stream is running, it waits up to ten minutes for it to end (step wait, waiting_until) and otherwise does not install (reason stream_running); only with despite_stream is playback briefly interrupted, and the restart is announced to the viewers beforehand. Responds immediately with state running; check_update shows the outcome. Only when the user explicitly wants it, and name the version with check_update first. Requires the manage permission.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "despite_stream": {
      "description": "do not wait for running streams to end; the restart is announced to the viewers 30 seconds beforehand. Only when the user explicitly wants that",
      "type": "boolean"
    },
    "version": {
      "description": "expected version from check_update (available.version)",
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "available": {
      "description": "newer version: version, date, hint",
      "type": [
        "object",
        "null"
      ]
    },
    "channel": {
      "description": "Address of the release list; null = off",
      "type": [
        "string",
        "null"
      ]
    },
    "detail": {
      "type": "string"
    },
    "hint": {
      "type": "string"
    },
    "last_checked": {
      "type": [
        "string",
        "null"
      ]
    },
    "mode": {
      "enum": [
        "automatic",
        "self",
        "manual"
      ],
      "type": "string"
    },
    "percent": {
      "type": "integer"
    },
    "reason": {
      "description": "why it failed (channel_unreachable, checksum_wrong, signature_wrong ...)",
      "type": "string"
    },
    "restart_at": {
      "description": "Step announcement: from then on the server installs and restarts",
      "type": "string"
    },
    "restart_needed": {
      "type": "boolean"
    },
    "state": {
      "enum": [
        "none",
        "available",
        "running",
        "done",
        "failed"
      ],
      "type": "string"
    },
    "step": {
      "type": "string"
    },
    "version": {
      "description": "running version",
      "type": "string"
    },
    "waiting_until": {
      "description": "Step wait: the server waits at most this long for the streams to end",
      "type": "string"
    }
  },
  "required": [
    "version",
    "state",
    "mode"
  ],
  "type": "object"
}
```

### `clean_up_source` (Clean up orphaned sidecars of a source)

Sidecars whose file was moved or deleted (like POST /sources/{id}/cleanup): moves them to the source's .orphaned folder (nothing is deleted) and removes their titles from the catalog. Titles with progress or a watchlist entry attached stay with their sidecar (remains). If the file comes back later, the server restores the sidecar from .orphaned. First show with probe true what would happen; without probe only when the user wants it. GET /sources/{id} (orphaned_sidecars) shows which sidecars are orphaned. With kept true it also gives up the files of folders that are empty or whose disk is not mounted (kept_folders of the source), including progress and watchlist: only when the user confirms that these films were really deleted and no disk is missing.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "kept": {
      "description": "Also remove the titles of empty or not mounted folders (kept_folders); default false",
      "type": "boolean"
    },
    "probe": {
      "description": "Only count, move nothing",
      "type": "boolean"
    },
    "source_id": {
      "description": "Source, e.g. qu-media (GET /sources)",
      "type": "string"
    }
  },
  "required": [
    "source_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "error": {
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "message": {
      "type": "string"
    },
    "message_code": {
      "type": "string"
    },
    "message_values": {
      "type": "object"
    },
    "moved": {
      "description": "Paths of the missing files",
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "probe": {
      "type": "boolean"
    },
    "remains": {
      "items": {
        "properties": {
          "path": {
            "type": "string"
          },
          "reason": {
            "type": "string"
          },
          "reason_code": {
            "type": "string"
          },
          "reason_values": {
            "type": "object"
          },
          "title_ids": {
            "items": {
              "type": "string"
            },
            "type": "array"
          }
        },
        "required": [
          "path",
          "title_ids",
          "reason"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "source_id": {
      "type": "string"
    },
    "target": {
      "type": "string"
    },
    "title_removed": {
      "items": {
        "type": "string"
      },
      "type": "array"
    }
  },
  "required": [
    "probe",
    "source_id",
    "target",
    "moved",
    "title_removed",
    "remains",
    "message"
  ],
  "type": "object"
}
```

### `get_check_reports` (Read check reports)

Check reports of a title, newest first: how a variant was played on a device model with an app version (result passed|deviations|not_checked, deviations with feature, nominal, actual). Disc menus are never checked (menus always not_checked). Optionally filter by model or file_id.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "file_id": {
      "description": "Only this variant",
      "type": "string"
    },
    "model": {
      "description": "Only this device model, e.g. \"Apple TV 4K (3rd generation)\"",
      "type": "string"
    },
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "title_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "last_check": {
      "properties": {
        "checked_at": {
          "type": "string"
        },
        "file_id": {
          "type": "string"
        },
        "model": {
          "type": "string"
        },
        "report_id": {
          "type": "string"
        },
        "result": {
          "enum": [
            "passed",
            "deviations",
            "not_checked"
          ],
          "type": "string"
        }
      },
      "type": [
        "object",
        "null"
      ]
    },
    "reports": {
      "items": {
        "properties": {
          "check_plan": {
            "type": [
              "string",
              "null"
            ]
          },
          "checked_at": {
            "type": "string"
          },
          "deviations": {
            "items": {
              "properties": {
                "actual": {},
                "feature": {
                  "type": "string"
                },
                "message": {
                  "type": [
                    "string",
                    "null"
                  ]
                },
                "nominal": {},
                "playlist": {
                  "type": [
                    "string",
                    "null"
                  ]
                },
                "severity": {
                  "enum": [
                    "must",
                    "should"
                  ],
                  "type": "string"
                },
                "time": {
                  "type": [
                    "number",
                    "null"
                  ]
                },
                "track": {
                  "type": [
                    "integer",
                    "null"
                  ]
                }
              },
              "required": [
                "feature",
                "nominal",
                "actual"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "device": {
            "properties": {
              "device_id": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "kind": {
                "type": "string"
              },
              "model": {
                "type": "string"
              },
              "output": {
                "type": [
                  "string",
                  "null"
                ]
              }
            },
            "required": [
              "model"
            ],
            "type": "object"
          },
          "file_id": {
            "type": "string"
          },
          "id": {
            "type": "string"
          },
          "levels": {
            "items": {
              "enum": [
                "inner",
                "reference_comparison",
                "reference_disc",
                "outer"
              ],
              "type": "string"
            },
            "type": "array"
          },
          "menus": {
            "enum": [
              "not_checked"
            ],
            "type": "string"
          },
          "not_checked": {
            "items": {
              "properties": {
                "feature": {
                  "type": "string"
                },
                "reason": {
                  "type": "string"
                }
              },
              "required": [
                "feature",
                "reason"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "playlists": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "result": {
            "enum": [
              "passed",
              "deviations",
              "not_checked"
            ],
            "type": "string"
          },
          "software": {
            "properties": {
              "engine": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "name": {
                "type": "string"
              },
              "system": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "version": {
                "type": "string"
              }
            },
            "required": [
              "name",
              "version"
            ],
            "type": "object"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "file_id",
          "checked_at",
          "device",
          "software",
          "levels",
          "result",
          "deviations",
          "menus"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "title_id": {
      "type": "string"
    }
  },
  "required": [
    "title_id",
    "reports"
  ],
  "type": "object"
}
```

### `list_genres` (List genres)

Genre families in the catalog (drama, science fiction, crime ..., from the genres in the metadata, Wikidata P136) with the number of their titles, most frequent first, other last; per family the Wikidata genres it contains. The id or name of a family or the Q-ID of a genre works for search_titles with genre. Empty as long as no metadata has been fetched.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "language": {
      "default": "de",
      "description": "Language of the texts (genres, description)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "count": {
            "type": "integer"
          },
          "genres": {
            "items": {
              "properties": {
                "count": {
                  "type": "integer"
                },
                "id": {
                  "type": "string"
                },
                "name": {
                  "type": "string"
                }
              },
              "required": [
                "id",
                "name",
                "count"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "name": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "name",
          "count"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "language": {
      "type": "string"
    }
  },
  "required": [
    "items",
    "language"
  ],
  "type": "object"
}
```

### `list_series` (List series)

Series from the episodes in the catalog, with seasons, number of episodes, watched episodes and the next episode to continue watching.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "after": {
      "description": "Next page: the value of next from the previous response (like after in REST)",
      "type": "string"
    },
    "from": {
      "default": 0,
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: index of the first item. New: after",
      "minimum": 0,
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "available": {
            "type": "boolean"
          },
          "backdrop": {
            "type": "string"
          },
          "episodes": {
            "type": "integer"
          },
          "first_episode": {
            "properties": {
              "available": {
                "type": "boolean"
              },
              "available_reason": {
                "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
                "enum": [
                  "disc_image_missing",
                  "source_unreachable",
                  "being_copied"
                ],
                "type": "string"
              },
              "backdrop": {
                "description": "Landscape image (path), for landscape cards",
                "type": "string"
              },
              "conversion": {
                "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
                "enum": [
                  "possible",
                  "waiting",
                  "running",
                  "done"
                ],
                "type": "string"
              },
              "damaged": {
                "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
                "type": "boolean"
              },
              "formats": {
                "description": "Formats of the reachable variants by resolution, best first",
                "items": {
                  "enum": [
                    "uhd",
                    "bluray",
                    "hddvd",
                    "dvd"
                  ],
                  "type": "string"
                },
                "type": "array"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "hdr": {
                "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "kind": {
                "enum": [
                  "movie",
                  "episode",
                  "extra"
                ],
                "type": "string"
              },
              "logo": {
                "description": "Title logo (path, PNG with transparent background)",
                "type": "string"
              },
              "match_reason": {
                "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
                "enum": [
                  "title",
                  "title_start",
                  "title_words",
                  "title_partial",
                  "original_title",
                  "series",
                  "cast",
                  "director",
                  "typo",
                  "content",
                  "year"
                ],
                "type": "string"
              },
              "original_title": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevance": {
                "type": "number"
              },
              "resolution": {
                "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
                "type": "string"
              },
              "runtime": {
                "description": "Seconds, from the metadata",
                "type": "number"
              },
              "runtime_expected": {
                "type": "number"
              },
              "series": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "confirmed",
                  "suggestion",
                  "open"
                ],
                "type": "string"
              },
              "title": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "watchlisted": {
                "description": "On the account's watchlist",
                "type": "boolean"
              },
              "year": {
                "type": "integer"
              }
            },
            "required": [
              "id",
              "kind",
              "title",
              "status",
              "available"
            ],
            "type": "object"
          },
          "id": {
            "type": "string"
          },
          "logo": {
            "type": "string"
          },
          "next_episode": {
            "properties": {
              "available": {
                "type": "boolean"
              },
              "available_reason": {
                "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
                "enum": [
                  "disc_image_missing",
                  "source_unreachable",
                  "being_copied"
                ],
                "type": "string"
              },
              "backdrop": {
                "description": "Landscape image (path), for landscape cards",
                "type": "string"
              },
              "conversion": {
                "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
                "enum": [
                  "possible",
                  "waiting",
                  "running",
                  "done"
                ],
                "type": "string"
              },
              "damaged": {
                "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
                "type": "boolean"
              },
              "formats": {
                "description": "Formats of the reachable variants by resolution, best first",
                "items": {
                  "enum": [
                    "uhd",
                    "bluray",
                    "hddvd",
                    "dvd"
                  ],
                  "type": "string"
                },
                "type": "array"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "hdr": {
                "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "kind": {
                "enum": [
                  "movie",
                  "episode",
                  "extra"
                ],
                "type": "string"
              },
              "logo": {
                "description": "Title logo (path, PNG with transparent background)",
                "type": "string"
              },
              "match_reason": {
                "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
                "enum": [
                  "title",
                  "title_start",
                  "title_words",
                  "title_partial",
                  "original_title",
                  "series",
                  "cast",
                  "director",
                  "typo",
                  "content",
                  "year"
                ],
                "type": "string"
              },
              "original_title": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevance": {
                "type": "number"
              },
              "resolution": {
                "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
                "type": "string"
              },
              "runtime": {
                "description": "Seconds, from the metadata",
                "type": "number"
              },
              "runtime_expected": {
                "type": "number"
              },
              "series": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "confirmed",
                  "suggestion",
                  "open"
                ],
                "type": "string"
              },
              "title": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "watchlisted": {
                "description": "On the account's watchlist",
                "type": "boolean"
              },
              "year": {
                "type": "integer"
              }
            },
            "required": [
              "id",
              "kind",
              "title",
              "status",
              "available"
            ],
            "type": "object"
          },
          "poster": {
            "type": "string"
          },
          "seasons": {
            "items": {
              "properties": {
                "episodes": {
                  "type": "integer"
                },
                "number": {
                  "type": "integer"
                }
              },
              "required": [
                "number",
                "episodes"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "title": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "watched": {
            "type": "integer"
          },
          "wikidata_id": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "title",
          "seasons",
          "episodes"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "next": {
      "type": "string"
    },
    "total": {
      "type": "integer"
    }
  },
  "required": [
    "items"
  ],
  "type": "object"
}
```

### `list_episodes` (Episodes of a series)

Episodes of a series in order (season, episode), optionally only one season. The IDs work for check_title and start_playback.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "after": {
      "description": "Next page: the value of next from the previous response (like after in REST)",
      "type": "string"
    },
    "from": {
      "default": 0,
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: index of the first item. New: after",
      "minimum": 0,
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "season": {
      "minimum": 0,
      "type": "integer"
    },
    "series_id": {
      "description": "Series ID from list_series, e.g. ser-1399",
      "type": "string"
    }
  },
  "required": [
    "series_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "available": {
            "type": "boolean"
          },
          "available_reason": {
            "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
            "enum": [
              "disc_image_missing",
              "source_unreachable",
              "being_copied"
            ],
            "type": "string"
          },
          "backdrop": {
            "description": "Landscape image (path), for landscape cards",
            "type": "string"
          },
          "conversion": {
            "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
            "enum": [
              "possible",
              "waiting",
              "running",
              "done"
            ],
            "type": "string"
          },
          "damaged": {
            "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
            "type": "boolean"
          },
          "formats": {
            "description": "Formats of the reachable variants by resolution, best first",
            "items": {
              "enum": [
                "uhd",
                "bluray",
                "hddvd",
                "dvd"
              ],
              "type": "string"
            },
            "type": "array"
          },
          "genres": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "hdr": {
            "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "kind": {
            "enum": [
              "movie",
              "episode",
              "extra"
            ],
            "type": "string"
          },
          "logo": {
            "description": "Title logo (path, PNG with transparent background)",
            "type": "string"
          },
          "match_reason": {
            "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
            "enum": [
              "title",
              "title_start",
              "title_words",
              "title_partial",
              "original_title",
              "series",
              "cast",
              "director",
              "typo",
              "content",
              "year"
            ],
            "type": "string"
          },
          "original_title": {
            "type": "string"
          },
          "poster": {
            "type": "string"
          },
          "relevance": {
            "type": "number"
          },
          "resolution": {
            "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
            "type": "string"
          },
          "runtime": {
            "description": "Seconds, from the metadata",
            "type": "number"
          },
          "runtime_expected": {
            "type": "number"
          },
          "series": {
            "type": "object"
          },
          "status": {
            "enum": [
              "confirmed",
              "suggestion",
              "open"
            ],
            "type": "string"
          },
          "title": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "watchlisted": {
            "description": "On the account's watchlist",
            "type": "boolean"
          },
          "year": {
            "type": "integer"
          }
        },
        "required": [
          "id",
          "kind",
          "title",
          "status",
          "available"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "next": {
      "type": "string"
    },
    "total": {
      "type": "integer"
    }
  },
  "required": [
    "items",
    "total"
  ],
  "type": "object"
}
```

### `get_offset` (Get offset)

Audio and subtitle offset of a variant in milliseconds (positive: later). Never set: both 0.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "file_id": {
      "description": "Variant ID from check_title (title.variants[].id), e.g. dat-3",
      "type": "string"
    }
  },
  "required": [
    "file_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "audio_ms": {
      "type": "integer"
    },
    "changed_at": {
      "type": "string"
    },
    "device_id": {
      "type": "string"
    },
    "file_id": {
      "type": "string"
    },
    "subtitle_ms": {
      "type": "integer"
    }
  },
  "required": [
    "file_id",
    "audio_ms",
    "subtitle_ms"
  ],
  "type": "object"
}
```

### `set_offset` (Set offset)

Sets the audio and/or subtitle offset of a variant (milliseconds, -5000 to 5000, positive: later). Applies to all devices; values not given stay unchanged.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "audio_ms": {
      "maximum": 5000,
      "minimum": -5000,
      "type": "integer"
    },
    "file_id": {
      "description": "Variant ID from check_title (title.variants[].id), e.g. dat-3",
      "type": "string"
    },
    "subtitle_ms": {
      "maximum": 5000,
      "minimum": -5000,
      "type": "integer"
    }
  },
  "required": [
    "file_id"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "audio_ms": {
      "type": "integer"
    },
    "changed_at": {
      "type": "string"
    },
    "device_id": {
      "type": "string"
    },
    "file_id": {
      "type": "string"
    },
    "subtitle_ms": {
      "type": "integer"
    }
  },
  "required": [
    "file_id",
    "audio_ms",
    "subtitle_ms"
  ],
  "type": "object"
}
```

### `decide_duplicates` (Decide duplicate movies)

Decides on titles that may be the same movie (open_matches, duplicates): consolidate makes one title with all variants, separated marks them as different movies. Only after asking the user.

Hints: modifying.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "decision": {
      "enum": [
        "consolidate",
        "separated"
      ],
      "type": "string"
    },
    "title_ids": {
      "description": "Title IDs of the group",
      "items": {
        "type": "string"
      },
      "minItems": 2,
      "type": "array"
    }
  },
  "required": [
    "title_ids",
    "decision"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "decision": {
      "enum": [
        "consolidate",
        "separated"
      ],
      "type": "string"
    },
    "remains": {
      "type": "string"
    },
    "removed": {
      "items": {
        "type": "string"
      },
      "type": "array"
    }
  },
  "required": [
    "decision"
  ],
  "type": "object"
}
```

### `get_watchlist` (Get watchlist)

Titles on the watchlist of the active profile (the profile of the device or token the model is connected with), most recently added first, with short form. Each profile has its own watchlist.

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "after": {
      "description": "Next page: the value of next from the previous response (like after in REST)",
      "type": "string"
    },
    "from": {
      "default": 0,
      "deprecated": true,
      "description": "Deprecated, removed with protocol 1.0.0: index of the first item. New: after",
      "minimum": 0,
      "type": "integer"
    },
    "language": {
      "default": "de",
      "description": "Language of the texts (genres, description)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    }
  },
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "items": {
      "items": {
        "properties": {
          "added_at": {
            "type": "string"
          },
          "list": {
            "type": "string"
          },
          "title": {
            "properties": {
              "available": {
                "type": "boolean"
              },
              "available_reason": {
                "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)",
                "enum": [
                  "disc_image_missing",
                  "source_unreachable",
                  "being_copied"
                ],
                "type": "string"
              },
              "backdrop": {
                "description": "Landscape image (path), for landscape cards",
                "type": "string"
              },
              "conversion": {
                "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)",
                "enum": [
                  "possible",
                  "waiting",
                  "running",
                  "done"
                ],
                "type": "string"
              },
              "damaged": {
                "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise",
                "type": "boolean"
              },
              "formats": {
                "description": "Formats of the reachable variants by resolution, best first",
                "items": {
                  "enum": [
                    "uhd",
                    "bluray",
                    "hddvd",
                    "dvd"
                  ],
                  "type": "string"
                },
                "type": "array"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "hdr": {
                "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)",
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "kind": {
                "enum": [
                  "movie",
                  "episode",
                  "extra"
                ],
                "type": "string"
              },
              "logo": {
                "description": "Title logo (path, PNG with transparent background)",
                "type": "string"
              },
              "match_reason": {
                "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)",
                "enum": [
                  "title",
                  "title_start",
                  "title_words",
                  "title_partial",
                  "original_title",
                  "series",
                  "cast",
                  "director",
                  "typo",
                  "content",
                  "year"
                ],
                "type": "string"
              },
              "original_title": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevance": {
                "type": "number"
              },
              "resolution": {
                "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p",
                "type": "string"
              },
              "runtime": {
                "description": "Seconds, from the metadata",
                "type": "number"
              },
              "runtime_expected": {
                "type": "number"
              },
              "series": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "confirmed",
                  "suggestion",
                  "open"
                ],
                "type": "string"
              },
              "title": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "watchlisted": {
                "description": "On the account's watchlist",
                "type": "boolean"
              },
              "year": {
                "type": "integer"
              }
            },
            "required": [
              "id",
              "kind",
              "title",
              "status",
              "available"
            ],
            "type": "object"
          },
          "title_id": {
            "type": "string"
          }
        },
        "required": [
          "title_id",
          "list",
          "added_at"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "next": {
      "type": "string"
    }
  },
  "required": [
    "items"
  ],
  "type": "object"
}
```

### `set_watchlist` (Set watchlist)

Puts a title on the watchlist of the active profile (watchlisted true) or takes it off (false). Idempotent.

Hints: idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {
    "title_id": {
      "description": "Title ID from search_titles, e.g. tit-12",
      "type": "string"
    },
    "watchlisted": {
      "type": "boolean"
    }
  },
  "required": [
    "title_id",
    "watchlisted"
  ],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "added_at": {
      "type": "string"
    },
    "title_id": {
      "type": "string"
    },
    "watchlisted": {
      "type": "boolean"
    }
  },
  "required": [
    "title_id",
    "watchlisted"
  ],
  "type": "object"
}
```

### `list_profiles` (List profiles)

Profiles of the server (name, color, symbol, age rating, whether a PIN is set) and the active profile of this connection. Watchlist, progress and offset apply per profile; titles above the age rating of the active profile are missing from the lists. Only the human can switch, in the app (PIN).

Hints: read-only, idempotent.
Input:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Output (`structuredContent`):

```json
{
  "properties": {
    "active": {
      "description": "Profile ID of this connection",
      "type": "string"
    },
    "items": {
      "items": {
        "properties": {
          "changed_at": {
            "type": "string"
          },
          "color": {
            "type": "string"
          },
          "created_at": {
            "type": "string"
          },
          "fsk": {
            "type": "integer"
          },
          "id": {
            "type": "string"
          },
          "name": {
            "type": "string"
          },
          "pin_set": {
            "type": "boolean"
          },
          "show_without_fsk": {
            "type": "boolean"
          },
          "standard": {
            "type": "boolean"
          },
          "symbol": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "name",
          "pin_set",
          "standard",
          "created_at"
        ],
        "type": "object"
      },
      "type": "array"
    }
  },
  "required": [
    "items",
    "active"
  ],
  "type": "object"
}
```

## 6. Example: a call on the wire

### 6.1 Revision 2026-07-28

```http
POST /mcp HTTP/1.1
Content-Type: application/json
Accept: application/json, text/event-stream
Authorization: Bearer mh1_...
MCP-Protocol-Version: 2026-07-28
Mcp-Method: tools/call
Mcp-Name: set_match

{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"set_match","arguments":{"title_id":"tit-0001","tmdb_id":38541},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"claude-code","version":"2.1.319"}}}}
```

```json
{"id":5,"jsonrpc":"2.0","result":{"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"cinevia","title":"Cinevia (example catalog)","version":"0.1.0"}},"content":[{"text":"Title tit-0001 (The Divide) is confirmed and locked (web interface, 2026-11-08T14:12:00Z). To change it, send unlock: true.","type":"text"}],"isError":true,"resultType":"complete"}}
```

With `progressToken` in `_meta` (here `scan_source`), the server responds with SSE, without
event IDs:

```text
HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-cache
X-Accel-Buffering: no

event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Reading Backup/BD_0031.img","progress":0,"progressToken":"p1","total":2}}

event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"done","progress":2,"progressToken":"p1","total":2}}

event: message
data: {"id":6,"jsonrpc":"2.0","result":{"_meta":{...},"content":[{"text":"Scan job-0001: 2 files checked, 0 new, 0 changed, 0 removed.","type":"text"}, ...],"isError":false,"resultType":"complete","structuredContent":{"job":{...}}}}
```

### 6.2 Revisions with session

```http
POST /mcp HTTP/1.1
Content-Type: application/json
Accept: application/json, text/event-stream
Authorization: Bearer mh1_...
Mcp-Session-Id: 40153b60ae693f926ada3eb61f9a5886
MCP-Protocol-Version: 2025-11-25

{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"set_match","arguments":{"title_id":"tit-0001","tmdb_id":38541}}}
```

```json
{"jsonrpc":"2.0","id":5,"result":{"isError":true,"content":[{"type":"text","text":"Title tit-0001 (The Divide) is confirmed and locked (web interface, 2026-11-08T14:12:00Z). To change it, send unlock: true."}]}}
```

With `progressToken` (here `scan_source`), the server responds with SSE:

```text
id: 1
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Reading Backup/BD_0031.img","progress":0,"progressToken":"p1","total":2}}

id: 2
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Reading Backup/UHD_0007.img","progress":1,"progressToken":"p1","total":2}}

id: 3
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"done","progress":2,"progressToken":"p1","total":2}}

id: 4
event: message
data: {"id":3,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"Scan job-0001: 2 files checked, 0 new, 0 changed, 0 removed."}, ...],"isError":false,"structuredContent":{"job":{...}}}}
```

### 6.3 Result with an image

A tool that returns an image (here a screenshot of the app, shortened to 1x1 pixels) delivers it as
separate content instead of Base64 inside the text; clients such as Claude Code show it to the model
as an image. Same in both eras:

```json
{"jsonrpc":"2.0","id":8,"result":{"content":[{"type":"text","text":"1x1 pixels"},{"type":"image","data":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","mimeType":"image/png"},{"type":"text","text":"{\n  \"height\" : 1,\n  \"width\" : 1\n}"}],"isError":false,"structuredContent":{"height":1,"width":1}}}
```

In the core (`CineviaMCP`):

```swift
ToolResult(structure: ["width": 1, "height": 1], text: "1x1 pixels",
           images: [ToolImage(data: png, mimeType: "image/png")])
```

If the image is already Base64: `ToolImage(base64: text, mimeType: "image/png")` (invalid
Base64 yields `nil`). Test: `CineviaMCP/Tests/CineviaMCPTests/ImageTests.swift`.
