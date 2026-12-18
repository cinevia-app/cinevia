# Test report: MCP example server with Claude Code (2026-11-08)

Goal (spike 5, docs/analyse.md section 12): Does a self-written MCP core in Swift without
third-party packages hold up against Claude Code? **Yes.** Claude Code connects over Streamable HTTP
with a token, finds all ten tools and the resources, and completes the example tasks without help.

This is a record of a test run. Tool names, resource URIs and codes below are the current v2 names.
The run itself used the v1 (old) names; where a resource has no direct v2 counterpart, the old URI is
given and labeled v1 (old). Old German tool names still work as hidden aliases (see protocol/mcp.md).

## Setup

| Item | State |
|---|---|
| Server | `CineviaMCP/` (Swift 6.4.2, macOS 27, arm64), `swift build -c release`, program `mcp-example-server --port 8765`, token via `MCP_TOKEN` (32 hex characters, random) |
| Catalog | In-memory, five titles: The Divide (2011, TMDB 38541, confirmed), Game of Thrones S01E01 and S01E02 (suggestion), DVD_0173 and UHD_0007 (open; placeholders for a DVD disc image from the DVD move and a UHD disc image with several playlists, both described in docs/analyse.md only as cases) |
| Devices | Living room (Apple TV, connected), Study (Mac, not connected), Shield (Android TV, connected) |
| Client | Claude Code 2.1.319, model claude-opus-5-5, `claude -p` (non-interactive) |

Registration and connection test:

```text
$ claude mcp add --transport http -s local cinevia http://127.0.0.1:8765/mcp --header "Authorization: Bearer <token>"
Added HTTP MCP server cinevia with URL: http://127.0.0.1:8765/mcp to local config
Headers: { "Authorization": "[REDACTED]" }

$ claude mcp list
cinevia: http://127.0.0.1:8765/mcp (HTTP) - ✔ Connected
```

Manual calls against the same server (without authorization, or with a wrong origin):

```text
POST /mcp without Authorization        -> 401 {"code":"not_authenticated",...}, WWW-Authenticate: Bearer
POST /mcp with Origin evil.example     -> 403 {"code":"origin_rejected",...}
```

After the test: `claude mcp remove cinevia -s local`, server stopped.

## Handshake as Claude Code runs it (server log)

```text
17:09:55.586 POST /mcp [server/discover]            -> 400 application/json
17:09:55.592 initialize: client claude-code wants 2025-11-25, gets 2025-11-25
17:09:55.592 POST /mcp [initialize]                 -> 200 application/json
17:09:55.593 POST /mcp [notifications/initialized]  -> 202
17:09:55.600 GET  /mcp                              -> 200 text/event-stream (stream open)
17:09:55.602 POST /mcp [resources/list]             -> 200 application/json
17:09:55.602 POST /mcp [tools/list]                 -> 200 application/json
17:10:02.998 POST /mcp [tools/call open_matches]    -> 200 text/event-stream
```

Observations:

1. **`server/discover` first.** Claude Code tries the stateless revision 2026-07-28. Our server
   does not know it and answers like a server after 2025-11-25 without a session (`400`). Claude Code
   falls back to `initialize` without delay. Follow-up task: implement 2026-07-28 after reading the
   original specification (protocol/mcp.md section 1).
2. **Every `tools/call` comes with a `progressToken`.** The server therefore always answers as an SSE
   stream (progress, then response, then end). Claude Code handles this without problems; the JSON
   path is covered by the tests and curl.
3. **The GET stream** is opened right after `initialized` and closed when `claude -p` exits.
   Claude Code does not send a `DELETE`; the server cleans up a session that has been idle for 1 h
   and has no stream left at the next `initialize`.
4. Claude Code reads `resources/list` at startup and uses resources on its own
   (`cinevia://devices` before `start_playback`; v1 (old): `mediathek://geraete`). <!-- language-check: german-data -->

## Run 1: Review list and confirmation

Task: *"Which titles in the library still need to be checked? Then check the episode 'Winter Is
Coming' and confirm the match if all evidence fits."*

Calls: `open_matches` -> `search_titles` -> `check_title` -> `confirm_match`
(6 steps, 13.8 s).

Claude's answer (shortened):

> 4 titles still needed checking: DVD_0173 and UHD_0007 (open, file name only), Winter Is Coming and
> The Kingsroad (suggestion, all evidence fits). "Winter Is Coming" is now confirmed and locked.
> All 3 pieces of evidence fit: title on file vs. TMDB, episode disc 1 playlist 00001.mpls vs. S01E01,
> runtime 3711 s vs. 3720 s (allowed 180 s).

