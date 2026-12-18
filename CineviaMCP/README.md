# CineviaMCP

MCP server core in Swift without third-party packages (Foundation and `../CineviaProtocol`): JSON-RPC 2.0 over Streamable HTTP,
origin check, bearer token, `tools/list`, `tools/call`, `resources/list|read|templates/list`.
Two eras side by side:

- **2026-07-28** (preferred, stateless): `server/discover`, `_meta` and headers
  (`MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name`) per request, `resultType`, `ttlMs`/`cacheScope`,
  `subscriptions/listen`, SSE without event IDs.
- **2025-11-25, 2025-06-18, 2025-03-26** (fallback): `initialize`, sessions, GET stream, DELETE,
  `resources/subscribe`, `ping`, `logging/setLevel`.
Description of the tools: `../protocol/mcp.md`, test log: `../protocol/mcp-test.md`.

| Target | Content |
|---|---|
| `CineviaMCP` | Protocol core, transport-independent: `StreamableHTTPTransport.process(HTTPRequest) -> HTTPResponse`. The server plugs this into SwiftNIO. |
| `SocketHTTP` | small HTTP/1.1 server on POSIX sockets (thread per connection), only for the example and tests |
| `ExampleCatalog` | in-memory catalog with six titles and the ten tools; inputs and outputs are the types from `CineviaProtocol` (`ToolData`) |
| REST layer (`REST.swift` in `ExampleCatalog`) | REST layer under `/api/v2`. Level A: server, pairing (creates a device), search, titles, files, negotiation, range stream with synthetic bytes, event stream. Level B: devices, commands via the event stream only to the target device, state, `Last-Event-ID` with replay (10 min) or `stream.gap`, filter `types`; a device is `connected` as long as its token keeps the stream open. Level C: identity with `ETag`/`If-Match` (412, 409 locked), review list. Plus `DELETE /tokens/{token_id}`. `../check` runs against it |
| `mcp-example-server` | executable |

```bash
swift test
swift build -c release
MCP_TOKEN=$(openssl rand -hex 16) .build/release/mcp-example-server --port 8765
claude mcp add --transport http -s local cinevia http://127.0.0.1:8765/mcp \
  --header "Authorization: Bearer $MCP_TOKEN"
.build/release/mcp-example-server --tools   # tools/list as JSON
```

Demo catalog instead of the example data (`Sources/ExampleCatalog/Demo.swift`), e.g. for demonstrations and
store screenshots of a client: `--demo <folder>` reads `<folder>/catalog.json` (titles, series, progress) and serves
posters from `<folder>/poster/<title-id>.png` at `GET /titles/{title_id}/images/poster`. The variants borrow bytes,
tech info and chapters from the test media, so `--demo` also needs `--test-media` (`check/test-media.sh`): <!-- language-check: german-data (path) -->

```bash
.build/release/mcp-example-server --token demo --test-media ../check/test-media --demo /path/to/demo  # language-check: german-data (path)
```

Matching in the demo: `candidates` per title and `same` (groups of identical movies with `reason`) in `catalog.json`
show up in `GET /review` (`candidates`, `duplicates`); `POST /review/duplicates` consolidates (the first
title remains and gets the variants) or keeps them separate (the group goes away), 409 `not_compatible` for
titles without a group or episodes. `pairing_permissions` sets the permissions of newly paired devices (demo: with `maintain`,
so that a client can demonstrate matching). Everything in memory only.

Backdrops in the demo: `<folder>/backdrop/<title-id>.png` (landscape, `scripts/demo-backdrop.py` creates them
from the poster); `images.backdrop` is set only for titles that have the file. The title carries the attribution
in `catalog.json` as `"backdrop_attribution": {"source": "commons", "page": "…", "license": "…"}` (like
`image_attribution` of a candidate); it shows up as `images.backdrop_attribution`, only next to `images.backdrop`
(server session 66, test `CandidateImageTests.backdropAttribution`).

Hints on evidence and unreadable files in the demo (server session 68): an evidence item in `catalog.json` takes, as in the
protocol, `value` and `comparison_value` as text or number, `comparison_source`, `tolerance` and `hint_code` with
`hint_values`; the example server sets `hint` (text) from the message catalog template, as the server does.
`"not_readable": 3` at the top of `catalog.json` shows up as `unreadable` of the demo source in `GET /sources` (only the
number; the titles still play). Test `CandidateImageTests.hintAndUnreadable`.

```json
{"not_readable": 3, "title": [{"id": "tit-2006", "title": "…", "medium": "…", "runtime": 6000, "evidence": [
  {"field": "runtime", "source": "file", "value": 6600, "comparison_source": "wikidata", "comparison_value": 6000,
   "tolerance": 180, "matches": null, "hint_code": "runtime_other_variant", "hint_values": {"minutes": 10, "percent": 10}}]}]}
```