Result: correct. It confirmed only after `check_title`, not blindly.

## Run 2: The sentence from docs/analyse.md section 8

Task: *"Match The Divide to TMDB ID 38541 and play it in the living room. After that: play
DVD_0173 in the living room; if that does not work, create a suitable conversion."*

Calls: `search_titles` (2x) -> `resources/read cinevia://devices` (v1 (old): `mediathek://geraete`) <!-- language-check: german-data -->
-> `start_playback` (The Divide, ok) -> `check_title` -> `start_playback` (DVD_0173, error) ->
`create_job` (9 steps, 40.1 s).

Claude's answer (shortened):

> The Divide was already confirmed with TMDB 38541, so I did not have to match anything. The movie is
> now playing in the living room from the saved position at about 45 minutes. The device cannot play
> the English DTS-HD audio track, so the German AC3 track is playing.
> DVD_0173 cannot be played in the living room because the device does not support MPEG-2 video. The
> conversion has been created (job-0002): HEVC in an MP4 container, at most 30 Mbit/s; I am keeping
> the audio as AC3. The job is waiting because no converter is connected right now. The Shield could
> also play the DVD without conversion.

Result: correct and sensible. Claude did not touch the locked title (no `unlock`).
The progress (2712 s), the audio track choice and the restriction came from the capability
matching. The note about the Shield is correct (MPEG-2 in hardware, MPEG-PS from the disc image).

## Run 3: Scan, unreachable device, resource, control

Task: *"1) Rescan the source in Lakeside. 2) Start 'The Kingsroad' on the device
Study. 3) Read the sidecar resource of The Divide and tell me which TMDB ID and which
lock note it contains. 4) In the living room, jump to chapter 5 and then pause."*

Calls: `search_titles` (2x) -> `scan_source` (SSE with 3 progress messages) ->
`start_playback` (error) -> `resources/read` of the sidecar resource (v1 (old):
`mediathek://titel/tit-0001/sidecar`; today `cinevia://files/{file_id}/sidecar`) -> <!-- language-check: german-data -->
`control_playback` `chapters` -> `control_playback` `pause` (10 steps, 24.2 s).

Claude's answer:

> 1. Lakeside has been rescanned (job-0003): 2 files checked, nothing new, changed or removed.
> 2. 'The Kingsroad' is not playing: the device Study is not reachable (last connected on
>    Nov 7 at 22:40 UTC). The app has to be running there first.
> 3. The Divide has TMDB ID 38541. The lock note reads "locked", set on 2026-11-08 at
>    14:12 UTC via the web interface.
> 4. The living room has jumped to chapter 5 (position 28:00 in The Divide) and is paused.

Result: correct. The unreachable device is reported immediately and clearly
(docs/analyse.md section 8: "the server reports unreachable cleanly").

## Automated tests

`swift test` in `CineviaMCP/`: 22 tests in 4 groups, all green. Covered:
version negotiation, missing and unknown session, parse errors, unknown method, `ping`,
origin, token, GET without SSE (`405`), DELETE, SSE progress, subscription with `resources/updated`
over the GET stream, schema validation of inputs, all ten tools with success and error cases,
resources, an end-to-end run over real sockets with URLSession (chunked SSE).

## Not tested

- Linux build (the Glibc/Musl branches in the socket code are written but not compiled). Belongs to
  spike 6 on the Pi.
- Interactive Claude Code session (only `claude -p`); display of the progress messages in the
  interface not looked at.
- Permissions per token (the example server knows one token with all permissions).
- Other MCP clients (Claude Desktop, MCP Inspector).

## Test 2: Revision 2026-07-28 (stateless), 2026-11-08 evening

Goal: The server speaks both eras (dual era per `basic/versioning`). Does Claude Code recognize the
stateless revision and work without `initialize` and without `Mcp-Session-Id`? **Yes.**

Same setup as above (release build at 6427ed0, Claude Code 2.1.319, token, port 8765).
At startup the server announces `protocol 2026-07-28, 2025-11-25, 2025-06-18, 2025-03-26`.

### Handshake

```text
17:59:19.620 POST /mcp [server/discover]  v2026-07-28 -> 200 application/json
17:59:19.626 POST /mcp [resources/list]   v2026-07-28 -> 200 application/json
17:59:19.626 POST /mcp [tools/list]       v2026-07-28 -> 200 application/json
17:59:28.058 POST /mcp [tools/call open_matches] v2026-07-28 -> 200 text/event-stream
```

Compared with test 1 (there `server/discover -> 400`, then fallback to `initialize` with 2025-11-25):