Poster from the candidate image in the demo (server session 61, as on the server since session 60): a title without
`poster/<title-id>.png`, with `"wikidata_id"` or `"tmdb_id"` and status `suggestion` or `confirmed`, shows at
`GET /titles/{title_id}/images/poster` the image of the candidate with the same identifier (`candidates/<candidate>.png`, identifier
as in the path: Wikidata ID or `tmdb-<id>`). `images.poster_origin` and `poster_origin` of the title list are then
`candidate`, with `poster/<title-id>.png` `lookup`. The candidate carries the image attribution (`images.poster_attribution`) in
`catalog.json`:

```json
{"id": "tit-2001", "title": "…", "medium": "h264-1080p23976-sdr", "status": "suggestion", "wikidata_id": "Q9000001",
 "candidates": [{"wikidata_id": "Q9000001", "title": "…", "year": 2021, "points": 0.86,
   "image_attribution": {"source": "commons", "page": "https://commons.wikimedia.org/wiki/File:Example.png",
                         "license": "CC BY-SA 4.0", "license_url": "https://creativecommons.org/licenses/by-sa/4.0", "author": "…"}}]}
```

Image from the film in the demo (server session 64, finding 19 of the app): `<folder>/thumbnail/<title-id>.png` (landscape,
e.g. a copy of `backdrop/<title-id>.png`) stands in for the poster of a title without `poster/<title-id>.png`, ahead of
the candidate image and regardless of the status. `images.poster_origin` and `poster_origin` of the title list are then
`thumbnail`, `images.poster_attribution` is `{"source": "converter"}`, as on the server after a `thumbnail`
job. Plus `"poster_reason": "image_photo"` (or `image_unrelated`, `image_unchecked`) on the title in
`catalog.json`: shows up as `images.poster_reason` as long as the title has no poster (on the server since session 64, when
the candidate's image is a photo and not a poster). Test `CandidateImageTests.thumbnailAndPosterReason`.

Open titles, candidates with a different identifier and candidates without an image file get no poster (404 `no_image`), as
on the server. Test `CandidateImageTests.posterFromTheCandidateImage`.

Candidates of the review list (`candidates` per title in `catalog.json`, with `year`, `source`, `points`, `reasons` as on the
server): image from `<folder>/candidates/<candidate>.png` (`candidate` = Wikidata ID, otherwise `tmdb-<id>`) at
`GET /titles/{title_id}/candidates/{candidate}/image`; `image` is set only on candidates that have the file (or when
`catalog.json` names it). Unknown candidate `404 candidate_unknown`, without image `404 no_image`.

Recognizing subtitles (`recognize_subtitles`, as on the server): `--converter-demo` starts a simulated converter
that claims every new job, reports progress in five steps and stores the result as a WebVTT track from 10001 on
(`<name>.<language>.ocr.vtt`, `GET /files/{file_id}/subtitles`). `--converter-without-tesseract` instead reports
`missing: ["tesseract"]` in `GET /jobs/overview`, and the job waits. Without either switch it waits as
before. In the demo catalog a title with `"bitmapSubtitle": [{"track": 3, "format": "pgs", "language": "ger"}]`
gets a bitmap track that can be recognized (the MKV test media have none).

Errors and the review list carry the same codes as the server (`detail_code`/`detail_values`, `reason_code`,
`message_code`), so that clients translate the same texts against the example server.

New for all runs: `GET /progress` (continue watching, most recently changed first), `limit` up to 500 as in
`protocol/openapi.yaml` (previously 100 for `/titles` and `/review`), `GET /review?title=…` (filter), `GET /me` (name and
permissions of the own token), test media with `movie_frame_rate` for pulldown.

Platforms: macOS 14, iOS 17, tvOS 17 (for the app, which embeds the core without `SocketHTTP`),
Linux with the Static Linux SDK:

```bash
TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl --scratch-path .build/linux
```

After a change to tools or schemas, rewrite section 5 of `protocol/mcp.md`:

```bash
swift run mcp-example-server --tools | python3 scripts/tools-after-mcp-md.py ../protocol/mcp.md
```

On Linux only `FoundationEssentials` (without ICU), like the server and `CineviaProtocol`. Replaced
are `NSLock` (`LockBox` on a pthread mutex), `String(format:)` (`hex`), `Thread` (`startThread`),
`trimmingCharacters` and `folding` (own table for Latin accents), `FileHandle` (`fputs`).
`mcp-example-server`, static for aarch64-musl, release:

| | unstripped | stripped |
|---|---|---|
| before (full Foundation, ICU) | 143.8 MB | 55.7 MB |
| after (FoundationEssentials) | 61.7 MB | 11.8 MB |
| plus REST layer (`REST.swift`) | 62.4 MB | 11.9 MB |

Open:

- Linux: builds, but has never been started anywhere (no Linux machine, no container here).
  Swift Testing is missing in the Static Linux SDK, the tests run only on macOS.
- Cancellation of a running tool when the client closes the stream in 2026-07-28 (the server
  notices only at the next write).

Backdrops in the demo catalog: `<folder>/backdrop/<title-id>.png` at `GET /titles/{title_id}/images/backdrop`,
created with `python3 scripts/demo-backdrop.py <folder> tit-2001 tit-2002`. `images` names only images that exist as files.