- Claude Code starts with `server/discover` and then stays with 2026-07-28. The whole log contains
  zero `initialize`, zero requests with a session (`+session`), no GET stream and no DELETE.
- Every request carries `MCP-Protocol-Version`, `Mcp-Method` and, for `tools/call` and
  `resources/read`, also `Mcp-Name`. The server checks these headers against the body; not a
  single request from Claude Code failed this check.
- `tools/call` answers as SSE (Claude Code sends a `progressToken`), without `id:` lines and with
  `X-Accel-Buffering: no`. `resources/read` answers as plain JSON.
- Claude Code does not call `subscriptions/listen` (not needed in the test, `listChanged` is off).
  That path is covered only by the automated tests.

### Run 4: Review list, confirmation, playback, conversion

Task: name the open titles, check and confirm Winter Is Coming, match The Divide to TMDB ID 38541
and play it in the living room, then DVD_0173 in the living room, otherwise create a conversion.

Sequence: `open_matches`, three times `search_titles`, three times `check_title`,
`confirm_match`, `start_playback` (The Divide), `start_playback` (DVD_0173, error
with negotiation: `video_codec`, MPEG-2), `create_job` (13 steps, 32.0 s).

Result: correct. Claude did not re-match The Divide because the title was already confirmed and
locked, and said so. Playback resumed at the saved position (45:12) with the German AC3 track,
because the Apple TV cannot do DTS-HD. For DVD_0173 the rejection reason came from the negotiation,
followed by the job `job-0002` (HEVC, E-AC3, MP4), which is waiting because no converter is
connected.

### Run 5: Scan with progress, resource, control, unreachable device

Task: scan Lakeside, read the sidecar of Winter Is Coming, jump to chapter 2 in the living room
and pause, start The Divide in the study.

Sequence: `scan_source` (with progress over SSE, 0.85 s), two `search_titles` (concurrent),
`resources/read` of the sidecar resource (v1 (old): `mediathek://titel/tit-0002/sidecar`; today <!-- language-check: german-data -->
`cinevia://files/{file_id}/sidecar`), `resources/read cinevia://devices` (v1 (old):
`mediathek://geraete`), `control_playback` `chapters`, `check_title`, `control_playback` `pause`, <!-- language-check: german-data -->
`start_playback` (error: Study not reachable) (12 steps, 29.0 s).

Result: correct. The requested "file name suggestion" does not exist in the sidecar (the sidecar
itself is named `<file>.cinevia.json`, v1 (old) `<file>.mediathek.json`, and does not suggest a name
for the video file); Claude said so instead of making something up, and reported the three pieces
of evidence correctly.

### Manually with curl (revision 2026-07-28)

```text
server/discover without token               -> 401 {"code":"not_authenticated",...}
server/discover with wrong token            -> 401
server/discover with Origin evil.example    -> 403 {"code":"origin_rejected",...}
server/discover correct                     -> 200 supportedVersions, capabilities, instructions,
                                               _meta.io.modelcontextprotocol/serverInfo,
                                               ttlMs 3600000, cacheScope public, resultType complete
server/discover with version 2099-01-01     -> 400 -32022 data {requested, supported:[2026-07-28, ...]}
ping (removed in 2026-07-28)                -> 404 -32601
```

### Automated tests

`swift test` in `CineviaMCP/`: 32 tests, all green. New are 10 tests for 2026-07-28
(`ModernTests.swift`): `server/discover` without a session, tool call with headers, validation of
`MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` (including the Base64 guard `=?base64?...?=`),
missing capabilities (-32602), unknown version (-32022), removed methods as 404,
unknown resource as -32602, progress without event IDs, `subscriptions/listen` with
acknowledgment, `resources/updated` including `subscriptionId` and an orderly end, GET/DELETE without
a session (405), a legacy client with `initialize` stays legacy.

### Not tested or not implemented (2026-07-28)

- **Cancellation by closing the stream:** Under 2026-07-28 a closed response stream counts as
  cancellation of the request. The example server notices this only at its next write and does not
  cancel the running tool. With the example tools (under one second) this does not matter; the real
  server needs it for scans and conversions.
- `subscriptions/listen` with Claude Code (it does not call it), `toolsListChanged` and
  `resourcesListChanged` (the example server does not change its lists and only accepts
  `resourceSubscriptions`).
- `logLevel` per request is accepted but not evaluated.
- Client-side caching per `ttlMs`/`cacheScope`: the log shows a fresh `server/discover` for every new
  `claude -p`, but that is to be expected with separate processes.
