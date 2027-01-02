# The server: operation and interfaces (as of November 8, 2026)

What the server can do today and how to talk to it. The authority for the protocol is
`protocol/openapi.yaml`; the JSON shapes come from the `CineviaProtocol` package in the same repo.
This document describes what of that is implemented and what the server has in addition. Open items are in
docs/offen.md.

## Start

    cinevia-server --source ~/Movies [--data <directory>] [--port 8443] [--name Living-room-Pi]

On startup the server writes to stdout:

    TLS fingerprint (SHA-256): 5F:48:...:72
    Key identifier (SPKI SHA-256): 7ERbAYFCrst4BrZBx/zn0vTQBdaKg2WYep/dCaAL/Do=
    Cinevia running: https://<host>:8443/api/v2/server

After that it announces itself via Bonjour (section Bonjour; `--without-bonjour` or
`"bonjour": false` turns that off). SIGTERM and SIGINT stop it with a Bonjour goodbye.

The data directory holds `catalog.sqlite` (files, titles, variants, jobs, lookup,
check reports), `access.sqlite` (devices, tokens, server ID; readable only by the server user),
`tls/` (certificate and key), `lookup.sqlite` and `images/` (cache for Wikidata,
TMDB and posters) and optionally `configuration.json` (fields as in `Configuration.swift`; unknown
fields are an error). For matching: `inventoryList` (path to `existing.csv`), `lookup`
(default `true`), `tmdbKey`, `lookupContact` (contact in the `User-Agent` of the fetches, email or
address of the operator; default the project address), `sidecars` (default `true`; `false` for read-only sources
or a second instance on the same sources). `doubleRepair` (default `false`) turns on the one-time repair
of false duplicates during ingest (section "Missing files", repair); `doubleRepairProbe` (default
`false`) only logs, on the first full ingest after the start, what it would do; `integrityCheck` (default `true`)
reads every file once in the background (section "Damaged files"); `linksAfterOutside` (default
`true`; `false`: follow links in the sources only if their target lies in a source, section "Links in sources"). For jobs: `conversionNightWindow` and
`conversionOrder` (section Jobs). For browsers: `webFolder` and `corsOrigins`
(section Browser client). For self-update: `updateChannel` (address of the approval list,
`""` = off; operations.md "Hands-off updating"), plus, for a channel behind its own certificate,
`updateChannelFingerprint` (SPKI SHA-256, Base64) or `updateChannelCA` (absolute path to a
PEM file); both apply only to the channel (operations.md "Channel behind your own certificate"). To spare the SD card (operations.md "What the Pi
writes"): `auditDays` (90, 0 = no time limit), `auditMegabyte` (50, 0 = no size limit),
`progressSaveSeconds` (60, 0 = save every playback position immediately). For connections: `idleSeconds` (default 300, 0 = none; a connection
without reads or writes stays open that long, then is closed, also before the TLS handshake), `connectionsPerClient`
(32) and `connectionsTotal` (512); above that the server closes new connections right after
accepting them, without a response, and reports this at most once per minute in the log. The event stream
(heartbeat every 20 s) and `claim` (30 s) stay open; a paused player that no longer
reads loses the connection after the idle time and resumes with `Range`. For ingest:
`ingestAllSeconds` (schedule, default 600) and `ingestAfterIdleSeconds` (default 60, 0 = only
on schedule): the server watches the folders of the sources (kqueue on macOS, inotify on Linux;
on macOS at most 2048 folders or half of the open-file limit, on Linux three quarters of
`fs.inotify.max_user_watches`, at most 65536; the deepest ones are then left out, the log warns once) and ingests a source as soon as videos, disc images, subtitles or folders
in it have changed and it has been quiet that long; if a file is still growing, it keeps waiting. Sidecars
the server writes itself trigger nothing. Schedule and events run one after the other in
one loop, each followed by the lookup. Folders on network drives (NFS, SMB/CIFS, AFP, WebDAV, sshfs, 9p,
Ceph, Gluster; macOS: `statfs` without `MNT_LOCAL`, Linux: type in `/proc/self/mountinfo`) are not
watched and not descended into; they are only covered by the schedule. The log names them once
("... on a network drive, there only on schedule"). If `ingestAllSeconds` is 0 and
a source is on a network drive, the default of 600 s applies anyway (with a warning).

After every full ingest (server session 65, finding from run 59 on the Pi): **failed sidecars** ("Sidecar next to …
not written", for example without write permission in the folder) are remembered by the catalog per title (`meta` `sidecar_open`) and
written again after every full ingest, without warning again per file; if that succeeds, the log says "Sidecars caught up:
n written, m titles still not writable". Rewriting all sidecars once is not built: next to
a false duplicate that would write the foreign titles next to the foreign file. **Unreadable files**: for every
existing file of a reachable source the server checks read permission (`access`, reads nothing) and reports the count
per source in `GET /sources` as `unreadable` (absent when all are readable; additive); on a change, a warning
"Source archive: 143 files not readable by the server (read permission missing): …". Stream and HLS of such files
respond as before with `500 file_unreadable`. Remedy: docs/operations.md, "Source permissions". Tests: `CatchUpTests`.

Ingest under load (server session 17, finding on the Pi with backup runs on the same RAID):

- The first run after the start comes only after listening has begun, if the catalog already has files
  (log "Reading the sources in the background"); until then the catalog from the last run applies. With an empty
  catalog the server ingests beforehand, as before. The log line "Catalog: ..." states the duration.
- Files that are still being written stay without tech data and variant until the next run
  ("n files are still being written"): size or modification time differ from the listing, or
  modified less than 60 s ago and different after 2 s. Hidden names (rsync `.name.XXXXXX`) and
  `.part` are not seen by ingest anyway. Previously a half-copied disc image produced a
  variant without tech data ("Header ... unreadable").
- While a stream is running (media request or delivered block in the last 20 s), ingest reads
  one file at a time and then pauses as long as the read took, at least 0.2 s
  ("Ingest throttled").

Request limit: `requestsPerSecond` (default 20, 0 = off) and `requestsPeak` (60) per token and per
connection for all routes except media (`/stream`, `/hls`, `/title-stream`, `/content`, `/chapters`,
`/subtitles`), images, `/events` and the converter routes (`claim`, `progress`,
`result`). A list with `limit` above 50 counts once per started 50 (`limit=200`: four).
Above that `429 too_many_requests` with `Retry-After` and `detail_code: request_limit`; the first
rejection of an overrun (after 60 s without rejection) writes a warning to the log and a
`request_limit` line to the audit. `/mcp` counts per connection.

Foreign and broken requests (server session 51, measured with `check/tools/bad_requests.py` against a
throwaway server and `FuzzRequestsTests` in `fuzz:lang`; the server is often visible to everyone on the Wi-Fi):

- **Header:** at most 80 KB per request (swift-nio default for request line and fields together), above that `400` and
  close; a header that never ends (8 MiB in chunks) also ends after 80 KB. Duplicate or negative
  `Content-Length`, `Content-Length` with `chunked`, broken chunks, HTTP/0.9, an HTTP/2 preface, TLS on the port
  without TLS, and random bytes: `400` and close, without a log line.
- **Body:** JSON at most 64 KB, thumbnail 2 MiB, recognized subtitles (WebVTT) 4 MiB; above that `413`. The
  rest of an oversized request is read and discarded, not collected. Deeply nested JSON (32000 levels in
  64 KB) is rejected by the decoder immediately with `400`.
- **Incomplete requests** (less body than announced, a chunk that never arrives): the server waits until the
  idle timeout (300 s) closes the connection. Such connections count against the limits per address (32) and
  in total (512); a single device thereby only locks itself out. A separate deadline for the header deliberately
  does not exist (docs/offen.md, decisions of session 51).
- **Paths:** requests name identifiers, not paths; `..`, `%2e%2e%2f`, `\`, NUL and broken UTF-8 in identifiers
  yield `404` or `400`, the disc image reader resolves inner paths only inside the disc image, `/web/` serves only files from
  its folder.
- **Range:** any number of parts up to the header limit (around 7000), evaluated linearly; reversed, empty, foreign units
  or non-ASCII digits yield the whole file (`200`), `bytes=-0` and starts past the end `416`.
- **Wrong tokens:** `401`, no log line, no lockout. A token is 32 random bytes; guessing is hopeless,
  whereas a lockout per address would hit all devices behind the same address, and a log line per attempt would be
  a log flood on demand.
- **Pairing:** at most 8 waiting, of them **at most 3 per address** (since session 51; a fourth request from the same
  address discards that address's oldest with status `discarded`), 20 requests per address in 15 minutes, then `429` for 15
  minutes. The log has one line per pairing created (with code) and one per lockout: 1000 pairing requests from one
  device produced 9 lines.
- **Measurement** (debug build, macOS): 60 individual cases, 300 wrong tokens, 1000 pairing requests and 50 codes in 12 s, RSS 39 -> 45 MB, 11
  log lines, `/health` `200` after every case, no crash, no hang except for the two deliberately
  incomplete requests.

## TLS and pinning

On first start the server generates a P-256 key and a self-signed certificate
(825 days). 30 days before expiry it signs a new certificate **with the same key**.

**Clients pin the key, not the certificate** (decided, docs/offen.md 8): when pairing they store
the SHA-256 of the SubjectPublicKeyInfo (`key_fingerprint`, Base64) and check
it on every connection. That survives the certificate renewal; a client that pins the
certificate would have to pair again after 795 days. The certificate fingerprint (`fingerprint`,
hex with colons) remains for humans to compare and for the protocol description.

- curl: `curl -k --pinnedpubkey 'sha256//<key_fingerprint>' https://...`
- Apple: in `urlSession(_:didReceive:completionHandler:)` take the key of the server certificate
  (`SecCertificateCopyKey`, `SecKeyCopyExternalRepresentation`), prepend the P-256 SPKI header,
  hash it and compare with the stored value; do not validate the chain itself (self-signed).
- First connection (trust on first use): compare the value from `/server` or `POST /pairing` with the one from Bonjour
  or from the server's startup output.

## Endpoints under `/api/v2`

`/api/v2` is the current API (spec `protocol/openapi.yaml`); `/api/v1` remains only as a compatibility layer
for old app builds (LegacyV1). The permissions per operation and the expected 401/403 are listed in full in
`protocol/permissions.md` (source `PermissionMatrix` in CineviaProtocol, checked by `PermissionMatrixTests` against the running server and by S50).

Pairing and tokens (session 13): attempt limit per source address (10 failed attempts or 20 requests in
15 minutes, then 15 minutes of 429; `AttemptLimit` in `Access/Audit.swift`), token lifetime
`tokenRuntimeDays`, rotation `POST /me/renew`, audit log `audit.jsonl` and `GET /audit`
(`manage`). Operational details: `docs/operations.md` section 11.

| Path | Methods | Permission | Status |
|---|---|---|---|
| `/server` | GET, HEAD | none | as described, plus `key_fingerprint`, `mcp_path` and `load` (`loadavg`, `cores`, `iowait_percent` Linux only, `catalog_ms` of the last list, `stream_running`) |
| `/health` | GET, HEAD | none | `status` (`ok` or `limited` with `reasons`, section Self-protection), `version`, `runtime_seconds`, `catalog_ready`, `setup` (`open`/`done`, server session 31); request limit per connection; for health checks and as a lightweight reachability probe for clients (server session 24, operations.md "Monitoring"; probe explicitly allowed since session 27) |
| `/metrics` | GET, HEAD | `measure` | Prometheus text format 0.0.4: requests per path template/method/status, bytes, running streams, 429, jobs, catalog counts, load, RSS (server session 24) |
| `/pairing` | POST | none (only when `pairing_open`) | as described |
| `/pairing` | GET, HEAD | `manage` | Waiting pairings with code, newest first; this lets the web client show the code that otherwise only the log names (server session 31) |
| `/pairing/{id}` | GET | none | as described |
| `/pairing/{id}/confirm` | POST | none | as described |
| `/pairing/{id}/approve` | POST | `manage` | Approve a waiting pairing at the server (web interface, `sudo cinevia-server pairing confirm <code>`); the device then fetches the code via `GET /pairing/{id}` (server session 86) |
| `/away` | GET, HEAD / PATCH | `manage` | Access from the internet: port, addresses, host name of the check service, address for the router; `PATCH` opens or closes the port without a restart (`away.json`) |
| `/away/check` | POST | `manage` | Check from outside whether the router lets the away port through (services/reach-check); the only call that contacts the service |
| `/performance/machine` | GET, HEAD | `read` | State of the machine: processor, memory, temperature, network card, disks, RAID, running background work (section Performance check) |
| `/performance/runs` | POST | `play` | Start a check; only one at a time, `409` while somebody is watching |
| `/performance/runs/{id}` | GET, HEAD, DELETE | `play` | Smallest answer for the response time; `DELETE` ends the check |
| `/performance/runs/{id}/disks` | POST | `play` | Measure how fast every source delivers; reads only |
| `/performance/runs/{id}/memory` | GET, HEAD | `play` | Random bytes from memory: the network alone |
| `/performance/runs/{id}/film` | GET, HEAD | `play` | A piece of a random film: disk, server and network together |
| `/performance/reports` | GET, HEAD / POST, DELETE | `read` / `play` | Results of checks and summaries of playbacks; own ones, with `manage` those of all devices |
| `/invitations` | GET, POST | `invite` or `manage` | Invitations for devices away from home; link and code appear only in the response to `POST` (operations.md, "Invitations"). With `invite` only the own ones, one day, 5 open at most |
| `/invitations/{id}` | DELETE | `invite` or `manage` | Withdraw an invitation |
| `/invitations/{id}/approve` | POST | `manage` | Let in a device that waits (`approval` in `/away`) |
| `/invitations/challenge` | POST | none | First step of redeeming, also on the away port |
| `/invitations/redeem` | POST | none | Proof with the secret from link or code, returns a token with `read,play`, also on the away port |
| `/tokens` | GET, POST | `manage` | as described |
| `/tokens/{id}` | DELETE | own token, others with `manage` | as described |
| `/titles` | GET, HEAD | `read` | as described (`search`, `status`, `kind`, `series`, `conversion`, `limit`, `after`); `series` as TMDB ID or `id` from `/series`; `poster` after the lookup, episodes without their own inherit the series poster; `conversion` per item with a DVD variant (`possible`, `waiting`, `running`, `done`), repeatable as a filter; `next=` instead of `after=` gives `400` (`cursor_param_is_after`) |
| `/sources`, `/sources/{id}` | GET, HEAD | `read` | Sources from the configuration: `id` (like `Location.source_id`), `name`, `reachable`, `files` (without missing ones), `last_scanned`; `root` (folder) only with `maintain` or `manage`; `/sources/{id}` additionally `orphaned_sidecars` (server session 20); `removable` (created via the API); `links` (links in the source, followed or with `reason`, server session 62) |
| `/sources` | POST | `manage` | Create a source at runtime: `{"path": "/media/disk/Movies"}`; an absolute, readable folder that must not contain another source or lie inside one (`409 source_overlap`), not `/`, not a system folder, and must not contain or lie inside the data directory (`400` with `source_locked`); stored in `<data>/sources.json`, ingested immediately; `201` with `Location`; audit `source_created` (section Setup) |
| `/sources/{id}` | DELETE | `manage` | Remove a source created via the API (`204`); one from the configuration: `409 source_fixed`; its files disappear on the next full ingest; audit `source_removed` |
| `/setup` | POST | none (only from the local network) | First token (`read`, `play`, `control`, `maintain`, `manage`, `measure`) while `setup` is `open`; `403 only_local_network`, `409 already_set_up`; audit `setup` (section Setup) |
| `/setup/drives` | GET, HEAD | `manage` | Mounted disks and network drives with size, free space and up to 8 folders containing videos as suggestions for sources (section Setup) |
| `/update` | GET, HEAD | `manage` | State of the self-update: `version`, `channel`, `last_checked`, `available`, `state` (`none`, `available`, `running` with `step` and `percent`, `done`, `failed` with `reason`), `mode` (`automatic`, `self`, `manual`), `hint` (server session 32, Update/Updater.swift) |
| `/update/channel/certificate` | GET, HEAD | `manage` | Certificate the channel currently presents (`ChannelCertificate`: `computer`, `port`, `fingerprint` as SPKI SHA-256 in Base64, `certificate_sha256`, `subject`, `issuer`, `valid_until`, `self_signed`, `system_trusted`, `trusted`); `409 channel_without_tls`, `409 no_update` (channel off), `502 channel_unreachable` (server session 53, operations.md "Channel behind your own certificate") |
| `/update/channel/trust` | PUT, DELETE | `manage` | `PUT {"fingerprint": "..."}`: store exactly the fingerprint seen for this channel address; the server reads the certificate again, otherwise `409 channel_fingerprint_mismatch`; `400` for a malformed value, `409 channel_trust_configuration` if the configuration fixes the trust. `DELETE` forgets it. Response in each case the update state with `channel_trust`; audit `channel_trust`; only for the channel, never for clients |
| `/update/check` | POST | `manage` | Read the approval list now instead of at night between 3 and 5 a.m.; response is the new state |
| `/update/install` | POST | `manage` | Signature, download, SHA-256, install in the background; `202` with `state: running`, `409 no_update` (version not offered, channel off), `409 update_running`; audit `update`. If a stream is running and the path leads to a restart: after download and check `step: wait` with `waiting_until` (at most 10 minutes), then `failed` with `reason: stream_running` and for further attempts immediately `409 stream_running`; `{"despite_stream": true}` does not wait. Before every restart `step: announcement` with `restart_at` and the event `server.restart_announced` (section Events) |
| `/sources/{id}/cleanup` | POST | `maintain` | Orphaned sidecars to `.orphaned/`, titles without progress and watchlist out of the catalog; `?probe=1` only counts; audit `cleanup` (section Ingest) |
| `/sources/{id}/content` | GET | `manage` | Files of the source as on the storage medium (read on every request, without hidden folders such as `.orphaned/`), by `path`, with `file_ids`, `sidecar` (`present`, `missing`, `orphaned`) and `available_reason`; filters `path`, `media_kind`, `sidecar`; `limit`/`after`; MCP `list_source_content` (server session 26) |
| `/sources/{id}/findings` | GET | `manage` | Orphaned sidecars as findings: expected path, `reason` (`disc_image_missing`, `sidecar_orphaned`), title, `candidate` (same name and/or same size in one of the sources) and `suggestion` (`move`, `recompute`, `keep`, `sidecar_orphan`); read-only; MCP `get_source_findings` (server session 34, section Catalog) |
| `/sources/{id}/scan` | POST | `maintain` | Ingest now: `202` with a job `kind: scan` and `Location`, runs in the server in the queue of the other ingests (`waiting`, `running`, `done`/`error`), events `scan.started`/`scan.finished`; `path` reads only this folder; `checksums` computes SHA-256 afterwards (section Checksums); `409 scan_running` with `job_id`; `503` without a source; audit `scan`; MCP `scan_source` waits for the end (server session 26) |
| `/genres` | GET, HEAD | `read` | Genre families with number of titles, most frequent first (section Metadata per title) |
| `/series` | GET, HEAD | `read` | Series from `identity.series` of the episodes (TMDB ID, else Wikidata, else name), seasons, first and next episode by progress, poster of the series (lookup of the series itself), else of the first episode with a poster (`limit`, `after`) |
| `/series/{id}/images/poster` | GET, HEAD | `read` | Poster of the series: TMDB (with key), else Wikidata P3383, P18, logo P154, portrait only; not for series without an ID (docs/offen.md 37) |
| `/series/{id}/images/backdrop` | GET, HEAD | `read` | Landscape image of the series (see Backdrops), `Series.backdrop` |
| `/series/{id}/episodes` | GET, HEAD | `read` | Episodes by season and episode (`season`, `limit`, `after`); unknown series 404 |
| `/titles/{id}` | GET, HEAD | `read` | as described, `ETag`, `If-None-Match`, `last_check`; `images` only `poster`, without `metadata` |
| `/titles/{id}/images/poster` | GET, HEAD | `read` | Poster from the lookup (Commons or TMDB), else thumbnail, else image of the match candidate (poster from the candidate image), cached, `ETag`; `logo`, `preview`: `404` |
| `/titles/{id}/candidates/{candidate}/image` | GET, HEAD | `read` | Poster of a review-list candidate (section Candidates with image and year), cached like the title images |
| `/titles/{id}/images/backdrop` | GET, HEAD | `read` | Landscape image (see Backdrops), episodes inherit the series one; `Title.images.backdrop` |
| `/titles/{id}/check-reports` | GET, HEAD / PUT | `read` / `maintain` | as described (`model`, `file_id`; `201`/`200`, `400` on contradiction) |
| `/titles/{id}/identity` | GET, HEAD | `read` | as described |
| `/titles/{id}/identity` | PUT | `maintain` | as described; for a new `tmdb_id`/`wikidata_id` the next lookup fetches the evidence |
| `/titles/{id}/variants` | GET | `read` | as described |
| `/files/{id}` | GET, HEAD | `read` | as described, without `sha256` |
| `/files/{id}/stream` | GET, HEAD | `play` or `?access=` | as described; `?location=ort-<n>` selects a location (otherwise the first reachable one, unknown `404`), without `307` |
| `/files/{id}/hls/{name}` | GET, HEAD | `play` or `?access=` | Extension `hls_remux`: MKV, TS and M2TS with H.264/HEVC, audio AAC/AC-3/E-AC-3, text subtitles (MKV) as WebVTT (section HLS) |
| `/files/{id}/content/{inner_path}` | GET, HEAD | `play` or `?access=` | Extension `disc_image_content`: file from UDF/ISO like `/stream`; with a trailing `/` the folder list `DiscImageFolder` (section Disc image content) |
| `/files/{id}/title-stream` | GET, HEAD | `play` or `?access=` | Variant in `.iso`/`.img` as one file: Blu-ray the clips of the playlist from IN to OUT (M2TS), DVD the cells of the title (MPEG-PS); Range like `/stream` (section Negotiation, inner file) |
| `/files/{id}/chapters` | GET, HEAD | `play` or `?access=` | as described (`playlist`); times from Matroska, Blu-ray, DVD and MP4/MOV |
| `/files/{id}/subtitles` | GET, HEAD | `play` or `?access=` | as described; `offered` per track (section Chapters and subtitles) |
| `/files/{id}/subtitles/{track}` | GET, HEAD | `play` or `?access=` | MKV: text as WebVTT, PGS and VobSub as `images` (default) and `raw` (VobSub `.idx` with `part=idx`); disc images, M2TS and MPEG-PS: PGS or VobSub from the stream; image tracks (also from MKV) `503 subtitle_being_read` during the first read |
| `/files/{id}/subtitles/{track}/images/{number}` | GET, HEAD | `play` or `?access=` | PGS and VobSub as PNG (section Chapters and subtitles); does not count toward the request limit |
| `/events` | GET | `read` | SSE as described; events `title.*`, `match.changed`, `job.changed`, `device.*`, `playback.state`, `progress.changed`, `list.changed`, `offset.changed`, `stream.gap`, `update.changed`, `server.restart_announced`, `server.restart_canceled` |
| `/jobs` | GET, HEAD | `read` | as described |
| `/jobs` | POST | `maintain` | Kinds `smooth`, `convert_audio` and `convert_video` (section Jobs) |
| `/jobs/{id}` | GET, HEAD / DELETE | `read` / `maintain` | as described |
| `/jobs/claim` | POST | `convert` | as described, long polling up to 30 s |
| `/jobs/{id}/progress` | PUT | `convert` | as described |
| `/jobs/{id}/result` | PUT | `convert` | **outside the description** (docs/offen.md 20): file as a stream or JSON reference |
| `/jobs/{id}/retry` | POST | `maintain` | Recreate a failed or canceled job (section Jobs) |
| `/jobs/batch` | POST | `maintain` | One job per title of a list or season (section Jobs) |
| `/jobs/enqueue` | POST | `maintain` | Enqueue all DVD titles, `?probe=1` only counts; `thumbnails` (section Jobs) |
| `/jobs/overview` | GET, HEAD | `read` | Queue: counts, next start, speed, end, space, `running_since`, `next_done`, `converter` |
| `/settings` | GET, HEAD / PATCH | `manage` | Conversion (night window, order, concurrent, per day), backup (time of day, folder, snapshots), subtitles at night and `still_approval` at runtime |
| `/stills` | GET, HEAD | `manage` | Stills awaiting approval, `?approval=all` also approved ones; MCP `open_stills` (server session 73, section "Still approval") |
| `/stills/{id}/image` | GET, HEAD | `manage` | the still, also before approval (JPEG, ETag) |
| `/stills/{id}/approve` | POST | `manage` | show as backdrop; MCP `approve_still` |
| `/stills/{id}/discard` | POST | `manage` | delete, remember the position, new job at a different position; MCP `discard_still` |
| `/review` | GET, HEAD | `read` | as described (`status`, `limit`, `after`); `candidates` from the lookup, confidence in the `reason`; `title=` (repeatable) restricts to these titles; `duplicates`: movies with the same ID and a different file name (docs/offen.md 36) |
| `/review/duplicates` | POST | `maintain` | `consolidate` (immediately, `409 not_compatible` on contradiction) or `separated` (per pair, also holds against ingest) |
| `/me` | GET, HEAD / PATCH | any token / `control` | Name, permissions, `device_id`, `valid_until` and `profile_id` of the own token (schema `Me`); PATCH switches the profile |
| `/me/away` | POST | `play` | Second access for outside for a device paired at home and released for it (`away_allowed`); replaces the previous one |
| `/me/renew` | POST | any token | New token with the same permissions; the old one stays valid for 10 more minutes and cannot be renewed again (409 `token_renewed`) |
| `/export` | GET | `manage` | Catalog state (format 4) for backup and migration; `?source=`, `?tokens=true` (docs/operations.md 10) |
| `/profiles` | GET, HEAD / POST | `read` / `maintain` | Profiles with age rating and PIN (section Profiles) |
| `/profiles/{id}` | GET, HEAD / PATCH, DELETE | `read` / `maintain` | read, change, delete a profile |
| `/kids` | GET, PATCH | `read` / `control` | State of the kids area; parent PIN, on and off (section Kids area) |
| `/kids/unlock` | POST, DELETE | `control` | Unlock the rules with the parent PIN for 15 minutes, end the unlock |
| `/kids/unrated` | GET | `control` | Films and series without an age rating |
| `/kids/profiles` | POST | `control` | Create a child |
| `/kids/profiles/{id}` | PATCH, DELETE | `control` | Change or delete a child |
| `/kids/today` | GET | `read` | What is left today in the profile of this device |
| `/kids/profiles/{id}/today` | GET, PATCH | `control` | The day of a child; more time, film evening, watching together |
| `/kids/profiles/{id}/releases` | GET | `control` | Decisions of a child |
| `/kids/releases/titles/{id}` | GET, PUT | `control` | What each child sees of a title; release or hide it |
| `/kids/releases/series/{id}` | GET, PUT | `control` | The same for a series |
| `/audit` | GET, HEAD | `manage` | Audit log, newest first (`?limit=`, 1 to 1000; older ones with `?after=` from `next`) |
| `/playback/negotiate` | POST | `play` | As described with `disc_image_content`, `remux`, `rules`, smoothing, `access` (section Negotiation) |
| `/devices` | GET, HEAD | `read` | as described |
| `/devices/{id}` | GET, HEAD / PATCH, DELETE | `read` / own device or `manage` | as described; DELETE revokes the device's tokens |
| `/devices/{id}/playback` | POST | `control` | as described; without `position` the stored progress |
| `/devices/{id}/commands` | POST | `control` | as described |
| `/devices/{id}/state` | PUT | only the device itself | as described |
| `/progress` | GET, HEAD | `read` | as described (`watched`, `limit`, `after`) |
| `/progress/{title_id}` | GET, HEAD / PUT, DELETE | `read` / `play` | as described |
| `/lists/{list}` | GET, HEAD | `read` | as described, only `watchlist` (`limit`, `after`, `language`) |
| `/lists/{list}/{title_id}` | GET, HEAD / PUT, DELETE | `read` / `play` | as described |
| `/files/{id}/offset` | GET, HEAD / PUT | `read` / `play` | Audio and subtitle offset of the variant, whole ms up to plus/minus 5000, a missing field stays unchanged; event `offset.changed` (offen.md 53) |

Outside `/api/v2`: `/mcp` (section MCP) and `/web/` (section Browser client).

`OPTIONS` on any known path: `204` with `Allow`; as a CORS preflight from an allowed
origin additionally the `Access-Control-*` headers. Unknown paths: `404`.

`GET /files` (the file list for setup) was dropped together with the titles.

All other paths: `404 not_found`; wrong method: `405 method_not_allowed` with `Allow`.
Errors come as `application/problem+json` with `code` (RFC 9457).

### Authentication

`Authorization: Bearer mh1_...` on everything except `/server` and `/pairing*`. Without a token or with an unknown,
revoked or expired one: `401 not_authenticated` with `WWW-Authenticate: Bearer`. A token
without the required permission: `403 permission_missing`. The server stores only the SHA-256 of the token; the
secret appears exactly once, in the response that creates it.

### Pairing

1. Device: `POST /pairing` with `{"device_name": "Living room", "device_kind": "tv", "platform": "tvos"}`
   (`device_kind`: tv, phone, tablet, computer, web, script). Response `201` with `id`, `valid_until`
   (5 minutes) and the fingerprints, never with the code.
2. Server: writes the six-digit code to the log (level `notice`):
   `Pairing pair-…: device "Living room" (tv, tvos) is requesting pairing. Code 025812, valid until …`
3. A human types the code on the device; device: `POST /pairing/{id}/confirm` with `{"code": "025812"}`.
   Response `200` with `token`, `token_id`, `device_id`, `permissions` (`read`, `play`, `control`;
   on the first pairing, as long as there is no valid token with `manage` yet, additionally `manage`;
   a converter-only token does not count).
   Wrong code: `400 code_wrong`; after 5 failed attempts, after expiry, or a second time:
   `410 pairing_expired`. More than 8 waiting pairings: `429` with `Retry-After`. At most 3 may wait
   per address; a further request from the same address discards that address's oldest one (`status: discarded`), so that a
   single device cannot occupy all slots (server session 51).

`"pairingOpen": false` in the configuration turns off `POST /pairing` (`403`).

### Tokens on the host

For a token with `manage` without a browser (otherwise section Setup) and for scripts:

    cinevia-server token create --name "Claude Code" --permissions read,control,maintain [--valid-until 2027-01-01T00:00:00Z]
    cinevia-server token list
    cinevia-server token revoke tok-3

The command writes directly to `access.sqlite` (same `--data` as the server), even while the
server is running.

### Setup

For customers without a command line (server session 31): a freshly installed server starts without a source
and without a token and logs the address `https://<host>.local:<port>/web/`. As long as there is no
valid token with `manage`, `/server` and `/health` show `setup: open`
(a converter-only token, as `install-server.sh` creates it, does not count).

1. `POST /setup` with `{"name": "Browser"}` creates the first token, without authentication, but only from
   the local network: loopback, 10/8, 172.16/12, 192.168/16, 169.254/16, `fc00::/7`, `fe80::/10`, also as
   IPv4 in IPv6. If the server is behind a proxy, the addresses in `X-Forwarded-For`
   and `Forwarded` must be local as well. Otherwise `403 only_local_network` (audit `setup_rejected`); if it is already
   set up: `409 already_set_up`. Failed attempts count as with authentication (`429`).
2. `GET /setup/drives` lists the mounted disks and network drives (without the system,
   `/boot`, pseudo file systems) with size, free space and folders containing videos (down to
   depth 3, at most 20000 entries per drive; a `VIDEO_TS` or `BDMV` folder counts as one
   video). `setupSearchPlaces` in the configuration names further folders to be shown this way.
3. `POST /sources` creates the chosen folders as sources and ingests them immediately. They are stored
   in `<data>/sources.json`, because `/etc/cinevia` is read-only under systemd; sources from the
   configuration remain alongside and cannot be removed via the API.
4. Devices pair as usual; `GET /pairing` shows the code to the browser.

`cinevia-server token create` remains the way for scripts and for a server without a browser.

### Self-protection

For unattended continuous operation (server session 31):

- **Space:** Every minute the server checks the data folder and the backup folder (if it is missing, the
  nearest existing folder above it). If less than `spaceAtLeastMb` is free (default 1024), it does not
  ingest (the catalog would write), skips the daily backup (audit `backup` "skipped") and
  says so once in the log (`error`), on the change back `notice`; both also in the audit (`space_low`,
  `space_available`). Playback continues. A converter result that would leave less than the limit on the
  source's disk is rejected by `PUT /jobs/{id}/result` before writing with `507`
  (`detail_code` `space_low`); the converter tries again after the delay.
- **Logs:** Under systemd the server writes to journald (rotates by itself, `journalctl --vacuum-size`);
  the audit log stays bounded (`auditDays` 90, `auditMegabyte` 50; append-only, the oldest section
  is dropped, docs/operations.md "What the Pi writes"), image subtitles take at most 512 MB in the store,
  backups at most `backupKeep` snapshots. The converter rotates its log itself (`--log`, `--log-size`).
- **Watchdog:** With `NOTIFY_SOCKET` the server reports `READY=1` as soon as it is listening, and with `WATCHDOG_USEC`
  a `WATCHDOG=1` every `WatchdogSec/3`, but only if all event loops and the database lock
  respond within that interval. If something hangs, the heartbeat stops (log `critical` naming the
  hanging part), and systemd stops and restarts the service. The drop-in `watchdog.conf` (`Type=notify`,
  `WatchdogSec=60`) is written by install-server.sh and update.sh only for a binary that supports it (they
  look for the text from `Systemd.ready`, which also appears in `systemctl status`; `WATCHDOG=1` itself is too short,
  Swift does not store strings of up to 15 bytes in readable form in the binary).
- **Crash:** While the server is running, `<data>/running` exists (start and PID). A clean shutdown
  (SIGTERM, SIGINT) removes it. If it is still there at startup, the server writes `restart_after_crash` to the audit
  and the log, and `GET /health` reports the reason for one hour.
- **`GET /health`:** `status` `limited` with `reasons` (`space_low`, `backup_space_low`,
  `restart_after_crash`, since server session 33 `converter_without_tool`), still `200`: the server is running
  but protecting itself (or a converter cannot convert anything, see "Converter without ffmpeg" below).

### Stream

`GET /files/dat-<n>/stream` delivers the file unchanged with `Accept-Ranges: bytes`, a strong
ETag and `Last-Modified`; `Range` with one range (`a-b`, `a-`, `-n`) yields `206`, outside the
file `416 range_unsatisfiable`. Multiple ranges: the first one (docs/offen.md 7). `If-Range` with
ETag or date. If the source folder is missing (mount gone): `503 source_unreachable` with
`Retry-After`; file present but unreadable: `500 file_unreadable`. Per stream the server holds
at most 4 MiB (docs/spike-6-pi.md, memory).

**Files in motion** (server session 41, `Catalog+Motion.swift`): if a file is renamed, moved or deleted during
playback, a running response (range stream, HLS segment) reads to the end through the
open descriptor; if it gets shorter (a copy overwrites it), the server aborts the connection
(log "Delivery ... aborted: file became shorter during delivery"), so the client does not hang.
The next request does not find the file at its path. As long as the watcher for its source knows of a
change whose ingest is still pending (for this it also checks the file's own folder), or an ingest is
running, stream, HLS, `/chapters`, `/subtitles`, `/content/` and `/title-stream` respond with **`503
file_moving`** and `Retry-After` (seconds until the end of the quiet period plus 2; during an ingest 10),
message with `file_id` and `seconds`. After that the same identifier applies at the new path (move, catalog), or
`404` comes (`file_missing` with sidecar, otherwise unknown). Without a watcher (network drive, `ingestAfterIdleSeconds` 0)
it stays at `404 file_missing`, because no ingest is in sight. Checksums (`checksums: true`): if the
file is renamed or deleted while being read, the sum is valid (same file, size and time equal) and
moves along with the move; the sidecar is then written by the move at the new location. If a different file lies at the old path
or it is shorter, the sum is not valid. Converter jobs for a file that is missing, not at its path
or whose source is unreachable are not handed out by the server; they wait with `waiting_on_file` and start
as soon as the file is back (Jobs and converter). Tests `MotionTests`, checkpoint S73.

### Disc image content

`GET /files/{id}/content/{inner_path}` reads the file system of an `.iso`/`.img` (UDF 2.50,
ISO 9660) and delivers the inner file like `/stream`: `Range`, `206`/`416`, ETag (including the position of the
file inside the disc image), `Content-Type` by suffix (`.m2ts` `video/mp2t`, `.vob` `video/mpeg`, otherwise
`application/octet-stream`). Reading goes through the file's extents in the disc image (pread on the
disc image, gaps as zeros), with the same backpressure as `/stream`. Names are matched case-insensitively
if there is no exact hit.

- **Path form:** the inner path as one segment with `%2F` (`BDMV%2FSTREAM%2F00800.m2ts`, as in the
  description) or as several segments (`BDMV/STREAM/00800.m2ts`); both are the same.
- **Folder list** (`DiscImageFolder` in the description, docs/offen.md 33): if the inner path ends with `/`
  or is empty (`/content/`), JSON comes back:
  `{"path":"BDMV/","items":[{"name":"STREAM","directory":true},{"name":"index.bdmv","directory":false,"size":280}]}`.
  A folder without a trailing `/` returns the same list.
- Not a disc image file: `404`. The last 8 opened disc images stay in memory with their file system
  (path, size, modification time).
- Folders with `BDMV`/`VIDEO_TS` as a file in the catalog do not exist; so this route does not apply to them.

### Chapters and subtitles

`GET /files/{id}/chapters` returns `{"items":[{"number":1,"start":0,"title":"..."}]}`:
- Matroska: the visible chapters of the first edition entry.
- Blu-ray: the entry marks of the playlist (`?playlist=800`, otherwise the variant's, otherwise the
  main playlist; unknown playlist `404`).
- DVD: per chapter of the title (`?playlist=<title number>`, otherwise the variant's, otherwise the main movie)
  the start from PTT_SRPT, program map and cell times of the IFO, without names.
- MP4/MOV: the chapter track (`chap` reference, name per sample), without it Nero `chpl`.

`GET /files/{id}/subtitles` returns `tech.subtitles` with `offered`: for MKV, for SRT, ASS/SSA
and WebVTT `["webvtt"]`, for PGS and VobSub `["images", "raw"]`; for Blu-ray disc images (`.iso`/`.img`)
and M2TS for PGS, for DVD disc images and MPEG-PS (`.vob`, `.mpg`) for VobSub likewise
`["images", "raw"]` (server session 27); otherwise `[]`.

**Subtitle files as tracks** (server session 40, for clients without HLS, for example direct playback of an MP4
with `Movie (2001).de.srt` next to it): after the tracks from the tech data come the subtitle files next to the variant
(the same ones as in HLS, section HLS) with numbers starting at **10001** in file-name order, so track 10001
equals `s1.m3u8`. The numbers lie outside the tech data (Matroska tracks, PIDs up to 8191, VobSub substreams)
and are valid as long as the files in the folder do not change. Per file `format` (`srt`, `ass`, `webvtt`), `language`
(ISO 639-2/B, absent without a language in the name), `forced`, `sdh`, `standard: false`, `offered: ["webvtt", "raw"]`
and `file` (the file name; absent for tracks inside the container); plus `detected: true` (since server session 64) if the
converter recognized the file from an image track (`.ocr.vtt`, also automatically at night), so that a client can mark the draft
without reading the name. The server looks into the folder on each request; none of this
is in the catalog; `tech.subtitles` in `GET /files/{id}` and `/titles/{id}` remains the tech data. MCP:
`check_title` lists the files in the tech data of every reachable variant like this list.

`GET /files/{id}/subtitles/{track}` (track number as in `tech.subtitles`, subtitle files from 10001):
- Subtitle file: by default WebVTT (encoding and ASS as in HLS), with `format=raw` the original re-encoded to UTF-8
  (SRT `application/x-subrip`, ASS/SSA `text/x-ssa`, WebVTT `text/vtt`, each `charset=utf-8`, name
  `dat-<n>-spur<number>.<suffix>`); `images` gives `406`, a number without a file `404 subtitle_track_unknown`.
- `format` (`webvtt`, `raw`, `images`) or `Accept: text/vtt` or `application/json`, otherwise the first
  offered one. Not offered: `406 format_not_available` with the list in `detail`.
- **Images** (VobSub, server session 26; `application/json`, `SubtitleImages`): `resolution` from
  `size:` of the track (without it 720x576), one entry per SPU packet with an image; `number` is the index of the
  packet in the track (gaps for packets without an image), `start`/`end` in seconds from the file start from
  the start and stop commands (without stop the end of the block), `x`/`y`/`width`/`height` from the position,
  `forced` only if the packet says so. `GET .../images/{number}` delivers the PNG (palette image
  with four colors from the 16-color palette in `palette:` and the packet's opacity, `tRNS`); the
  server decodes the run lengths itself and writes PNG and Deflate itself (no zlib, no
  ffmpeg). Cache: the track as with `raw` (8 tracks), finished PNGs up to 4 MB per file,
  size, modification time, track and number. Unknown number: `404 subtitle_image_unknown`.
  Tracks compressed with zlib (mkvmerge stores VobSub that way) and header stripping are unpacked by the server
  while reading (ContentEncoding); this also applies to `raw`.
- **Images from PGS**: one display set per block; palettes (YCbCr to RGB, BT.709 from 720 lines,
  otherwise BT.601) and objects stay valid until the next epoch start. A set with objects is
  one entry (several objects in one rectangle, cropping respected, `forced` if one object
  is), it ends with the next block. `resolution` from the first PCS. The PNG for `number`
  reads the track up to that block.
- **WebVTT** (`text/vtt; charset=utf-8`): SRT with `<i>`, `<b>`, `<u>`, without `<font>`; ASS without
  override tags, `\N` as a line break; times from the file start. A text without BlockDuration lasts
  until the next one, at most 4 s.
- **PGS raw** (`application/x-pgs`, `<file>-spur<n>.sup`): per segment `PG`, PTS (90 kHz), DTS 0,
  then the segment, as mkvextract and ffmpeg write it.
- **VobSub raw** (`application/x-vobsub`, `.sub`): every SPU packet in 2048-byte packs (MPEG-2 PS,
  private stream 1, substream 0x20, PTS in the first). With `part=idx`
  the matching `.idx` (`text/plain`): header from CodecPrivate (size, palette), `id`, per packet
  `timestamp` and `filepos`. ffmpeg reads the pair back in (test `SubtitleTests`).
- Reading goes through the cues: mkvmerge and ffmpeg create a cue with
  `CueRelativePosition` for every subtitle block, so the server reads only those blocks. Without such cues it runs once
  over all clusters, reading only headers (16 KiB blocks); for 30 GB on the Pi roughly the time
  it takes to read the file. The last 8 tracks (at most 48 MB) stay in memory; image tracks
  are additionally put into the on-disk store after the first read (as from the stream);
  after eviction or a restart the server reads them from there instead of from the file (server session 29).
  Since server session 30 even the very first request for an image track works as from the stream: the read runs
  in the background in the same queue as the passes, directly into the store; the request waits
  up to 2 s and otherwise gets `503 subtitle_being_read` with `Retry-After`; `percent` is the
  highest position of the file read so far (the cues lead through the clusters in file order).
  Text tracks are still read directly by the server (small, quickly read).
- **From the stream** (Blu-ray and DVD disc images, M2TS, MPEG-PS; server session 27): the subtitles
  are scattered across the whole clip; an extract means reading the variant once in full (on the Pi for
  30 GB a few minutes). For this the server reads in the background, one pass per title, one after
  the other, in 1 MiB pieces, and extracts all image tracks of the variant at the same time. Blu-ray:
  the clips of the variant's playlist (otherwise the main playlist), PGS on the PIDs
  from the STN, one display set from PCS to END. DVD: the cells of the title as with `/title-stream`,
  VobSub from private stream 1 (substreams 0x20 to 0x3F), the palette from the program chain of the IFO
  (`palette:` in `raw`/`.idx`), the size from the video attributes.
  - Times like the chapters: seconds from the start of the playlist or title. Per PlayItem the
    server computes from IN to OUT (45 kHz), per DVD cell from the sum of the preceding cell durations, anchored at
    the first NAV PTS (`vobu_s_ptm`), otherwise at the first video PTS (with an open GOP accurate to roughly 80 ms).
    Anything that starts before IN is dropped; after OUT only a clear remains, it ends at the end of the section.
    A PGS set ends with the next one, a VobSub packet with its stop command, without one after 4 s.
  - During the first pass the request waits up to 2 s, then `503 subtitle_being_read`
    with `percent` and `before` (passes ahead of it) and `Retry-After` (5 s, 30 s if others are waiting).
    A failed pass (interleaved DVD cells without a readable ILVU chain, read errors) gives
    `500` with the reason for 10 minutes, after which the server reads again.
  - Store `<data>/subtitles/<key>/` (per variant and playlist): `<track>.daten` (the sets
    or packets), `<track>.index` (times and position) and `done`. At most 512 MB; the variants not read
    for the longest go first (`done` carries the read time). After a restart
    the store remains; if size or modification time of the file change, the server reads again.
  - Responses as for MKV (`images`, PNG, `raw`, `.idx`). In memory at most 8 tracks and
    48 MB (96 MB until session 28), empty after 5 minutes without a request (section Operation under load).
- **Limits of the readers** (server session 28, security review; everything reads foreign bytes from
  files in the sources). Beyond them the request fails with `500 file_unreadable` (reason in the log)
  or the part is dropped; nothing grows with the file size:
  - Track: at most 96 MB unpacked and 500000 blocks (MKV, also via cues that point to the same positions);
    from the stream likewise 96 MB per track, 250000 finds per pass and at most as much as the
    store (512 MB) on disk. Responses `raw` and WebVTT at most 192 MB.
  - zlib (ContentEncoding): at most 1 MB unpacked per block, otherwise the block stays empty; a
    stripped header over 256 bytes counts as an unknown encoding. Before the cluster timestamp
    at most four CRC-32/Void.
  - Image: 4096 per side, PGS 2^23 pixels in total (UHD fits), VobSub 2^21 (1920x1080); larger objects and
    displays are dropped. SPU: at most 16 command sequences per packet. PGS: continuations of an object only
    within the same display set. The PNG encoder holds a fixed 512 KB for the search, independent of the image.
  - Demuxer: a PES without a length at most 1 MB, a display set without END at most 8 MB, an
    SPU under 4 bytes is not collected. Per pass the demuxer thus holds a few MB.
  - 64-bit numbers from the file never overflow (finds of the long fuzz run, previously a server crash):
    a CueRelativePosition past the end of the file discards the route via the cues, a ContentEncodingType
    over 2^32 counts as an unknown encoding, TimestampScale lies between 1 ns and 1000 s per tick.
  - Fuzz targets: `CineviaCore` `FuzzTests` (Matroska with ContentEncoding and cues) and
    `FuzzReaderTests` in the server (SPU, PGS, inflate, PS/TS demuxer, store index, MKV subtitles);
    short in every test run, long (20000 cases, three seeds) in the CI job `fuzz:lang`.
- MP4/MOV deliver nothing yet (`offered: []`; `tx3g` and image tracks in MP4 are noted in `docs/offen.md`).
  `VIDEO_TS` and `BDMV` folders are not catalog files; their subtitles are available
  via the disc image.

### HLS

`GET /files/{id}/hls/master.m3u8` repackages an MKV, TS or M2TS as fMP4 HLS, without re-encoding. Extension
`hls_remux` in `/server`; negotiation offers it as `kind: remux` when only the container does not fit.

- **What works:** MKV with H.264 or HEVC and at least one audio track in AAC, AC-3 or E-AC-3.
  Other audio tracks (TrueHD, DTS, FLAC, ...) are missing, and so are image subtitles (PGS, VobSub). If
  the remux fails only because of the audio, negotiation suggests `convert_audio` (offen.md 49). Dolby Vision is not carried: HEVC is delivered as `hvc1` without RPU signaling, the HDR10 base
  remains; pure DV 5 is rejected by the server. Otherwise `501 not_supported`.
- **TS and M2TS:** tracks from the PMT (track number = PID), avcC/hvcC from all parameter sets in the
  beginning that was read. For H.264, SPS and PPS also stay in the samples (like `ffmpeg -c copy`), because
  Blu-rays often redefine PPS 0; for HEVC only if an ID contradicts itself in the beginning. TrueHD
  on Blu-ray (stream_type 0x83) comes as its AC-3 core: the PES packets with `stream_id_extension`
  0x76 on the same PID; the track is called `ac-3` in HLS and `via_core` in negotiation. E-AC-3 on
  Blu-ray (0x84) starts with an AC-3 core (0x71) and a dependent E-AC-3 substream (0x72);
  there too the remux delivers the core (offen.md 51). Without a keyframe index the server reads files up to 256 MiB once in full (boundaries on
  keyframes from 6 s, exact durations); larger ones it splits by bytes into equally long pieces
  (length at least 6 s and 2.5 times the longest GOP at the start) and looks for the
  keyframe at a boundary only on request. `EXTINF` is then estimated (deviation up to
  one GOP), the timestamps in the segments are correct.
- **Blu-ray in `.iso`/`.img`:** the variant names its playlist; the server lays the clips of the
  PlayItems end to end and takes the EP map of the CLPI as index (entry points of the video track with
  position and time, boundaries from 6 s). `EXTINF` is thus accurate to fractions of a frame, even at
  clip boundaries. Each PlayItem starts at the sum of the preceding lengths; audio applies per PlayItem from IN
  to OUT (a frame that starts before IN is dropped). Angles: the first (the clip of the PlayItem),
  with `?angle=2` the clip of the second; the parameter then appears in every URI.
  Not: clips without an EP map, VC-1 and MPEG-2. DVDs (MPEG-2) are not repackaged; for those there is the title stream.
  `?playlist=800` selects another playlist of the same disc image and then appears in every URI of the
  playlists; unknown `404`, not a number `400`.
- **UHD disc images and `hls_disc_image`** (server session 75, task 69, route 2): the same route carries UHD BDs, so that a
  device whose own engine cannot demux the stream from the disc image fast enough (Apple TV 4K 2017, A10X) plays via
  AVPlayer and only decodes. Video unchanged: HEVC Main10 as `hvc1` (CODECS from the hvcC, for example
  `hvc1.2.4.H153.90`), HDR10 and HDR10+ with `VIDEO-RANGE=PQ`, HLG with `HLG`; Dolby Vision profile 7 (two layers) only with
  the HDR10 base layer (the enhancement layer is on its own PID and stays out), negotiation reports this as
  `hdr_fallback` `dv7` as `hdr10`, even if the client supports DV; `dvh1` for profile 8 does not exist (UHD BDs carry
  profile 7, and without `dvcC`/`dvvC` and an RPU check the declaration would not be clean). Audio as with Blu-ray: AC-3 and AAC
  unchanged, E-AC-3 unchanged (`ec-3`, including Atmos in E-AC-3) except with an AC-3 core (then the core, offen.md 51),
  TrueHD as AC-3 core; not DTS, DTS-HD and LPCM. Languages without a matching track are missing and appear in negotiation as
  `audio_missing_hls` (`language`, `codecs`); converting is a separate step (docs/offen.md list 76). Image subtitles
  (PGS) as with M2TS: not in HLS, in negotiation `subtitle_not_in_remux`, images via `/subtitles/{track}`
  (the same timeline as HLS: seconds from the start of the playlist). Chapters via `/chapters` (likewise). Seeking: the
  segments start on entry points of the EP map, anew for each PlayItem; time continues across clip boundaries.
  Since task 69, `BANDWIDTH` is for all remuxes the peak of a segment from 2 s (bytes from keyframe to
  keyframe, everything in the container included), `AVERAGE-BANDWIDTH` the mean; previously it was the tech average
  times 1.1. Test `HLSUHDDiscImageTests` with `check/tools/bdmv_uhd.py` (the UHD test medium as M2TS in a
  UHD BD structure, not in the repo, the test generates it): 240 of 240 frames, ffprobe reads `hevc`, `Main 10`, `hvc1`,
  `smpte2084`, `bt2020`.
- **Measuring** (`cinevia-server hls-measure <file> [--playlist n] [--from n] [--segments n] [--audio] [--real-time]`): builds
  segments like the delivery (two passes, data in pieces) and reports per segment size, bitrate and
  build time, at the end throughput, CPU and peak memory; read-only. On the Pi 5 (December 11, 2026): The Odyssey UHD (74 Mbit/s on average, peak 107) and Dune (2021) with
  5 audio tracks together at playback pace 7 % and 5 % of one core, longest segment 0.7 s, none late, each
  around 65 MB; at full speed together 9.5 and 12.6 times real time. Cold index 0.3 to 0.4 s.
- **Structure (demuxed):** `master.m3u8` names `v.m3u8` (video) and per audio track a rendition
  `a<track>.m3u8` (track number as in `tech.audio`), one group and one
  `EXT-X-STREAM-INF` per audio codec. `LANGUAGE` is given as BCP 47 (`ger` becomes `de`), `NAME` is unique within the group.
- **Preselection:** Negotiation appends `languages=` to the master URL; `DEFAULT=YES` marks per group
  the first track in the first matching preferred language, otherwise the one marked as default in the MKV.
- **Subtitles (R4):** text tracks (SRT, ASS/SSA, WebVTT) as `TYPE=SUBTITLES` in group `ut`
  (`DEFAULT=NO`, `AUTOSELECT=YES`, forced ones with `FORCED=YES`), every `EXT-X-STREAM-INF` with
  `SUBTITLES="subs"`. `u<track>.m3u8` has the same segment boundaries as the video, `u<track>-<n>.vtt`
  contains every text that reaches into the section (across a boundary in both), with
  `X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000` and absolute times (the fMP4 video starts at
  MKV time 0). The server reads the texts once per track like `/subtitles/{track}` (via the cues)
  and keeps them in memory. AVPlayer (macOS 27) shows the track as a selectable subtitle and the
  texts at the right time, also across a segment boundary. Negotiation lists them in the remux with
  `mode: webvtt`; without remux, tracks the client cannot handle itself go with `mode: webvtt` via
  `/subtitles/{track}` if it reports `webvtt`. Subtitle files (tracks from 10001, since server session 40)
  appear in the remux with `mode: webvtt` (as `s<n>`), without remux with `mode: webvtt` if the client reports `webvtt`,
  otherwise with `mode: file` (original via `format=raw`) if it supports the format itself (`srt`, `ass`); plus
  `file`, `forced` and `sdh`. If it can do neither, they are missing without a limitation: a file next to the movie
  changes neither `suitability` nor the order of the offers.
- **Subtitle files next to the movie** (server session 39): `Movie (2001).srt`, `.ass`, `.ssa`, `.vtt` in the movie's
  folder, also with features between name and suffix (`Movie (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`;
  language as a two- or three-letter code, `de-DE`, or as a name like `Deutsch`/`English`; `forced`,
  `erzwungen`, `foreign`; `sdh`, `cc`, `hi`, `hoh`). The server looks into the folder when the playlists are requested (they are
  not in the catalog) and lists them after the MKV's text tracks as `s<n>.m3u8` in the same group `ut`, in
  file-name order: `NAME` from language, feature and a file marker, `LANGUAGE` as BCP 47 (absent without a language),
  `DEFAULT=NO`, `AUTOSELECT=YES`, forced ones with `FORCED=YES`, SDH with `CHARACTERISTICS` "transcribes-spoken-dialog,
  describes-music-and-sound". Segments `s<n>-<k>.vtt` as for the MKV tracks (the same boundaries as the video,
  `X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000`, times of the file from the movie start; for TS, M2TS and Blu-ray disc images
  HLS time starts at the first frame). Encoding UTF-8 (with or without BOM), UTF-16 with BOM, otherwise Windows-1252; ASS
  without override tags, `\N` as a line break. No links (they could point out of the source), no hidden
  files, at most 32 per movie and 8 MB per file; image subtitles as files (`.sup`, `.idx`/`.sub`) stay out.
  Applies to everything the remux can handle (MKV, TS, M2TS, Blu-ray disc image). Since server session 40,
  `/subtitles` and negotiation list the files too (tracks from 10001, section Chapters and subtitles).
- **Image subtitles (PGS, VobSub) stay out** (decided in server session 33, task 27 item 5):
  HLS carries subtitles only as WebVTT (text) or IMSC1 in fMP4; Apple devices play IMSC1 only in the
  text profile, the image profile is not in the HLS RFC and is no longer described in IMSC 1.2, and WebVTT
  has no image cues. An image track in the remux would therefore be seen by no target device. Clients overlay the images on the
  video themselves: `/subtitles/{track}?format=images` (schedule) and `.../images/{number}` (PNG,
  extension `subtitle_images`), in negotiation `mode: images`. Text from them would only be possible via OCR
  (`subtitle_webvtt_ocr`, open); burning them in would mean transcoding and remains excluded.
- **Segments:** boundaries at the cues of the video track (keyframes), at least 6 s. A segment
  reads the clusters from its keyframe to past the next one. Video in 90 kHz, decode times
  from the sorted presentation times, `trun` v1 with offset. Audio in its sample rate, `dac3`/`dec3`
  from the first frame, AAC with `esds` from CodecPrivate.
- **Index:** the server keeps cues and codec details in memory for the last 8 files (path,
  size, modification time). Without cues: `501` with a hint about mkvmerge.
- **Access:** if the request comes with `?access=`, all URIs in the playlists carry it along.

Measured (VM, local disk, Dune (2021) 35.9 GB, 1080p H.264, 3 AC-3 tracks): index on the first
`master.m3u8` 0.38 s, 1464 segments. Video segment in the middle 19.4 MB in 70 ms, audio segment
353 kB in 52 ms. AVPlayer (macOS 27): playable, duration 9326.6 s, three audio tracks selectable. A jump to
1:00:00 settles in under 1 s, after that time runs evenly. Test movie with B-frames: ffmpeg
decodes all 480 frames and 625/625/939 audio frames without errors; `dac3`/`dec3` match those of ffmpeg.

### HLS start under load

Server session 46 (task 40 item 2). In run 42 (GitLab on the same disk, iowait 62 %) the second
audio segment of dat-277 at the start took 11.35 s, in run 43 (iowait 58 %) the first audio segment of dat-1025 3.83 s; in the middle of the
run the segments stay under 2 s. Cause (derived from reading code and reports):

- **Window by window:** a segment reads its range in windows of 1 MiB, one after the other (`pread`,
  blocking). Under foreign load each window waits individually in the disk's queue (mq-deadline, GitLab
  ahead of it); a 20 MB segment means 20 such waits, and the video once more in the second pass (mostly from the
  page cache).
- **Audio from TS and Blu-ray reads the whole range:** a 0.4 MB audio segment needs the video's range plus 4 MiB
  before and after (`overlap`). After the video it is mostly in the page cache, the 4 MiB behind it are not; at the start
  the player requests video and audio at the same time.
- **Not the cause:** the read brake (it never slows delivery, and in run 42 no ingest was running), the
  video/audio order (the player chooses it), the background threads (idle). The cold index costs 2.0 to 2.3 s
  (since session 45 it survives idle time, run 43: 17 ms after 373 s idle).

**Warmup per stream** (`HLS/HLS+Warmup.swift`): a stream is file, playlist, angle and viewer (token and
peer, since session 49: otherwise two devices on the same file jumped on every request). Its warmup begins with the
first request after 20 s without a request, with a jump (segment number backward or more than two ahead) or, if so far
only master or playlists were fetched and 10 s have passed, with the next request (since session 48: in run 45
the player inherited the warmup of a master request from S71, measured 18.4 s, and got no precedence) and ends
as soon as **three video and three audio segments** each have been delivered, at the latest after **10 s**. At 6 s per segment that is
the buffer for the start and a bit more. During warmup:

| | what | why |
|---|---|---|
| Read-ahead | before its first pass every segment requests its whole range (for TS including the audio margin), during warmup also that of the next segment (`Speakable`: Linux `posix_fadvise` WILLNEED, macOS `F_RDADVISE`) | the disk gets everything at once and reads in one go, instead of queueing anew for every window; the next segment is in the page cache when the player fetches it |
| Background rests | tech data, header sums and checksums wait entirely (in steps of 0.25 s, at most 10 s) instead of continuing to read at 2 or 8 MiB/s | every background access is one more head movement before the first segments |
| Precedence over running streams | segments of other streams that are not in warmup wait before reading until the warmup is over, at most **2 s** | a running player has a buffer, the starting one has none |

Every segment requests its own range, not only during warmup: it costs nothing (the range is read anyway)
and helps every segment under foreign load. Delivery was never throttled; "without read brake" here means that during
warmup the 2 MiB/s of the background also stop. After the warmup the read brake applies as before (the stream counts
as a stream). Range streams (`/stream`) already have `POSIX_FADV_SEQUENTIAL` and the client's buffer; they stay as
they are. Reading subtitles and chapters is not part of the warmup.

Visible in `GET /metrics`: `cinevia_hls_warmup_total` (started), `cinevia_hls_warmup_measured_total`,
`cinevia_hls_warmup_ms` (the last one, until the first delivered video **and** audio segment, index included),
`cinevia_hls_warmup_ms_sum`, `cinevia_hls_warmup_ms_at_most`, `cinevia_hls_warmup_slow_total` (over 2 s),
`cinevia_hls_warmup_running`, `cinevia_hls_precedence_waited_seconds_total` and
`cinevia_background_waited_warmup_seconds_total` (part of `cinevia_background_waited_seconds_total`). In the
log, per slow warmup: "HLS warmup dat-1025 slow: 3.8 s until the first video and audio segment (longest response
a2-0.m4s with 3.8 s)". Tests: `HLSWarmupTests` (start and end, pause and jump, measurement, precedence at most 2 s and
until the end of the warmup, background rest, artificially slow disk: the range is requested before the first window,
during warmup also the next one, the content stays the same; disc image passes the hint on per extent).
Measured on the Pi in run 44 (47 ms) and 45 (27 ms, plus the inherited warmup above), both without foreign load; under
GitLab load not yet.

## Operation under load

Load test from server session 23 (task 17, item 3) against the release build on the Mac (8 cores, TLS,
loopback, files in the page cache) with `check/tools/load_test.py`:
three streams at once, plus `GET /api/v2/titles?limit=100` and `GET /api/v2/server` every 0.5 s, RSS every second.

- Range stream 1: Blade Runner 2049, Blu-ray MKV (H.264, DTS), 36.6 GB, 64 MiB per request starting at 1 GiB.
- Range stream 2: Gattaca as a converted DVD variant (`convert_video`, H.264 and AC-3, 1.77 GB),
  same pattern, restarting from the beginning at the end of the file.
- HLS: The Loved Ones, Blu-ray disc image (21.5 GB, remux from M2TS with EP map), master, media playlist,
  then all 805 video segments one after another (15 to 25 MB each).

| Run | Range 1 | Range 2 | HLS | `GET /api/v2/titles` median / p95 / max | Ingest of 20 new MKV |
|---|---|---|---|---|---|
| no streams | - | - | - | 2.1 / 3.9 / 11.5 ms | 2 s |
| three streams, 60 s | 1097 MB/s | 1181 MB/s | 316 MB/s (16 segments/s) | 2.5 / 8.5 / 12.0 ms | - |
| three streams, 110 s, ingest after 60 s | 1326 MB/s | 1421 MB/s | 305 MB/s | 2.4 / 5.1 / 29.0 ms | 9 s, "throttled: 20 files" |
| Range only, 45 s | 1550 MB/s | 1613 MB/s | - | 2.3 / 4.3 / 11.4 ms | - |

`load` in `GET /api/v2/server` reported `stream_running: true` during all runs (every query), `catalog_ms` 0
to 1. The request limit does not kick in: media do not count, and catalog queries stayed below 20 per
second.

**What this means for the Pi:** The server is not the bottleneck. Locally it delivers over 1 GB/s per Range
stream and about 300 MB/s for an HLS remux; on the Pi the limits are the network (gigabit, 112 MB/s for all three
streams together, offen.md 4) and the RAID (175 MiB/s read). Under load the catalog answers as fast as without
(median 2 to 3 ms, outliers up to 30 ms when ingest is writing at the same time).

**Ingest under load:** `stream_running` only throttles reading the technical data of new or changed
files: after each file, a pause as long as the read, at least 0.2 s. Ingest therefore progresses at no less
than half speed and does not starve, even when streaming without pause: 20
new MKV in 9 instead of 2 s (5 s of that technical data with pauses, the rest header checksums and catalog). For 100 new
DVD disc images on the Pi that means roughly double the read time, at least 20 s more. Reading folders,
header checksums and the watcher are not throttled.

**Memory:** A Range stream holds at most 4 MiB of read-ahead (section Stream). Since server session 32 an HLS segment
is built piecewise (HLS/HLS+Piecewise.swift, task 26, item 2). Because `moof` at the front
states the size of every sample, the server reads the range twice in 1 MiB windows: first only times,
sizes and flags (from which it builds `moof`, the `mdat` header and `Content-Length`), then the samples, which it emits in pieces
of up to 256 KiB. Delivery (HTTP/SegmentDelivery.swift) holds at most
`readAheadMiB` (default 4 MiB) of bytes per connection that are not yet in the socket, and otherwise waits for the client (backpressure);
on top of that come the read windows and the largest frame. Audio stays in memory after the first pass (AC-3 about
0.5 MB per segment). The second pass usually reads from the kernel page cache (does not count toward RSS)
and costs the sample conversion a second time. If the file changes between the two passes,
the server drops the connection instead of sending a wrong segment. Measured (test
`largeM2TSWithSlowClient`, M2TS at 24 Mbit/s with a 10 s GOP, client at 12 MB/s): segment 32.9 MB,
at most 5.6 MB held; previously three to four times the segment (Blu-ray 60 to 100 MB per
concurrently running segment request, on the Pi run 28 about 56 MB more RSS for one segment of dat-277).
What running segment requests hold is reported by `GET /api/v2/metrics` as `memory="hls_segments"` (items =
running segment requests). The figures below were measured before this rework:

- On the Pi (musl, twentieth run, protocol/reconciliation.md): RSS before the conformance check 31 MB,
  after it 201 MB (peak 256 MB). Five HLS segments of `dat-277` (95 MB together) raised it to 394
  MB, the same five again only to 410 MB; two minutes later 307 MB, of which 42 MB `LazyFree`
  (`/proc/<pid>/smaps_rollup`), which the kernel reclaims when needed. This is not a leak: the memory
  is reused and shrinks, but after HLS requests the server needs a few hundred MB.
- On the Mac, RSS mostly measures the allocator's cache: up to 4.4 GB after 805 segments, while `heap` shows
  only 3 MB of live objects; the rest appears as "Malloc Large (empty)" or "Malloc Small (empty)" in
  `vmmap`. The Mac figures are therefore no guide to memory on the Pi.

**Caches** (server session 29, task 23, item 2). Everything the server keeps beyond a single request has a
limit; whatever it can read again at any time it releases after 5 minutes without access
(checked every minute, `Memory.idleSeconds`). `GET /api/v2/metrics` reports for each cache its items,
estimated bytes, limits and the seconds since the last access (`cinevia_memory_cache_*`
with `memory=`, docs/operations.md):

| `memory` | holds | limit | after idle |
|---|---|---|---|
| `title` | the catalog's title list for lists, search and media lock | none (one row per title, measured about 1.6 KB per title, 10,000 titles about 16 MB) | stays; dropped on every catalog change and rebuilt on the next access |
| `subtitle_tracks` | subtitle tracks that have been read (MKV, from the stream) | 8 tracks, 48 MB | empty |
| `subtitle_images` | finished PNGs of bitmap subtitles | 4 MB | empty |
| `hls_index` | index per file or playlist and angle (cues, EP map, codec details), about 40 KB per file | 8 | stays (since server session 45: rebuilding it costs seconds at startup under foreign load, docs/offen.md "Playback start under load") |
| `hls_segments` | running segment requests: read window, audio, pieces in the pipe and in the channel (nothing remains after the request) | per connection `readAheadMiB` plus a 1 MiB window and one frame | n/a |
| `disc_images` | opened file systems of disc images (descriptors, directories; not counted) | 8 | empty |
| `title_streams` | location of the parts per title stream (playlist or title, angle) | 8 | empty |
| `subtitle_files` | subtitle files next to the movie read for the HLS remux (SRT, ASS/SSA, WebVTT; at most 8 MB per file) | 8 | empty |

On disk, not in memory: the subtitle store `<data>/subtitles` (at most 512 MB,
`cinevia_memory_store_bytes{store="subtitles"}`) and the lookup images. Only during a
request: Range read-ahead of 4 MiB per stream, an HLS segment three to four times over (above), the export up to
three times its size, the readers' read buffers (MKV 1 MiB, PNG encoder 512 KB), request bodies 64 KB
(images 2 MB, uploads in 8 MB blocks, web files up to 16 MB). Events: the last 5000 or
10 minutes for `Last-Event-ID`. Plus the SQLite page cache (default, about 2 MB per connection).

Target on the Pi: permanently below 256 MB RSS with 10,000 titles and two streams. What RSS shows there is not
only what the server holds: musl returns freed pages with `MADV_FREE` (`LazyFree`, counts toward
RSS until the kernel needs them) and keeps small blocks in its groups. That is why on Linux `/metrics`
additionally reports `cinevia_memory_anonymous_bytes`, `cinevia_memory_lazyfree_bytes` and the
peak since startup (`cinevia_memory_rss_peak_bytes`, `VmHWM`); on the Mac the live heap
(`cinevia_memory_heap_bytes`), which there tracks the caches almost exactly. Twenty-sixth
run (protocol/reconciliation.md, still without this release): 31 MB after startup, 207 MB peak after
stages A and C with HLS segments, 202 MB after 5 minutes of rest.

Checking: `scripts/soak-test.py` starts its own server with a generated catalog (default 9000
movies and 1000 episodes, like `LoadTestTests`) and the given media folders, lets it run for 30 minutes
(two throttled Range streams, since server session 32 plus `--hls` HLS clients, default two, that
fetch the video and audio segments of the largest remuxable files in turn; subtitle and image requests,
catalog pages), reads
`/metrics` every 30 s, then waits out the idle period and writes a report (`--report`, Markdown and JSON).
Exit 1 if errors occurred, a cache is not empty after the idle period (except `hls_index`), or (Linux) RSS
exceeded `--limit-mb` (256). Only run it with a time limit (`scripts/time-limit 2700 python3 -I
scripts/soak-test.py ...`, header of the script).

Local soak test (server session 29, release build on the Mac):
10,013 titles, 30 minutes with two Range streams at 40 Mbit/s each (1072 ranges, 18 GB), 357 subtitle schedules
and 451 PNGs from 28 tracks (22 with images), 894 catalog pages, **0 errors**. Heap after ingest 21 MB,
under load 28 to 103 MB, following the subtitle tracks (up to 48 MB; eight small text tracks displace the
large bitmap tracks, which then come from the store on disk, 199 MB at the end). After 5 minutes without
access all caches were empty, heap 24 MB (of which the title cache), RSS 95 MB (peak 260 MB,
on the Mac mostly the allocator's cache). The run on the Pi is still pending (list for session 30).
Short run with two HLS clients (server session 32, 3 minutes, 1513 titles, media as above): 314 segments
(1782 MB) alongside the two Range streams, **0 errors**, `hls_segments` at most 4.8 MB with two running
segment requests.
Soak with a new file and checksums (server session 37, `--new-file`):
as above, plus two HLS clients over the whole 30 minutes (3106 segments, 17.8 GB), a new 36.6 GB file in a
separate source after 3 minutes (in the catalog after 75 s), findings per source and a checksum scan alongside the load: it
read at **8.00 MiB/s** (12.9 GB in 1530 s), **0 errors**, caches empty after the idle period. The first run
crashed after 19 minutes (the read brake's stream check, "Gentle ingest"), the second, with the fix, did not.

Local soak with starts and stops (server session 49, `scripts/soak-local.sh`):
30 minutes, two HLS clients with their own tokens taking turns (63 starts, 692 segments, 4.8 GB), every 5 minutes a file
moved in via the watcher and out again, a backup with check during a pause in playback, twice 3 minutes of foreign
load (two compute processes, one writer with fsync): **0 errors, 0 hangs**, RSS without growth (73.6 -> 55.4 MB,
heap 26.4 -> 3.9 MB), threads 29 to 31, open files 56 to 58, startup at most 8 ms. The first run found
a shared startup for two viewers of the same file (fixed, "Warmup per stream" above).

**Limits and recommendation:** For pure Range streams (Apple app, VLC, Kodi) 512 MB of RAM is enough. Since
HLS segments are built piecewise (server session 32), an HLS client, like a Range stream, holds only
a few MB (read-ahead, read window, one frame); the per-file index comes on top (`hls_index`). Until
measured on the Pi, the cautious rule is: two to three HLS clients on a Pi with 1 GB. Load beyond three
simultaneous streams has not been measured.

**Catalog with 10,000 titles, paths since 0.1.0** (server session 24, `CINEVIA_LOAD=1 swift test --filter
LoadTest`, debug build on the Mac, TLS, one connection, 15 requests per case, median): 9,000 movies and
1,000 episodes, every tenth title as a DVD original (ISO, MPEG-2), every 25th file missing (sidecar only).

| Path | Median | Note |
|---|---|---|
| `GET /api/v2/titles?conversion=possible&limit=50` | 4 ms | cold (title cache empty) 456 ms like every first list |
| `GET /api/v2/titles?available=false&limit=50` | 5 ms | |
| `GET /api/v2/titles?available=true&limit=50&after=s2500` | 7 ms | |
| `POST /api/v2/jobs/enqueue?probe=1` | 42 ms | 800 possible DVD titles, preview 100 (limit), creates nothing |
| `GET /api/v2/jobs/overview` | under 1 ms | empty queue |
| `GET /api/v2/metrics` | 5 ms | 73 values, 5.7 KB |
| `GET /api/v2/health` | under 1 ms | |
| `GET /api/v2/export` (version 4) | 1.36 s | 22.8 MB JSON, built entirely in memory (text, bytes and output buffer: estimated up to three times 22.8 MB during the request, not measured) |
| Ingest without changes | 1.3 s | 10,004 files, 400 of them as back again |
| Ingest with 500 moved files | 1.7 s | 500 moved (header checksum per size, index `file_size`), no title new or removed |

All queries on these paths with a `WHERE` use an index or are listed with a reason in the exception list
of `QueryPlanTests` (jobs, profiles: few rows); `GET /api/v2/metrics` counts files and jobs with
one `GROUP BY` query each over the whole table, and titles from the title cache. On the Pi roughly four to
six times slower (offen.md 56); the export is the only path above one second and runs in the pool,
so it does not block other requests. No new index needed.

## Catalog

At startup and every 10 minutes the server ingests the sources:

- one row per file (in the protocol a `Location`, `ort-<n>`);
- for every video and every disc image a **variant** (in the protocol a `File`, `dat-<n>`) of a
  **title** (`tit-<n>`). For a disc image with several titles (series disc, from the sidecar) there
  is one variant per playlist.

If a source's folder is missing (mount gone), its files, variants and titles stay and
count as unreachable (`available: false`, `available_reason: source_unreachable`,
`reachable: false`). If a file disappears from an existing folder, its variants disappear
along with the titles that no longer have a variant afterward (`title.removed`) - **unless its sidecar is
still there** (the file was moved, server session 20): then the catalog keeps it marked `missing`,
with variants, titles, progress and watchlist. The titles are `available: false` with
`available_reason: disc_image_missing`, the location `reachable: false`, the stream returns `404` with
`detail_code: file_missing` (likewise `/chapters`, `/subtitles/{track}`, HLS, `/content/` and `/title-stream`
since session 23; before that `500 file_unreadable` with a warning in the log; for subtitles and HLS since
session 25 also before the format check, previously `406`/`501`), `enqueue` lists them with `skipped_disc_image_missing`; log "... missing, the
sidecar is still there". If the file comes back to the same path, everything is as before.
If a file is still growing (copy in progress, the second look of the ingest sees a different size), its
title is `available: false` with `available_reason: being_copied` until the next ingest, unless another
variant is playable (server session 21); the catalog keeps this in memory only.
Also between two ingest runs (server session 22): if the watcher sees a file the
catalog knows with a different size (a copy is overwriting or truncating it), its title is
`being_copied` immediately (log "n files are changing size (copy in progress) ...", event
`title.changed`) until ingest sees it finished after the quiet period. The watcher rechecks changed
folders every 10 s during the quiet period; on Linux `IN_MODIFY` also reports overwriting an
existing file (at most one look per folder every 5 s). On macOS (kqueue on folders) and on
network drives (no watcher) it remains the ingest's second look. A new file the
catalog does not know yet has no title yet; it only appears once the copy is finished.
`GET /api/v2/titles?available=false` lists all unplayable titles, `?available=true` the others.
`GET /api/v2/sources/{id}` shows the orphaned sidecars (`orphaned_sidecars`, each with the titles in it,
`in_catalog`, `attached`), `POST /api/v2/sources/{id}/cleanup` (permission `maintain`, `?probe=1` only counts, MCP
`clean_up_source`) moves them to `.orphaned/` in the root of the source and removes their titles from
the catalog; titles with progress or a watchlist item stay along with their sidecar (`remains`). If
a file appears anew and has no sidecar next to it, the server retrieves its sidecar from `.orphaned/` (same
path, otherwise the same file name exactly once, both only with the same size; log "... is back again").
The server does not ingest `.orphaned/` and deletes nothing in it (old v1 name `.verwaist/`).
Where a scan could not really look, the files stay (`Catalog+Kept.swift`): a source or link target that had files and is now
completely empty (`empty`), a folder that was a mount point at an earlier scan and is none now (`not_mounted`, `meta` `kept`), a folder
or file with a read error (`unreadable`). `kept_folders` of the source names them, `available_reason` is `source_unreachable`,
`cleanup?kept=1` gives up the first two.
`GET /api/v2/sources/{id}/findings` (permission `manage`, MCP `get_source_findings`, server session 34) answers, before
cleanup, whether the file merely lives somewhere else: for each orphaned sidecar the server searches the catalog of all
sources for a file that is not missing and is now on disk as such, with the same name and the same size
(`matches: name_and_size`, suggestion `move`: back to the expected path), only the same name, or only the
same size from 1 MiB up (`name`, `size`, suggestion `recompute`: compare SHA-256 with a scan with `checksums`).
Without a candidate, `keep` if progress or a watchlist item is attached to a title, otherwise
`sidecar_orphan` (`cleanup`). `reason` is `disc_image_missing` as long as the catalog keeps titles of the file,
otherwise `sidecar_orphaned`. This path changes nothing, not even a header checksum; a candidate's header checksum is only computed
by the move during ingest. Web client: source, "Show findings".

**Repair of false doubles** (server session 57; prepared, off by default): before d17988e a reused
inode number could make an unrelated file the "double" of a missing one; its variants then hang on the unrelated file,
the titles count as available and play the wrong thing or nothing. With `doubleRepair: true` in the
configuration the server checks once (`meta` `double_repair`), during a full run over reachable sources:
a double is false if the file has no media extension (`no_media_extension`), if the variant is a disc image
and the file a video or vice versa (`other_kind`), or if the orphaned sidecar of a missing file of
a different size names exactly these titles (`sidecar_other_size`); always only if the titles are attached
to this file alone. The variants go back to the missing file (row with `missing`, path and size from its sidecar,
playlists as listed there): the titles keep their ID, progress and watchlist, are `available: false` with
`disc_image_missing`, and can be removed via `cleanup` like any missing file, or come back when the
file is there again. If there is no sidecar at the old location any more, the one next to the unrelated file (it describes the
missing one: different size, different path) becomes the anchor in the same folder under the old file name. The unrelated file is
read again and gets its own title; a sidecar with the unrelated titles next to it goes to `.orphaned/`.
Without a sidecar of the missing file everything stays as it is (warning in the log). Nothing is deleted.
Kind, technical data and runtime of the reattached variants come from the unrelated file; since server session 66 only
the container remains of the technical data, and the disc's runtime evidence (`runtime`, source `disc`) is dropped (run 60 on
the Pi: Fight Club and Sex and the City otherwise stayed `suggestion_mismatched` with the runtime of a Pacific episode); since
session 67 kind and container follow the extension of the missing file (run 61: `mkv` on an `.iso`). Where the
repair already ran with an older version, startup catches up once per version (`meta`
`double_repair_tech` "1", now "2"; log "Repair of false doubles: kind, technical data and runtime of the unrelated
files reset for n titles", n counts only titles with a change); their rows are recognized by
`changed = 0` on a missing file. The sidecars next to the missing files stay as they are.

Dry run (server session 58): with `doubleRepairProbe: true` (and `doubleRepair` off or already run)
the server writes, on the first full ingest after startup, one line per find "Probe repair: <path>: <titles>
(<reason>) would go back to the missing <source>/<path> (n bytes); ..." with what would happen to the sidecar next to it,
and a total "Probe repair: n unrelated files, m titles; nothing changed". It changes nothing, not even
`meta`. Regardless of the switch, a file does not take over titles from its sidecar that are attached to a missing
file of a different size (log "<path>: sidecar names ..., which are attached to a missing file of a different size;
titles not taken over"): otherwise re-reading the unrelated file after the repair would pick the title up again
if its sidecar of the same size stays in place (sidecars off, source read-only; on the copy of the
Pi catalog for Fight Club and Sex and the City). A copy of the missing file has the same size and stays
attached to the same title.

**Move** (server session 21): For each video and disc image the catalog keeps a header checksum (SHA-256 over
the size, the first and the last MiB; small files in full; column `file.header`, computed after
reading the technical data, recomputed when size or time changes). If ingest finds a new file
whose size matches a vanished file with variants (old path gone, source reachable),
the server computes its header checksum; if it matches (for old rows without a header checksum: the file name), the row
moves to the new path, even into a different source. The IDs of location, variants and titles
stay, and with them progress, watchlist, offset, converted variants and jobs. The sidecar moves
along and is rewritten with the new paths; if there already is one at the target, the old one goes to
`.orphaned/`. Log "... -> ...: moved", audit `file_moved` (from `server`, target the titles),
event `title.changed`. Several vanished files with the same size and header checksum (two identical
copies, both gone): no move, the server does not guess. Log "<source>/<path>: n vanished files
of the same size and header checksum, no move"; the new file is ingested like any new one, the old
rows stay with their sidecar as `disc_image_missing` (otherwise they go as before). Manual remedy: bring one of the
copies back, or merge the new and the old title as duplicates (MCP
`decide_duplicates`) and clean up the orphaned sidecar. Decided this way in server session 22
(list 22, item 5: the log is enough, the case is rare). Hard links stay one title as before; if a link is copied to another disk, the
copy takes the link's sidecar along and so stays attached to the same title.

**Move to another disk** (server session 62, task 56, item 3; customer procedure in operations.md, "Disk full:
moving to a second RAID"). Three cases; in all of them ID, progress and watchlist are kept:

- **Old and new source are both configured**, and the files move from one to the other: move via the
  header checksum as above, also across sources.
- **The source is replaced in the configuration** (old disk out, new disk in, one restart): the rows of the old
  source count as vanished because their source no longer exists; the files of the new source take them over
  via the header checksum (previously the move required the old source folder to still be reachable, and otherwise created
  everything anew). This also works without sidecars (`"sidecars": false`).
- **Gone first, back elsewhere later** (moved before the new disk was a source; away for days): the
  server sees the files disappear and removes their titles once the sidecar is gone too. Since session 62 it puts such titles
  into the **store** (`title_store`, `progress_store`, `list_store` in the catalog): ID, name,
  progress per profile, watchlist items, for 365 days. If a sidecar later names the same ID **with
  the same name**, the title is recreated with that ID and gets both back (log "tit-12 (name) is
  back again: ID kept, progress restored, watchlist restored"). If the name does not match (sidecar of another
  server, the same number by chance), there is a new ID as before, and the store is left untouched. Afterward the
  progress applies to the title, no longer to a particular variant. This case needs the sidecars;
  without them a file that comes back after removal is a new file. The store lives in
  `catalog.sqlite` and is therefore in the daily backup; `GET /api/v2/export` does not include it.

The server deletes and moves nothing in the sources while doing this. On the Pi (November 12 to 14, 2026) the third case hit the
version before this change: 99 titles came back with new IDs (protocol/reconciliation.md, run 57).

**Follow-up for IDs that vanished before the store existed** (server session 63, task 57, item 2;
`Catalog+FollowUp.swift`, `cinevia-server follow-up --file <export> [--probe]`). The store only knows what has left
the catalog since it was introduced. For older cases the follow-up transfers once, from an older
export of the same server (`export`, `GET /api/v2/export`, or `export.json` from a backup of that time), whatever was attached to the
vanished IDs, onto today's titles of the same files:

- **Considered** is only a title of the export whose ID no longer exists in the catalog. An export from today
  or from another server with the same numbers therefore does no harm.
- **Recognized** it is by its original variants: header checksum, size and playlist (export version 4 and later);
  if the header checksum is missing in the export or in the catalog, file name, size and playlist. If both sides know a header checksum
  and it does not match, it is a different file. All hits must be attached to exactly one title of today.
- **Transferred** only with the same name, or if the old title was `confirmed` or locked (a human has
  looked at the file). A false double from back then (a suggestion under an unrelated name on the same file) passes
  nothing on and appears in the report under "not matched, although something was attached".
- **What:** progress per profile where today's title has none (today's is the newer one and stays);
  list items and offset in addition; the identity of a confirmed or locked title if today's is not
  one itself (afterward the server writes the sidecars). A profile only counts with the same number and
  the same name as in the export.
- **Today's IDs stay**; the old ones do not come back (since the reappearance, clients know the
  new ones). Check reports, separated pairs, lookup and metadata are not touched by the follow-up; for those there is
  `import`.
- `--probe` computes everything in one transaction and rolls it back (also runs alongside the server). Without `--probe`
  the command requires the data directory lock, i.e. a stopped server. A second run changes
  nothing. The command does not ingest any sources and does not ask anyone on the network.

**Hard link only with the same size** (server session 56): a double (column `node`, `dev:ino`) only counts with
the same size, and moving the variants of a vanished file to its double only with the same size and
time. The file system reuses the inode number of a deleted file; on the Pi this is how a new Blu-ray disc image
(48 GB) got the four episodes of a deleted DVD ISO (8.1 GB). Likewise the server does not take over a sidecar whose
`file.size` does not match the file (log "<path>: sidecar describes a file with n bytes, this one has m; titles
not taken over"); it later rewrites it with its own titles.

**Doubles only between media files** (server session 58, task 52, item 4): a file without a video or
disc image extension (`.sha256`, `.txt`, `.json`, ...) is never a double, not even with the same number, size and time.
Neither do the variants of a vanished file move to it, nor does it become the main file of a hard link (otherwise
a video lying as a hard link next to an older `x.txt` remained a double without technical data read). On the Pi,
before d17988e, `Sol Levante (2020) - HDR10.mkv.sha256` carried seven King of Queens episodes this way; d17988e alone would only have
excluded the different size. The move via the header checksum already took only videos and disc images before.

**Links in sources** (server sessions 35 and 62, SECURITY.md "Files", `LinkRule.swift`): ingest follows
symbolic links to folders and to files. Reason: on the Pi, 25 disc image folders moved to a second RAID and left
links behind at the old location; until session 62 the server never followed folder links, so 75 files and 100 titles counted as
deleted. The rules:

- **Target inside a source:** always. The file then appears in the catalog via two paths and is one title with two
  locations (same node, like a hard link), not a second title.
- **Target outside all sources** (a second disk that is not a source): only with `linksAfterOutside` (configuration,
  default `true`), **never** into the server's data directory, a system folder (`/etc`, `/proc`, `/usr`, ...;
  the same list as for `POST /api/v2/sources`) or a folder that contains one of them, and only if the link
  is owned by **root, the server's user or the owner of the source folder**. Someone writing into the source through a share as
  a different user cannot lead the server outside this way. If everyone writes as the same
  user (Samba with `force user`), only the switch helps: `"linksAfterOutside": false` allows, as before, only targets
  inside a source.
- **Loops:** a folder link whose target is the folder itself or one above it (on the path the
  traversal came along) is not followed. Two folders pointing at each other end after one round.
- **Paths stay:** a file behind a link appears in the catalog with the path through the link
  (`breaking-bad-s01e01-e04/breaking-bad-s01e01-e04.img`). If a folder moves to another disk and a link stays at the old
  location, nothing changes in the catalog: the same rows, IDs, titles, progress, watchlist; no
  move, no re-reading of the technical data (only the node is filled in). The server writes sidecars through the link
  next to the file.
- **Target missing** (second disk not mounted, folder deleted): the files behind a folder link **stay
  in the catalog**, as with a source that is not reachable; their titles are `available: false` with
  `source_unreachable`, stream and HLS answer 503 `source_unreachable` (checked on access, not
  only on the next ingest). When the target comes back, everything is as before. Anyone who really no longer wants the files
  deletes the link. A file link without a target is treated like a missing file (`disc_image_missing`, as long as
  the sidecar is next to it).
- **Delivery:** only what lies in a source or in the target of a link followed during the last ingest, checked
  on lookup and again on the opened file. If a link is swapped after ingest (say, to point
  at the server's key), the server does not deliver (404, log "... now points to ... outside the sources
  and the followed links"); the next ingest checks it against the rules above. The followed targets are kept in
  `meta` (`linked`) and apply after a restart even before the first ingest.
- **Watcher:** it also watches the targets of followed folder links (inotify and kqueue follow the link); a
  link that is added, disappears or points elsewhere triggers an ingest like a new file. If the
  target is on a network drive, only the schedule applies there, as for any source.
- **Visible:** `GET /api/v2/sources` lists `links` per source (`SourceLink`: `path`, `target` only with `maintain` or
  `manage`, `kind` `folder`/`file`, `tracked`, otherwise `reason`: `outside`, `locked`, `foreign_owner`,
  `loop`, `target_missing`): folder links always, file links only if they lead out of the sources or were not
  followed. The log names new links once ("Source archiv: 25 links followed: ...", "... not followed
  (reason): ..."), not on every ingest. `GET /api/v2/sources/{id}/content` and `POST /api/v2/sources/{id}/scan` with `path`
  go through followed links.
- **Not through links:** cleaning up orphaned sidecars still writes only to `.orphaned/` in the source
  itself and refuses a linked `.orphaned/`; likewise `.conversions/`. An orphaned sidecar behind a
  link to another disk therefore cannot be moved (`error` in the response): delete it there by hand.
- **Under systemd:** the service may only write under `/srv`, `/mnt`, `/media` and `/run/media`
  (`ReadWritePaths`). If a target lies elsewhere, the server reads it but cannot put a sidecar there (warning
  in the log); then add the folder like a source in `cinevia-server.service.d/sources.conf` (operations.md).

On the Pi (run 57): 25 folder links in `archiv` to `/mnt/raid2/film-sicherung/archiv/<name>`, owned like the
source folder and the server (`media`). With the third source on the same folder the disc images are then one
title with two locations; without it the links alone would have been enough.

**Technical data** is read by the server from the file header; nothing is decoded.

- Matroska:
  - Container, duration, bitrate (size divided by duration), chapter count.
  - Video: codec, profile, resolution, frame rate from `DefaultDuration`, interlacing. HDR from
    `Colour`, otherwise from the VUI of the HEVC SPS; Dolby Vision from `dvcC`/`dvvC`.
  - Audio and subtitle tracks; track = Matroska TrackNumber.
- Blu-ray disc image (`.img`, `.iso` with BDMV):
  - Main movie (longest playlist) or the playlist from the sidecar.
  - Duration, chapters, `playlist` with the number of further playlists over 20 minutes.
  - Tracks from the STN; track = PID. HDR for UHD from `dynamic_range_type`.
- MP4 and MOV (`ftyp`, `moov`; also fragmented):
  - Duration, bitrate, chapter count (chapter track via `tref chap`).
  - Video: codec from the sample entry (`hvc1`/`hev1`/`dvh1` HEVC, `avc1` H.264, `av01`, `mp4v`
    MPEG-2), profile, resolution, frame rate (average from `stts`, rounded to common rates), HDR from
    `colr` (PQ, HLG), Dolby Vision from `dvcC`/`dvvC`.
  - Audio (`mp4a` with object type, `ac-3`, `ec-3`, `fLaC`, `Opus`, `mlpa`, `dts*`, PCM) and subtitles
    (`tx3g`, `wvtt`); track = `track_ID`, language from `mdhd` (MOV with Mac language codes).
- DVD disc image (`.img`, `.iso` with `VIDEO_TS`):
  - Main movie (longest title) or the title from the sidecar; `playlist` is called `title-<n>`
    (number as in the menu), with the number of further titles over 20 minutes.
  - Duration from the program chains (BCD, with frame rate), chapters, bitrate from the bytes of the cells.
  - Video: MPEG-2 (or MPEG-1), 720/704/352 x 576/480, frame rate of the standard (25 or 29.97;
    interlacing and soft pulldown from the header of `VTS_nn_1.VOB`: with pulldown
    `interlaced: false` and `movie_frame_rate: 23.976`), SDR.
  - Audio: AC-3, DTS, LPCM (`pcm`), MPEG (`mp2`) with channels and language; only the tracks
    the title uses. Track = ID in the program stream (AC-3 0x80+n, DTS 0x88+n, LPCM 0xA0+n,
    MPEG 0xC0+n), commentary tracks with `label`.
  - Subtitles `vobsub`, track 0x20+n (for 16:9 the widescreen number), forced ones marked.
  - Broken IFO: the `.BUP`. `cinevia-server disc-image <file>` shows all titles.
- M2TS: only the container (the core cannot read M2TS yet).

Limits (docs/offen.md 18):

- DTS and DTS-HD have the same CodecID in Matroska; the header reports both as `dts`. The track name
  often says "DTS-HD MA".
- Atmos and HDR10+ are only in the bitstream.
- For Blu-ray multichannel audio the channel count is missing; the STN only says "multichannel".

If the header is not readable (file still being copied or damaged), the variant is created with only the
container; the next run reads it again.

**Language codes** (Q1): audio and subtitle languages are stored in the catalog and in all outputs as
ISO 639-2/B (`ger`, `eng`, `fre`, `dut`), whatever the file carries (MKV B or T form or
BCP 47, MP4 T form, DVD ISO 639-1). Catalogs from before are rewritten once by the first startup (meta
`language_codes`). Inputs (`languages` in negotiation) may use any form;
`CineviaProtocol.LanguageCode` compares them. Exception: `LANGUAGE` in HLS is BCP 47.
### Titles and matching

A new title comes into being in one of two ways:

1. From the **sidecar** `<file>.cinevia.json` (old `<file>.mediathek.json` is still read), if there is one:
   - one title per item in `title`, with the identity taken from it; status and lock are kept,
     `origin: sidecar`;
   - if it contains a `title_id` of this server and the name matches, the variant is attached to the
     existing title.
2. Otherwise from a **suggestion** (section Matching): file name, inventory list and disc hints
   yield title, year, series and evidence; status `suggestion` or `open`, never `confirmed`.

`PUT /titles/{id}/identity` (permission `maintain`) follows the rules of the spec:

- `If-Match` with the ETag from GET; wrong: `412 etag_stale`. Without `If-Match` the last writer
  wins.
- `status: confirmed` locks (`locked_at`, `locked_by` = token name).
- A locked title only changes with `locked: false` in the same call; otherwise
  `409 title_locked`.
- A new `tmdb_id` or `wikidata_id` yields `suggestion`.
- `note` becomes an evidence item with source `user`.

Afterwards the server rewrites the sidecar next to every file of the title, in the form with a `title` list. Errors, such as a read-only source, are in the log. If the catalog is
lost, the next run restores the matches from the sidecars.

### Matching: suggestions instead of guessing

Whatever the server knows without the network becomes one `Evidence` item each (source, field, value, comparison, `matches`); the
trust follows from the evidence (docs/analyse.md section 11):

- **File name**: `Dune (2021)`, short names like `the-game` (title "The Game"), dots and underscores
  as spaces, series `S01E01-E04`, `s01e01-e04`, `S1E2`, `1x02`, whole season `S03`,
  markers `{tmdb-38541}`, `[tmdbid-…]`, `{imdb-tt…}` (set `tmdb_id` or a note, respectively).
- **Inventory list** `existing.csv` (configuration `inventoryList`, otherwise `existing.csv` in a source
  or its parent folder): semicolon-separated, columns `short_name`, `title` (old column names `kurzname`, `titel` are still read), <!-- language-check: german-data -->
  optionally `format`, `sha256`. A hit via short name = file stem or folder name (`archive/<short_name>/<short_name>.img`), otherwise
  via the same title. `sha256` is compared with `<file>.sha256` next to it (evidence `disc_id`).
- **Disc**: title from `BDMV/META/DL/bdmt_*.xml` (German before English), volume label (evidence only if
  it matches the title; abbreviations like `BDROM` do not count), runtime of the main playlist or of the file
  (evidence `runtime`, source `disc`). With a short name, the disc title wins.
- **Series from one file**: if the name names an episode range and the disc has exactly that many
  pieces of 15 to 90 minutes (without "play all" and without copies of the same content), each
  piece becomes an `episode` title with its own variant (playlist or DVD title) and evidence `episode`. Otherwise one
  `episode` title for the file ("The X-Files S01E01-E04") with a note.

Trust (0 to 1): the best title source as the base value (user 0.8, existing 0.7, tmdb/wikidata
0.6, disc 0.55, sidecar/nfo 0.5, filename 0.3), +0.1 per matching evidence item (at most 0.3),
−0.25 per mismatching one, a year +0.05. From 0.5 the status is `suggestion`, below that `open`. The
file name alone ("Mad Max Fury Road (2015)") yields 0.35 and stays `open`. The trust is
not in the protocol (`Evidence` has no field for it, docs/offen.md 30); `/review` and `check_title`
state it in the text, `candidates[].points` are the points of the external hits.

New files get their suggestion during ingest. Existing titles are rerun once per rule version
(`match_status` in `meta`, together with the number of inventory items) if no human has
touched them: not confirmed, not locked, origin `filename`/`existing`/`disc`/`wikidata`/
`tmdb`, no identifier for the movie. A series disc image is split in the process; the old title becomes the
first episode (progress stays there).

If a file is renamed (move, detected by size and header checksum), the server rereads the naming pattern: a
title no human has touched gets the suggestion from the new name (the user's notes stay,
identifier, progress and watchlist anyway); confirmed, locked and manually set titles stay as they
are. Moving with the same name changes nothing as long as the naming pattern and the inventory list item stay the
same. A suffix after the year in parentheses is dropped, with a hyphen ("(2020) - HDR10") and without ("(2020) SDR",
"(1982) Final Cut"); if an episode word follows ("Show (2004) S01E01"), it stays an episode. Rule version 5.

### Lookup with Wikidata and TMDB

After every ingest (configuration `lookup`, on by default) the server queries, for every title whose
state has changed (search text, year, kind, identifiers):

- **Wikidata** without a key: SPARQL to query.wikidata.org, search via `EntitySearch` (de, then
  en) or via a known identifier. Search texts one after another until a hit is unambiguous: the
  title without disc and variant suffix (`- disc1`, `- Kinofassung`, `Super Duper Cut`), the part after
  a series prefix (`Star Wars – A New Hope` -> `A New Hope`, 0.1 points less), with umlauts
  instead of `ae`/`oe`/`ue`; types film, feature film, animated, television and short film, animated short film, anime short film,
  television series, miniseries. Read are label, aliases, title (P1476, only in the original language P364),
  publication
  (P577, earliest year; without P577 the start P580, so series have a year too), TMDB movie (P4947), TMDB series (P4983), IMDb (P345), runtime (P2047),
  film poster (P3383, Commons, 500 pixels).
- **TMDB** only with the customer's own key: `tmdbKey` in `configuration.json` or `tmdb_key` in
  `PATCH /settings` (v3 key as `api_key`, otherwise as a read access token): details for the best hit (German
  title, runtime, poster), search when Wikidata finds nothing.

**TMDB as an optional setting** (server session 65, owner November 16, 2026: customer setting with their own key,
not built into the app). Without a key everything stays as before. With a key:

- *Poster*: the TMDB poster of the best hit takes precedence over the image from Wikidata (an image from P18 is then no longer
  rated). `poster_attribution` has `source: tmdb`, `page` https://www.themoviedb.org/ and `credit` "This product uses
  the TMDB API but is not endorsed or certified by TMDB." (required by the TMDB terms; also for attributions from
  older runs, `Catalog.images`).
- *Second runtime*: for a candidate from Wikidata its runtime stays, the one from TMDB is added as `tmdbDuration`
  (`Lookup.tmdbSupplement`). `nextDuration` compares with all of them; if only the TMDB one matches, the evidence states
  `comparison_source: tmdb` (`Lookup.durationSource`). Previously the TMDB runtime replaced the one from Wikidata.
- *Setup*: in the web client under Settings ("Movie data from TMDB") with a note on the terms
  (https://www.themoviedb.org/api-terms-of-use), a link to the key page and the credit; afterwards the key appears
  nowhere in plain text (field empty, `tmdb_key_set`). It is stored in `settings.json` (0600) in the
  data directory and thus in the backups.
- No key is set on the Pi (task 59: set nothing on the Pi).

Points per candidate: title equal 0.6 (also alias or original title), similar 0.48; year equal
+0.25, one year off +0.1, otherwise −0.3; runtime within 3 minutes +0.15, otherwise −0.15 (for
PAL DVDs at 25 frames/s also against 24/25 of the theatrical runtime: they run 4 % faster); with
TMDB identifier +0.1; series instead of movie (or vice versa) halves. The best candidate is unambiguous from
0.7 points and 0.15 ahead of the next. Then the server sets `wikidata_id` and `tmdb_id` (for
episodes those of the series), `runtime_expected`, a missing year and original title, and creates evidence
(title, year, runtime against the file with a tolerance of 180 s). Status according to trust, never `confirmed`;
it does not change locked and confirmed titles. The candidates remain for `/review`.

**Candidates with image and year** (server session 54): on a TV, candidates can only be told apart by image and year.
Every candidate in `/review` (and `open_matches`) therefore carries, as far as the
source provides it, `year`, `original_title`, `source` (`wikidata` or `tmdb`), `points`, `image` and
`reasons`. `image` is a server address, `/titles/{id}/candidates/{candidate}/image` (`candidate` =
Wikidata ID, otherwise `tmdb-<id>` or `tmdb-serie-<id>`): poster from the lookup (TMDB, otherwise P3383, otherwise
P18, for series otherwise the logo P154), fetched on first request and stored in `images/` like the
title images; a client never queries TMDB, Wikidata or Commons itself. Whether it is portrait is not checked by
the server here (a landscape image is good enough for telling candidates apart). `reasons` states the points as
messages (`candidate_title_equal`, `candidate_year_different` with `year` and `expected`,
`candidate_runtime_matches` with `minutes`, `candidate_is_series` etc.). Because year (P580) and reasons are new,
the server raises the lookup version to 8: after installing, it looks up every title once
again, with new Wikidata queries (the query itself is new, the cache does not help; rate one
per second, on the Pi with about 700 titles, many of them episodes of the same series, a few minutes); until then
`reasons` are missing, `image` is already there.

**Open matches after run 52** (server session 55): of 628 titles on the Pi, 39 stayed open, in two
classes; three rules were added, the lookup version rises to 9 (after installing, the
server looks up every title once again, as with 8).

- *Several equivalent ones* (37 episodes of a series without a year): the candidate with exactly the name reached 0.7
  points, two series whose names merely begin with it reached 0.58; a gap of 0.12 was no winner. Now the
  best one is also unambiguous if it has at least 0.7, is the only one of the right kind with exactly that name (also via
  alias or identifier) and all that come closer to it than 0.15 only have similar names. It then carries the reason
  `candidate_only_match` with `count` (no silent winner). Two with the same name remain a tie.
- *Disc with inventory list* (2 disc images): inventory list in English with series prefix ("Series – Title"), disc title
  and Wikidata label in German, original title (P1476) with the episode in front or truncated. The server now compares title and
  disc evidence via `sameWork`: similar via the search texts of both sides (without
  variant, disc and medium suffix such as " - Blu-ray™", without series prefix), or the name ends with the title
  without its series prefix (at least two words, eight characters). The query also fetches the English label
  (`rdfs:label` en, otherwise `mul`; Wikidata often only lists it as `mul` now) and compares it as a name.
  A disc title that did not match the inventory matches after the lookup if the candidate (whose title evidence
  matches) carries it as a name; the evidence then compares with the candidate. During ingest, a disc title
  in any language of the disc (bdmt) counts, not only the German one.
- *Runtime*: the disc evidence is compared with the runtime of the main variant (a title with several files
  has several), without one the first. Whole numbers come back from the database as `whole`; until session 55
  such evidence failed and every run appended another one from the variant.

Measured locally on copies of `/review` and `/titles` from the Pi (server session 55): open 39 -> 1 (that one needs
the English label, which the copy does not have; expected on the Pi: 0), no confirmation, new winners only the
one series (37 episodes open, the series has 37 episodes), trust higher for 48 suggestions, lower for
none. The runtime of the main playlist is wrong on some Blu-rays (5.2 h on three different discs
of one series): that remains counter-evidence (docs/offen.md, list 56).

**Runtime, original title, articles** (server session 56, lookup version 10, metadata version 2; after
installing, the server looks up every title once again):

- *Stale disc runtime*: the 5.2 h (18750.7 s) were not today's selection but evidence from the
  first ingest, when the main playlist was still the obfuscation playlist 00020 (one clip 301 times). The technical data of the
  variant has been reread since (00800, 8087.4 s), the evidence stayed. On the Pi 21 movies had such evidence (18750.7,
  15291.4, 14611.3, 14292.3, 13961.3, 13887, 13079.1 s ...); for all of them today's selection hits the movie. For
  movies the lookup now keeps only disc runtimes that match the duration of an original variant (to 0.1 s); if
  a variant has no duration, everything stays. Episodes carry the runtime of their playlist and keep it.
- *Original title by language*: P1476 often has values in many languages (Q42051: eight); the first one was taken
  (on the Pi Korean). The query takes only the value whose language matches the original language (P364 with P424 or
  P218, `LANGMATCHES`); that way it returns one row per movie instead of per language (LIMIT 1000 at 50 search hits). A
  fallback to "any" value is not possible in the same query: Blazegraph does not evaluate `FILTER` with `EXISTS` or
  `BOUND` inside `OPTIONAL` (checked on Q42051); without a matching language the original title stays
  empty. The metadata choose the same way among all values (`language` from P364), otherwise the only one. An
  original title from an earlier lookup of the same work gives way to the new one; one set by hand is not changed by
  the lookup.
  **Fallback in Swift** (server session 57): the query by identifier (Wikidata or TMDB ID, one item) additionally returns
  all values of P1476 with language and the codes of P364. If the query found no title in the
  original language, first the value whose language matches without region applies (P364 "American English" `en-us`
  against the title in `en`; `LANGMATCHES` requires the whole code), then the only value (movies without P364; also
  the same text in several languages), with several different ones none. The search stays at one row per movie.
  No new version: on the Pi (run 54) no candidate lacks an original title for this reason that would differ from the
  label.
- *Disc label without article*: "EMPIRE_STRIKES_BACK" matches "Star Wars – The Empire Strikes Back"
  (`sameLabel`: the articles the, a, an and the German der, die, das, ein, eine at the start of both sides are dropped, the rest at least <!-- language-check: german-data -->
  two words and eight characters). Only for disc titles and labels; the server still compares titles with one another
  including the article.
- *Short films*: Big Buck Bunny (Q282456) and Sol Levante (Q90691447) are only "animated short film"
  (Q17517379) and "anime short film" (Q117209498) on Wikidata, not "short film"; without these types the lookup found no
  candidate (run 53).

**Runtime with several values and another variant** (server session 59, owner November 13, 2026, lookup version 11;
after installing, the server looks up every title once again; Wikidata's responses mostly come from the
cache):

- *(a) All values of P2047*: for some movies Wikidata lists several runtimes, mostly without a qualifier (theatrical
  and longer variant; Blade Runner 112 and 116 min, Return of the Jedi 130 and 134, Lord of the Rings three). The
  rows always came, but the first one was read. Now the candidate carries all of them (`durations`, only when there are several),
  and points, reasons and runtime evidence compare with the first matching one, otherwise the nearest; that one also becomes
  `runtime_expected`. The runtime from TMDB (`duration`) still counts alongside.
- *(b) Another variant*: if the file runs more than 3 minutes, but at most 8 % longer than the nearest runtime,
  and a second piece of evidence supports the work, the runtime evidence is neutral (`matches: null`) with `hint_code`
  `runtime_other_variant` (values `minutes`, `percent`) instead of `matches: false`. Second evidence means: the title of the
  candidate matches, the year does not contradict, and in addition the inventory list's checksum (`disc_id`), title and
  year from the inventory list (the title evidence compares with the inventory, whose year is at most one off) or the
  disc label (`disc_title` matches). Shorter than Wikidata, more than 8 % longer or without second evidence
  stays `matches: false`, so the runtime still says something against namesakes.
- Reproduced from the copy of the Pi catalog (`LookupRuntimeTests`): of the 30 `suggestion_mismatched`, 6 match
  via (a) (Blade Runner, Return of the Jedi, The Hobbit, each MKV and disc image), 10 become hint (b) (Star Wars I,
  IV, V twice each, Mad Max, Savages at 7.8 %, Shaun of the Dead, World War Z), 14 stay mismatched (Deadpool 2
  Super Duper Cut at 12.6 %, Dune, the seven Lord of the Rings discs that each carry only one part, The Purge and
  Vendetta shorter, Fight Club and Sex and the City as false duplicates).

**Part discs as a sum and variant word** (server session 65, owner November 16, 2026, lookup version 14; after
installing, the server looks up every title once again, Wikidata mostly from the cache):

- *Parts of one variant*: movies whose file names differ only in a part marker at the end (`disc1`/`disc2`,
  `Disc 1`, `Teil 2`, `Part A`, `CD-2`, `DVD 1`; parts 1 to 9 or a to d) and that carry the same title and the same year
  are parts of one variant (`Lookup.partSpec`, `Catalog.partGroups`). Per part the first file counts (MKV
  and disc image of the same part only once), and only from two different parts. If the file alone does not match, the
  runtime evidence compares the sum of all parts; if that matches, the evidence is `matches: true` with `hint_code` `runtime_parts`
  (`parts`, `minutes`), `value` stays the runtime of the file, `comparison_value` and `runtime_expected` those of the whole variant.
  If the sum is longer, the rules for another variant apply to it. Points and reasons of the candidates see the
  sum as well. The sum is part of the lookup state: if a part is added or removed, the server looks up the
  parts again. The parts stay separate titles (one title with part variants that play one after the other would be a
  protocol question). On the Pi: the six Lord of the Rings discs (two PAL DVDs each of the Extended Edition) match to within 9 to 22 s.
- *Variant word*: if the title or file name contains a word for a longer variant (Extended, Director's Cut, Super
  Duper Cut, Langfassung, Unrated, Uncut, Final Cut, Ultimate Cut/Edition, Special Edition, erweiterte Fassung, Redux;
  `Lookup.variantWords`), 25 % instead of 8 % applies for the hint `runtime_other_variant`. The second evidence is still
  required. If the word carries the hint (more than 8 %), `hint_values.variant` names it. On the Pi: Deadpool 2 Super Duper
  Cut (12.6 %).
- Expected on the Pi after installing: `suggestion_mismatched` 13 -> 6 (the six discs and tit-40 become matching or
  a hint; remaining are Fight Club and Sex and the City until the duplicate repair, Dune 1984, Purge, Vendetta twice).
  Tests: `LookupPartsTests`.

Cache `lookup.sqlite` in the data directory: responses 30 days, failures 1 day,
images 180 days in `images/`. Rate: Wikidata one query per second, TMDB 10 per second, images 5;
after `429`/`502`/`503`/`504` the server waits for `Retry-After` (otherwise 10 s) (at most two retries) and doubles the
interval for that host (up to 8-fold).
A timeout (SPARQL 65 s) skips the title; after three errors in a row the run ends, the
next one continues. Own HTTP client on swift-nio and swift-nio-ssl (no further
library), certificates checked against the system roots, `User-Agent: Cinevia/<version>
(Medienserver; <lookupContact>) swift-nio/2` per the Wikimedia policy (contact from the
configuration, without one https://github.com/cinevia-app/cinevia). A 200 response only counts with
complete JSON (and a matching `Content-Length`): otherwise up to two retries with a pause,
then an error with status, Content-Type, length and start of the body in the log, and nothing goes into the
cache; an invalid item already stored is fetched again. Error statuses appear
in the log with the start of the body ("Wikidata responds 403: <!DOCTYPE html>..."). The TMDB key never appears in the cache key.

On the Pi (November 8/9, 2026, second instance on a copy of the catalog, `sidecars: false`, 1030 files,
290 items in the inventory list): 474 untouched titles re-suggested in 8 s, series disc images
split (House, Game of Thrones, The King of Queens, American Horror Story, The X-Files, The Fall Guy,
Misfits, Der Tatortreiniger): 862 titles. Lookup over 859 titles in 1.5 min with 54 <!-- language-check: german-data -->
fetches (the rest from the cache): 200 of 222 movies and 630 of 640 episodes with a
Wikidata identifier, 851 `suggestion`, 10 `open`, no mismatching title evidence; 80 titles with
a differing runtime (mostly another cut, e.g. Blade Runner Final Cut, Deadpool 2 Super
Duper Cut). Without hits, among others, Insidious Chapter 3, The Purge - Anarchy, Heat (1995), Control (2004),
private recordings. Posters for only 6 titles: Wikidata rarely lists film posters (P3383); with
`tmdbKey` they would come from TMDB. MCP against this catalog: `open_matches`, `check_title`,
`set_match` (-> `suggestion`), `confirm_match` (-> `confirmed`, locked) passed.

### Backdrops

In addition to the poster, each title and series has a landscape image for detail pages and TV interfaces:
with `tmdbKey` the TMDB backdrop (`w1280`), otherwise Wikidata P18 if it is at least 4:3 wide. Whether P18 is
landscape only the image itself tells: the lookup fetches it once into `images/` for that (from where
it is later also served) and reads width and height from the header (JPEG, PNG, WebP,
`ImageDimensions`). Portrait or not fetchable: no backdrop, the next lookup tries
again. Only an address that works is stored (column `backdrop` in `lookup` and
`series_lookup`), so `Title.images.backdrop` and `Series.backdrop` name the path only if
the image exists. An episode without its own inherits the backdrop of its series, as with the poster.

**Posters only in portrait** (since server session 15, docs/offen.md 60): a poster from Commons (P3383, the
fallback P18 and for series the logo P154) is likewise fetched once by the lookup and taken only if
it is taller than wide. A landscape P18 (The X-Files and others, 500 x 375) is thus only a backdrop;
the title then has no poster, and the client shows its own placeholder instead of cropping a landscape image
to portrait. TMDB posters are always portrait. If Commons does not respond during the lookup, the poster stays
in place unchecked. For this the lookup version has risen to 7 (titles) and 3 (series):
after the update the lookup runs once over all titles and series (on the Pi about 520
queries to Wikidata, the images mostly come from `images/`).

**Poster from the candidate image** (server session 60, task 54 item 2, finding 17 of the app): on the Pi 7 of
632 titles had a poster, because Wikidata rarely lists a film poster (P3383) and a landscape P18 or a logo does not become
a poster under the rule above; on the Apple TV five of six tiles in "Continue watching" stayed empty. If a title has neither
a film poster nor a thumbnail, `GET /titles/{id}/images/poster` now returns the image of the match candidate: the
candidate from the lookup with the same Wikidata ID (without one, the same TMDB ID of a movie), only for `suggestion` or
`confirmed`, and only if it has an image (poster, otherwise logo, like `/titles/{id}/candidates/{candidate}/image`;
the same `images/` cache). Order: film poster from the lookup, poster of the series (episodes), thumbnail,
candidate image. Additive in the protocol:

- `Title.images.poster_origin` and `poster_origin` of the title list (`TitleSummary`): `lookup`, `series`,
  `thumbnail`, `candidate`. A client that crops tiles to portrait should show `thumbnail` and `candidate`
  fitted (often landscape or a cut-out logo). Older clients only see `poster` and show the image as they did
  the landscape thumbnail before.
- `Title.images.backdrop_attribution` (`ImageAttribution`, since server session 66, additive): only alongside `backdrop`.
  For the TMDB backdrop `source: tmdb` with `page` and `credit` as for the poster; from Commons the attribution of the
  title's candidate for the same file (license, author; for episodes usually the candidate of the series), otherwise only `source:
  commons` and `page` (file page, where the license is stated). `GET /titles/{id}` does not query anything for this.
- `Title.images.poster_attribution` (`ImageAttribution`): `source` (`commons`, `tmdb`, `converter`), `page` (Commons
  file page), `license`, `license_url`, `author` (plain text). The lookup fetches the attribution for the image of the
  match candidate once from Commons (`imageinfo` with `extmetadata` LicenseShortName, LicenseUrl, Artist;
  cached like the Wikidata responses, 30 days); `GET /titles/{id}` never queries itself. Lookup version 12:
  after installing, the server looks up every title once again (Wikidata mostly from the cache, plus one
  query to Commons per title with a Commons image, at a rate of 0.2 s). Until then the candidate image only has `source:
  commons`. The attribution does not change the title's `ETag` (like `poster`).

**Rating the image source** (server session 64, task 58 item 2, finding 19 of the app): on the Apple TV, Shaun of the
Dead showed a trade-show photo as its film poster. Wikidata P18 is "some image of the item", not a poster: of the 21 images from P18
that the Pi showed as posters on November 15, 2026, 11 were photos or unrelated (cosplay at a convention, premiere, festival,
filming location, bus advertising, theme park, studio tour, a screensaver for The Matrix) and 10 were posters or wordmarks.
Since lookup version 13 the order for the match candidate is **P3383 (film poster), P154 (logo), P18 only if
it fits the work** (`Lookup.imageVerdict`, `Lookup.rated`):

- For an image from P18 the lookup asks Commons for categories and description (the same query as for the
  attribution, two more fields; no additional request).
- **Photo** (`image_photo`): a category names a camera, Flickr, cosplay, premiere, festival, convention, filming location,
  studio tour, museum or advertising (`Lookup.photoWords`). A photo stays a photo even if its name says
  "Poster".
- **Poster**: without a photo marker, categories, file name or description name a poster (`poster`, `plakat`,
  `affiche`, `locandina`). Counts like P3383: in portrait it becomes the film poster (`lookup`), otherwise the candidate image.
- **Wordmark**: they name a logo or title card (`logo`, `title card`, ...). Only applies if the candidate has no logo
  from P154 (otherwise the logo).
- **Otherwise** (`image_without_reference`) and if Commons does not respond during the lookup (`image_unchecked`): no poster from
  this image. If the candidate has a logo (P154), the title shows the logo (`candidate`); otherwise it has no poster,
  `GET /titles/{id}/images/poster` responds `404 no_image`, and **`Title.images.poster_reason`** states the reason
  (additive; only without `poster`, only for `suggestion` and `confirmed`). Better no poster than a wrong one: the client
  shows its placeholder.
- The aspect ratio does not turn a photo into a poster (the trade-show photo was 3:4 portrait); as before it only decides
  whether a poster appears as `lookup` (portrait) or fitted as `candidate`.
- Images of the other candidates (review list, `/titles/{id}/candidates/{candidate}/image`) and the backdrop stay
  unrated: there the image helps with choosing, and a landscape image of the work is wanted, respectively. Series: the same rule
  for the poster of the series (series version 4).
- `image_unchecked` stays until the title's next lookup (new version, changed match).
- **Expected on the Pi after the next install** (computed from the 88 images of November 15): the server looks up every
  title once again; `lookup` 7 -> 4, `candidate` 81 -> 75, **9 titles without a poster with `poster_reason`** (`image_photo`
  5: Deadpool 2 twice, Monsieur Claude twice, World War Z; `image_without_reference` 4: Matrix Reloaded and Revolutions
  twice each); 7 titles switch from the photo to the logo (Shaun of the Dead, Deadpool, Gravity, Avatar, Inception, The Matrix
  twice). Tests: `ImageVerdictTests` (the Pi's images as examples, the whole path over HTTP).

Since server session 61 the web client shows the poster on the title page, `candidate` and `thumbnail` fitted
instead of cropped, and below it the image attribution (author, license, source with links); the example server returns
the same in the demo catalog (CineviaMCP/Readme.md). On the Pi with 2a5276d (run 56): 81 movies with `candidate`, all 81 with
author, license and page.

Without any image on Wikidata (on the Pi Running Man, Arbitrage) it stays at `404 no_poster`; film posters would be available with
`tmdbKey` (docs/offen.md, list 61). On the copy of the Pi catalog from November 13, 81 movies get such an image this way,
among them Blade Runner 2049 (logo), both Dunes (logo) and Sol Levante (title card).

### Metadata per title

At the end of every lookup the server fetches metadata for titles with a Wikidata or TMDB ID whose version
is missing or whose IDs have changed (table `metadata`: version, record as JSON in de and en,
timestamp). On the first start with this table this affects all existing titles (one-time
catch-up), at most 200 per run; the next run continues.

- **Wikidata** (one SPARQL query per 8 items, `Lookup.metadataSparql`; series with many cast members make the response large, 25 items yielded up to 1 MB on the Pi): genres (P136, name
  de/en, Q-ID), director (P57), cast (P161, at most 10: series ordinal P1545 up to 10 first, then those with
  a character as item P453 (for series the main characters; guests usually only have the character name P4633),
  then the rest, each by sitelinks), runtime (P2047 in minutes), release (P577: earliest day-precise date if it
  lies in the earliest year, otherwise only the year), original title (P1476), IMDb (P345), FSK (P1981, level
  from the label "FSK 12"), original language (P364/P219, ISO 639-2/B), description de/en.
- **Episodes**: genres, cast, director, FSK, language and description from the series, as far as the episode
  has none of its own; episode title and description via season (P179 with P1545) and episode (P4908
  with P1545), one query per episode.
- **TMDB** only with `tmdbKey`: `/movie/{id}` or `/tv/{id}/season/{s}/episode/{e}` in de-DE
  and en-US for plot (`content`), rating, episode title and description.

All fetches go through the lookup's cache and rate limiting (30 days, backoff on 429/5xx);
if Wikidata fails, the run stores nothing and the next one tries again. Without IDs (for example
after the match has been removed) it deletes the title's metadata.

`GET /titles/{id}` returns `metadata` in one text language: `language=` (de, en, ger, eng, deu, de-DE),
otherwise `Accept-Language`, otherwise de; if a text is missing there, it comes from the other one (`Vary:
Accept-Language`). The ETag carries the time of the metadata and the language
(`"tit-1-v3.m1762700000-en"`); `If-Match` when changing the identity accepts it like the ETag of the
identity. `GET /titles` only has the summary: `genres` (families, see below), `runtime`
(metadata, otherwise `runtime_expected`), `year` (identity, otherwise from the release date).

**Genre families.** Wikidata lists film and series genres separately and at a fine grain ("drama television series",
"drama film", "crime drama film"), some without a German label ("fantasy television series"; on the Pi
93 genres for 556 titles). The server groups them into 18 families following TMDB's genre list
(Action, Adventure, Animation, Documentary, Drama, Family, Fantasy, History, Horror, Comedy,
War, Crime, Music, Mystery, Romance, Science Fiction, Thriller, Western), names de/en always in the
requested language; genres without a family appear under `other` with their name from Wikidata.
Matching first via the table `GenreFamilies.match` in the protocol package (Q-ID -> families,
also several: action comedy), otherwise via word rules on the name ("horror", "comedy", "crime"
...); page `protocol/genre-families.md`. The detail view has the genres from Wikidata (`genres`,
`genre_ids`) and the families (`families` with `id`, `name`); the summary names the families and
then the genres without a family. The server computes the families when building the title list from the
stored genres; a new table takes effect without a new lookup.

### Check reports

`GET`/`PUT /titles/{id}/check-reports` per the spec: table `check_report`, per
variant, model, software and version the newest one (`CheckReport.key`), `400` on
`CheckReport.conflict` or a foreign variant, afterwards `title.changed` and a new version of the
title. `last_check` in the title is the newest report; MCP tool `get_check_reports`.

### Messages

Texts the server generates have a stable code with values (`Message` in the protocol package,
list in protocol/messages.md, written by `CineviaProtocol/scripts/messages.py`): next to
`detail` (errors) there is `detail_code`/`detail_values`, next to `text` (reasons, suggestion) `text_code`,
next to `reason` (review list, duplicates) `reason_code`, next to `value` of an evidence item from the server
`value_code`, next to `message` of a job `message_code`, in `fields[]` `message_code`. The
text stays and is generated from the same template. Errors without a finer message have `detail_code` =
`code`. Not included: texts of the MCP tools (read by models, not clients) and messages that a
converter sends itself. `MessageTests` checks that every code in the source has a template.

### Search

`GET /titles?search=...` and MCP `search_titles` (since server session 30 a building block for server and
example server: `TitleSearch` in CineviaProtocol). A normal form is kept ready per title (in the
title list, renewed with it); a query only compares.

- **Normal form:** lowercase, accents removed, umlauts folded to the base vowel and "ae", "oe", "ue" likewise
  ("Müller" = "Mueller" = "Muller"), "ß" = "ss"; punctuation separates words; articles (der, die, das, <!-- language-check: german-data -->
  den, dem, des, ein..., the, a, an, le, la, les, l, un, une, el, los, las, il, lo, gli, i) are dropped <!-- language-check: german-data -->
  as long as another word remains ("Die Hard" = "hard", "Der Herr der Ringe" = "herr ringe"). <!-- language-check: german-data -->
- **A word hits** wholly, as a word start, as a partial word from three characters ("bridge" in
  "Drawbridge") or with one typo: distance 1 from four characters (insertion, deletion, substitution,
  transposition of two neighbors), also against the start of a longer word ("termni" for "Terminator").
- **Written together** (server session 33): the whole query without spaces (year and episode taken out as filters
  beforehand) against title, original title and series without spaces, with all articles and without the
  leading one ("bladerunner", "bladerunner2049", "thedarkknight", "darkknight", "lordoftherings", conversely
  "spider man" for "Spiderman"): whole like `title` (or original title, series), as a start like
  `title_start`, from a word boundary across at least one more ("runner2049", from four characters) like
  `title_words`, with one typo from six characters like `typo`. The better of the two
  comparisons counts, on a tie the word-by-word one; abbreviations ("br2049") do not.
  Names (cast, director) wholly, as a start from three characters or with a typo; description and
  plot only wholly or as a start from three characters. Every word of the query must hit; the fields
  may mix ("matrix reeves").
- **Filters in the query:** a year (four digits, 1870 to 2100) that does not appear as a word in the title
  requires that year ("Running Man 1987" hits the 1987 version, not the 2025 one, and no
  title without a year; "Blade Runner 2049" stays a title). `s01` and `s01e02` require season and episode.
- **Order** (`match_reason`, rank): whole title `title` (0), original title (1), series (2);
  title start `title_start` (3), then original title (4), series (5); all words in the title
  `title_words` (6), original title (7), series with episode title (8); partial word `title_partial` (9 to 11);
  `cast` (12), `director` (13); `typo` (14); name with typo (17); `content` (18). On
  equal rank short titles before long ones (share of the query in the words of the field), then the
  catalog order, episodes of the same series by season and episode. Only a year or an episode as the
  query: `year`. `relevance` (0 to 1) falls with the rank. `sort=` replaces the order.
- **Fast:** words as bytes with a character mask (partial word and typo only if the characters
  can match), distance 1 linear instead of as a matrix, names and texts sorted with binary search; a word
  that hits nowhere ends the comparison for that title.

Without `search` the server sorts by title without article, then by year. The cursor (`next`, `after`)
is opaque.

Filters (all combined): `genre=` (family as ID or name de/en, otherwise Q-ID or name of a
genre from Wikidata; `other` hits titles with a genre without a family), `year_from=`/`year_to=` (four digits, titles
without a year drop out), `fsk=` (0, 6, 12, 16, 18: only titles with a known FSK rating up to that level),
`sort=` `name`, `year`, `added`, `runtime`, with `-` descending (replaces the
relevance order; titles without a value come last), `language=` for the genre names. Wrong values:
`400` with `year_number`, `year_order`, `fsk_level`, `sort_value`, `text_language`.
`GET /genres` counts the titles per family (a title once per family), most frequent first,
`other` last, and lists per family in `genres` the Wikidata genres in it with their count.

### Gentle ingest

Server session 36 (task 30, item 3). A stream takes precedence over everything the server reads in the background:
tech info during ingest, header checksums (detecting moves), checksums during a scan, and the daily backup.

**What a full run costs.** On the Pi (4 cores, RAID of spinning disks, `/mnt/raid`, 683 files in
141 folders; from the log only, server under `/tmp`):

| Run | Files with tech info | Duration | throttled (old pause per file) |
|---|---|---|---|
| Nov 9, 21:51 (re-read after an update, no stream) | 235 | 33 s | 0 |
| Nov 9, 22:31 (re-read, stream running) | 122 | 55 s | 29 |
| Nov 10, 15:37 (re-read, stream running) | 146 | 405 s | 26 |
| every start since Nov 10 (nothing changed) | 0 | 0 s | 0 |
| watcher after 60 s of quiet, one new file (Nov 10, 21:15 to 21:23) | 1 | 0 to 1 s (with header checksum) | 1 |

**A run without changes writes nothing** (server session 42). Previously every run marked every row of the
`file` table to say it had seen the file (`watched`; deletion, duplicates and moves depend on it), and so
rewrote the whole table every ten minutes: 40 KiB per run with 123 files. Now it compares first
(`Catalog.ingestUnchanged`): if every file found is already recorded with the same size, time and inode, missing
files stay missing (sidecar still present), there is no move and no row of a removed source, then the run ends
without a transaction. `last_seen` of the locations still names the last run (from memory, per source). When in
doubt, ingest runs as always. Test `ingestWithoutChangeWritesNothing`; operations.md "What the Pi writes".

A run without changes is therefore only a `stat` per file (under one second for 683 files); the only expensive part
is reading tech info, and above all for disc images: many small reads scattered across the file (UDF, MPLS, CLPI, the
start of the first clip or VOB), which on a spinning disk means head movements. Locally (Mac, SSD, debug build,
`CINEVIA_MEASURE=1 swift test --filter IngestCostTests`, test media and two disc images as APFS clones):

| File | Size | Reads | read | Time (SSD) | Wait during a stream (calculated) |
|---|---|---|---|---|---|
| Blu-ray disc image (`the-loved-ones.img`) | 20 GB | 180 | 8.3 MiB | 9 ms | 7.9 s |
| DVD disc image (`gattaca.img`) | 4.2 GB | 27 | 8.2 MiB | 8 ms | 1.5 s |
| M2TS (test media) | 8 MB | 2 | 8 MiB | 6 ms | 0.8 to 0.9 s |
| MKV (test media, 2 to 16 MB) | | 1 | 64 KiB | under 1 ms | 0 |

Ingesting all 8 files took 0.08 s (plus header checksums: 16 MiB in 16 reads), a second run without changes
0.001 s; SHA-256 in a release build 307 MiB/s (4 GB in 13 s, SSD). On the Pi's disk every read costs a
head movement (around 10 ms): a Blu-ray disc image thus needs just under 2 s of pure disk time, which matches 2.8 s per
file in the run of Nov 10. For checksums on the Pi the disk is probably the limit (around 100 MB/s sequential); SHA-256 has not
been measured there; 1 TB thus takes just under three hours, during a stream at 8 MiB/s a good 34 hours (which is why
the scan with checksums belongs in the night window).

**Decision: one read throttle for everything in the background** (`ReadThrottle.swift`). When no stream is running, the
server reads as fast as the disk allows (ingest should finish). When one is running (`stream_running` in
`/server`: a media request in the last 20 s), tech info, header checksums and checksums **together may use at most
8 MiB/s**, and every read that does not continue the previous one of the same file costs **an extra 512 KiB**
(head movement); a head start of 0.25 s is free. Rationale:

- Two streams at 40 Mbit/s need 10 MB/s, a UHD Blu-ray up to 16 MB/s; a spinning disk delivers around 100 MB/s
  sequentially, but manages only about 100 reads per second. 8 MiB/s and 512 KiB per seek leave the stream
  at least three quarters of the disk, and when reading disc image headers (almost all seeks) at most 16 reads per
  second.
- Until session 35, ingest waited after each file as long as reading had taken (at least 0.2 s),
  and the checksum likewise after each MiB. That throttled a large file only afterwards, and the checksum only to
  half the disk rate (at 100 MB/s that is 50 MB/s next to the stream); the run of Nov 10, 15:37 still
  took 405 s.
- A limit per kind would have allowed double the load with ingest and a checksum scan running at the same time; hence one
  bucket for everything. The rate is fixed (no setting): the target customer does not tune such things, and without a stream
  it has no effect.
- The **daily backup** only reads the data folder (`VACUUM INTO`, a few MB) and waits while a stream
  is running, for at most 3 hours (log "Backup waiting: a stream is running: GET /files/{…}/… dat-n from <address>",
  afterwards "Backup after n min of deferral (last: …)"; the request named is the one that last counted as a stream. The
  converter counts too when it fetches a bitmap subtitle track at night: if the subtitles were still running at 03:30,
  the backup starts after the running job).
- Conversion has its own rules (night window, `conversions_per_day`) and runs in the converter, not here.

Visible in `GET /metrics` (permission `measure`): `cinevia_ingest_runs_total`, `cinevia_ingest_seconds_total`,
`cinevia_ingest_last_run_seconds` (with `_tech_files`, `_throttled_files`),
`cinevia_ingest_running_seconds` (whether one is running right now, and since when), `cinevia_background_read_bytes_total{kind}`,
`cinevia_background_reads_total{kind}` and `cinevia_background_waited_seconds_total`; in the log "Ingest
throttled (stream running): n files with a pause, s s waited". Tests: `ReadThrottleTests` (rate, seek cost,
head start, end of the stream, sequential reading, ingest with and without a stream, metrics, deferral of the backup).

**Broken files only once** (server session 37, found in the soak with a new file): A file whose header cannot
be read (aborted download, half-finished copy) never got a `tech_status` and therefore showed up again in `techOpen`
on *every* ingest, across all sources. The watcher run for a single new file thus read
2001 files in the probe soak (1997 of them throttled under a stream, 133 s; the new file only arrived after 195 s). Now
the catalog remembers the state (size and modification time) of the failed attempt: same state, no new attempt until the
next start; if the file changes (copy finished), it is read again immediately. In memory, not in the
database: a restart (also after an update with a better reader) tries all of them once. Test
`CatalogTests.brokenFileOnlyOncePerStatus`.

**Crash caused by the stream question** (server session 37, soak): The read throttle kept the question "is a stream
running?" as a closure directly in a `NIOLockedValueBox`. `withLockedValue { $0 }` passes the contents `inout`; the closure
was reabstracted in the process and written back wrapped in another thunk, on **every** call of
`read`, even without a stream. After about 36,700 calls (tech info 10,025, header checksums 20,040, checksums 6,684 per
MiB) the stack overflowed when the question was called: SIGBUS "Thread stack size exceeded due to excessive recursion",
19 minutes into the soak with a checksum scan (). Fixed in
daa5cf9 (closure inside a class `Callback`, likewise the callback of the source management); test
`ReadThrottleTests.streamQuestionGrowsNotWithEveryRead` crashes with the old state (signal 10). Affected
are all builds since db17d68, including 16c69e9 on the Pi: there the crash threatens after some tens of thousands of
reads since startup (the limit depends on the thread stack size under Linux/musl and has not been measured on the Pi),
most likely during a scan with `checksums` (one read per MiB, so already at a few tens of GB);
without systemd the server does not restart afterwards.

### Stream precedence against other programs' load too

Server session 43 (task 37, item 2). The read throttle above only knew about its own stream. On the Pi, however,
other programs run on the same disk: in the 39th run a `shasum -c` over a backup (load 3.3), in the 40th GitLab
(`puma`, `sidekiq`, `redis` with `bgsave`), a `sha256sum` over a disc image and an `rsync` (loadavg 4 to 15.8, iowait
around 45 %, protocol/reconciliation.md). Two HLS clients still received everything without errors there, but individual segments only
after 2.3 s. What the server itself does in the background should then step back even further.

**Detecting high load** (version of session 43, **replaced since session 44**, see "Load pressure: own and foreign load" below; `LoadPressure`, `Background.swift`, Linux only): high from a loadavg (1 min) of **0.75 per
core** (3.0 on the Pi) or from **25 % iowait** (share since the previous measurement from `/proc/stat`), back to normal only below
**0.5 per core and 10 %**. The hysteresis keeps the throttle steady when the load hovers around a threshold. Measured
when asked (every read of the read throttle, the backup every half minute), at most every 2 s; without work in the
background nobody measures. macOS has no iowait, and the loadavg counts differently there: never high there.

**What then applies:**

| | no stream | stream running |
|---|---|---|
| load normal | unthrottled | 8 MiB/s, 512 KiB per seek (as before) |
| load high | 8 MiB/s (since session 44: **16 MiB/s**, mild level) | **2 MiB/s**, 512 KiB per seek |

In addition, a due **backup** also waits under high load without a stream, for at most 3 hours in total as before
(log "Backup waiting: the load is high").

**Low priority per thread** (`Background`): reading tech info, header checksums, checksums and the backup run
on **two dedicated threads**, no longer on those of Swift concurrency (which also run HLS segments and other
requests whose priority must not drop). Each of these threads lowers its own priority at startup:
under Linux `setpriority` to **nice 10** and `ioprio_set` to **best effort, level 7**, under macOS QoS `utility`.
`syscall` is variadic and cannot be called from Swift, so the call lives as a small function in the existing
C header `Sources/CSQLite/shim.h` (no new library). If it fails (container without privileges), the work continues
at normal priority, and the log and a metric say so. Not on these threads: reading header checksums when
detecting a move during ingest (2 MiB per moved file, synchronous within ingest) and ingest
itself (`stat` per file, SQLite).

Decisions (made without asking back, with reasons):
- *Throttle instead of pause:* even under permanently high load (GitLab on the Pi) ingest must finish, new movies
  should appear. 2 MiB/s with a stream means for a Blu-ray disc image (8.3 MiB of tech info in 180 reads) about 32 s of waiting
  instead of 7.9 s (calculated as in the table above); without a stream it stays at 8 MiB/s.
- *ioprio "best effort 7", not "idle":* the idle class never gets anything under permanent foreign I/O, ingest
  would stall. The I/O priority only takes effect with a scheduler that knows it (BFQ; mq-deadline and none ignore
  it); nice always takes effect and lowers the CPU time for SHA-256 and for reading the headers.
- *Dedicated threads instead of task priority:* `Task(priority: .background)` changes neither nice nor ioprio under Linux,
  and lowering the shared concurrency threads would hit the streams.
- *Fixed thresholds, no setting:* the target customer does not tune such things; 0.75 per core means one core
  stays free, 25 % iowait means the disk is already noticeably waiting.
- *No HLS precomputation to throttle:* the server builds HLS segments only on request (remux per segment, then in the
  cache); there is no work done in advance that could have waited here. Conversion belongs to the converter
  (night window).

Visible in `GET /metrics`: `cinevia_load_high` (0/1), `cinevia_load_high_seconds_total`,
`cinevia_load_high_change_total`, `cinevia_background_waited_last_seconds_total` (part of
`cinevia_background_waited_seconds_total`), `cinevia_background_reads_last_total`,
`cinevia_background_threads` and `cinevia_background_priority_lowered{kind="cpu"|"io"}`. In the log at startup
"Background: 2 threads with low priority (nice 10, I/O best effort 7)" and on every change "Load high
(loadavg 6.8 on 4 cores, iowait 48.5 %): background reading throttled, backup waiting" or "Load back to normal
(...) after n s of high load since startup". Tests: `BackgroundWorkTests` (hysteresis for load and iowait,
measurement interval, none on macOS, throttle depending on stream and load, thread priority, reading and checksum there,
backup, metrics).

### Load pressure: own and foreign load

Server session 44 (task 38, item 2). With the version of session 43, the load on the owner's Pi was considered high almost
all the time: in the 41st run (protocol/reconciliation.md) from 13:18 to the end, four hours with a single change, even though
iowait was last at 2 to 5 % and the loadavg at 2.2/1.4/1.0. Three reasons:
- The **loadavg** under Linux also counts processes waiting for I/O (state D: GitLab, the `md` threads of the RAID),
  and the server's own threads. So it measures the disk a second time (iowait already does that) and the server
  itself as well; on top of that it lags by a minute. 2.2 on 4 cores was above the off threshold of 0.5 per core.
- **iowait** applied to the whole machine, including the server's own I/O: when the server itself was ingesting, it raised its own throttle.
- Measurement happened only when asked; with no background work nobody asked, and `cinevia_load_high` stayed at the
  last state.

**Now only what other programs do counts**, each over the time since the previous measurement:

| Quantity | Source | Meaning |
|---|---|---|
| foreign CPU time | `/proc/stat` (busy = everything except idle and iowait) minus `/proc/self/stat` (utime + stime) | percent of all cores that other programs are computing on; the converter counts as foreign |
| own I/O share | `/proc/self/io` (read_bytes + write_bytes) against `/proc/vmstat` (pgpgin + pgpgout) | how much of the disk I/O comes from the server; both count when submitted to the disk, page cache hits do not, RAID copies not twice |
| foreign iowait | iowait times (1 - own share) | waiting for the disk caused by others |

Both values are **smoothed** (exponentially, time constant 20 s; the weight of a measurement depends on the
elapsed time, so it is also correct for irregular measurements), so that a single two-second burst switches
nothing. The loadavg remains information only (log, `cinevia_load_loadavg`, `/server` `load`).

**Thresholds** (fixed, no setting; the target customer does not tune such things):
- *foreign iowait on from 25 %, off below 10 %:* in the 40th run (GitLab with `bgsave`, `rsync`, `sha256sum`) 34 to 48 %,
  in the 41st (quiet) 0.3 to 5 %. From a quarter on, the disk is noticeably waiting, and the stream shares it with those readers.
- *foreign CPU time on from 75 %, off below 50 % of all cores:* HLS needs little on the Pi (3 % on average in the 40th run, remux
  without decoding); things only get tight when almost all cores are busy. 75 % on the Pi means three of four cores.
- *Hold time 60 s, only on the way back:* the switch to "normal" happens at the earliest one minute after the last change; to "high"
  immediately, as soon as the smoothed value reaches the on threshold (the stream comes first). Together with the smoothing,
  the throttle does not jump when GitLab works in bursts; a GitLab pause of about 20 s can, however, briefly yield
  "normal" (run 42: 18:39:37 normal at foreign iowait 9.8 %, 18:40:07 high again).
- Measured when asked (read throttle, backup) **and on every `GET /metrics`**, at most every 2 s.

**What then applies** (the throttle only as strong as the server's own stream needs it):

| | no stream | stream running |
|---|---|---|
| foreign load normal | unthrottled | 8 MiB/s, 512 KiB per seek |
| foreign load high | **16 MiB/s** (mild level), 512 KiB per seek | **2 MiB/s**, 512 KiB per seek |

Without a stream of its own there is nothing to protect except consideration for the other programs: 16 MiB/s is one
sixth of the disk on the Pi, a 50 GB disc image is fully hashed in 53 minutes (with the 8 MiB/s of session 43: 1 h
46 min, and that almost all the time on the owner's Pi). When a stream is running, it needs the disk; then 2 MiB/s as before. The server's own
load (the streams themselves, its own ingest) no longer switches anything: the stream is already protected by the 8 MiB/s.
The backup still waits during a stream or high foreign load (at most 3 h).

About the owner's Pi: the disks there run with **mq-deadline** (`/sys/block/sd*/queue/scheduler`, run 41). Since Linux 5.14
this scheduler knows the I/O priority classes (real-time, best effort, idle), but not the levels
within them; "best effort 7" acts there like any other best-effort I/O. What protects the stream there is the throttle and
nice 10.

New metrics: `cinevia_load_foreign_cpu_percent`, `cinevia_load_own_cpu_percent`, `cinevia_load_foreign_iowait_percent`
(smoothed), `cinevia_load_own_io_fraction_percent` (since the previous measurement); `cinevia_load_high` and
`_seconds_total`, `_change_total` keep the same meaning (now: foreign load). Log on a change: "Load high
from other programs (CPU foreign 12.3 %, own 1.0 %, iowait foreign 30.1 % (own 5.0 % of I/O), loadavg 4.2 on 4
cores): background reading throttled (16 MiB/s without a stream, 2 MiB/s with one), backup waiting" or "Load back to normal
(...) after n s of high load since startup". Tests in `BackgroundWorkTests`: own I/O and own CPU time
do not count, the loadavg does not switch, smoothing and hold time, `GET /metrics` measures again, reading `/proc`.

### Damaged files

A ripper that cannot read a sector keeps its place in the image and leaves zeros or garbage there; a remux drops it. The
movie then stutters, freezes or loses its sound at that point, and nothing else tells you. The server therefore reads every
original variant once from start to end (`Catalog+Integrity.swift`, `StreamIntegrity` in the core) and reports the places with
their playback time, so that you can read the disc again. It decodes nothing:

| File | What counts as damaged | Time from |
|---|---|---|
| Blu-ray image (playlist), M2TS | source packet without the sync byte 0x47 | program clock reference and IN of the PlayItem |
| DVD image (title) | sector without a pack header | position in the cell |
| Matroska | broken element structure, H.264/HEVC frame that is not made of whole NAL units, no video frame for more than 1 s, file shorter than its segment | block timestamps |

Not found: bit errors inside a packet whose frame is intact, and damage in MP4 and other formats (not checked, `integrity`
stays missing). Only the playlist or title of the variant is read: damage in the extras does not count, and of two episodes
on one disc only the affected one is reported. Unreadable sectors in DVD cells shorter than 3 s do not count either: that is copy
protection (decoy cells the cell commands skip), reading the disc again changes nothing.

- **Order**: newest files first, so a disc is checked right after it was ingested. One file at a time.
- **Load**: reads through the read throttle (kind `integrity`, "Gentle ingest"); while someone is watching it stops completely.
  A converter (token with `convert`, without `control` and `manage`) that fetches a movie is not playback: the check
  continues next to it at 16 MiB/s, the rate for external load. A file interrupted by a restart starts over.
- **Result**: table `integrity`, valid for size and modification time of the file. A replaced file no longer matches: the finding
  is gone at once and the new file is checked. `File.integrity` (`state` `intact` or `damaged`, `damage[]` with `from`, `to`,
  `bytes`), `TitleSummary.damaged`, filter `GET /titles?damaged=true`, progress in `GET /jobs/overview` (`integrity`).
- A file that cannot be opened or read is skipped until the next start and named in the log, not reported as damaged.
- `integrityCheck: false` in `configuration.json` switches it off.

Tests: `StreamIntegrityTests` (core), `IntegrityTests`.

## Jobs and converter

The converter is a separate program (`cinevia-converter serve`, docs/converter.md section 7).
The server never decodes: it hands out jobs, accepts results and records them as a new variant.

**Kinds** (open values of `JobKind`, not yet in the specification):

| Kind | Target and parameters | Default |
|---|---|---|
| `smooth` | `parameter.frame_rate` (24 to 120), `target.video`, `target.container` | 60 frames/s; HEVC; MP4 (that is what the converter writes, and the server reads the frame rate from it) |
| `convert_audio` | `target.audio` (required, e.g. `eac3`, `flac`, `pcm`, `aac`), `parameter.tracks` (track numbers from `tech.audio`), `parameter.channels` (1 to 8) | all DTS, DTS-HD and TrueHD tracks; MKV |
| `convert_video` | DVD disc images only (`iso`, `img`) with MPEG-2; `parameter.crf` (10 to 30), `parameter.preset` (libx264), `parameter.only_seconds` (trial, from 10) | main title of the DVD to H.264 High, CRF 18, preset chosen by the converter (Pi `veryfast`, Mac `medium`); MKV |

`POST /jobs` (permission `maintain`) needs `file_id` or `title_id`; with `title_id` the
server takes the first original variant:

    {"kind": "smooth", "file_id": "dat-7"}
    {"kind": "convert_audio", "title_id": "tit-3", "target": {"audio": "eac3"}}

Responses:

- `201` with the job; target and parameters are resolved (e.g. `parameter.tracks: [2, 4]`).
- `200` with the existing job if an identical one is already open; it is not created
  twice.
- `400` if there is nothing to do (frame rate already reached, no DTS or TrueHD track, DVD video
  already not MPEG-2: `video_already`), for `convert_video` also for files other than DVD disc images
  (`convert_video_only_dvd`) and unreadable IFO (`dvd_unreadable`, `dvd_title_missing`).

**`convert_video`** (server session 15). The server reads the IFO of the title (the variant names it
in `playlist`, otherwise the main title) and writes everything the converter needs into `parameter`:

- `dvd_title`, `duration`, `size` (bytes of the title stream), `norm` (`pal`, `ntsc`), `aspect_ratio`
  (`4:3`, `16:9`), `image` (`progressive`, `interlaced` according to the flags, `soft_pulldown` for NTSC
  at film frame rate), `frame_rate`;
- `audio`: per track `stream` (ID in the program stream, AC-3 `0x80+n`, DTS `0x88+n`, LPCM `0xA0+n`, MPEG
  `0xC0+n`), `codec`, `channels`, `language`, `comment`;
- `subtitles`: per track `stream` (`0x20+n`), `language`, `erzwungen` (this key is still written under its old German
  name); plus `color_table` (16 RGB colors from the YCrCb table of the PGC);
- `chapters` (seconds) and `sections`: byte ranges of `GET /files/{id}/title-stream` at
  VOBU boundaries, roughly every 300 s, with `start` in seconds (from the time map, otherwise at cell boundaries).

The converter only claims the job with `supports.video: ["h264"]`. The result is named `<Name>.title-N.h264.mkv`
and becomes a `conversion` variant next to the disc image; the server checks for an H.264 track when accepting it.

**Episode DVDs** (server session 16). If several episodes are on one DVD, the server splits the disc image
during ingest into one title per DVD title (15 to 90 min, identical content only once) and gives
each episode its own variant with `playlist` = DVD title. `convert_video` for an episode reads
exactly this DVD title (its own duration, chapters, sections); the result is named
`<disc image>.title-N.h264.mkv` and is attached to the episode (`derived_from` = its DVD variant). For a
whole season there is **`POST /jobs/batch`** (permission `maintain`, MCP `create_jobs`):

```json
{"kind": "convert_video", "series_id": "ser-1408", "season": 6}
```

- exactly one of `title_ids` (at most 500) and `series_id` (all episodes, with `season` only that one;
  `season` without `series_id`: `400 season_without_series`, both or neither: `400 batch_title_or_series`,
  unknown series: `404 series_unknown`); `target` and `parameter` apply to every title;
- response `BatchResult`: `items` (per title the created or already open job, in
  playback order), `new` (how many were created), `rejected` (per title `title_id`, `reason`,
  `reason_code`, `reason_values`: the same reasons as for single creation, plus `already_converted`
  for titles with a `conversion` variant); `201` if something is new, otherwise `200`.
- The batch is not an object of its own: every job stands on its own in `GET /jobs` and can be
  canceled individually.

**Enqueue all DVDs** (server session 18). **`POST /jobs/enqueue`** (permission `maintain`, MCP
`enqueue_dvds`) creates `convert_video` for every title with `conversion: possible` (DVD original with
MPEG-2, no `conversion` variant, no open job), at most `cap` per call (default
100, at most 500, otherwise `400`). The body is optional:

```json
{"cap": 250, "parameter": {"crf": 18}}
```

- Order: movies first (started ones, most recently watched first; then by year, newer first, without a
  year last; then by title), then series (started ones first, otherwise by year of the earliest episode
  and name), per series season by season in playback order. A season is not split at the cap
  (it comes in full in the next call), unless it alone is larger than the cap.
- `?probe=1` (or `"probe": true`): only count and show the order, create nothing.
- Response `EnqueueResult`: `possible` (before), `new`, `remaining` (still possible afterwards, the next call
  takes them), `movies`, `episodes`, `duration` (sum of runtimes in seconds), `title` (per title
  `title_id`, `title`, `year`, series with `series_id`/`season`/`episode`, `job_id` and `space`),
  `rejected` (as for the batch; these titles stay `possible`), `night_window` and `night_window_open`
  (if `conversionNightWindow` is set), `message` with `message_code` `enqueue_result` or
  `enqueue_dry_run`. `201` if something is new, otherwise `200`.
- `skipped` (server session 19): why DVD disc images are not included. Titles with the original on a
  disc image without `conversion: possible` (`already_converted`, `skipped_job_open` with job and
  status, `skipped_tech_missing`; `convert_video_only_dvd` for MPEG-2 outside a disc image)
  and disc image files without a title of their own, with `source_id` and `path`: `skipped_same_file`
  (hard link or identical content, counted at the other path), `skipped_not_read` and
  `skipped_disc_image_missing` (only the sidecar is still there, `episodes` from it). The preview thus explains
  the gap between the number of disc images in the folder and `possible`.
- The jobs are ordinary jobs: they wait for a converter and the night window and
  can be canceled individually. Creation reads the IFO per title (parameters, sections); with 250
  titles the call takes correspondingly long.

**Queue.** `GET /jobs` gives waiting jobs a `space` (1 = next) and
running ones a `remaining_time` (seconds, reported by the converter). Other kinds go first, by creation time.
`convert_video` after that in the order given by `conversionOrder` in `configuration.json`:

- `continue_watching` (default): first titles that were started in a profile and not watched to the end
  (most recently watched first), then by year (newer first), then by creation time. Episodes of a series
  stay together and are in playback order (season, episode): the series counts as started
  as soon as one of its episodes has been watched or started (including fully watched ones), its year is that of the
  earliest episode. Whoever is watching episode 3 thus gets episode 4 before a movie, not episode 4 after all
  movies. Without progress, movies come before series (server session 18, as with enqueueing);
- `created`: by creation time only.

`conversionNightWindow` (e.g. `"23:00-06:30"`, server local time, also across midnight) hands out
`convert_video` only within this window. Outside it, the jobs stay `waiting` with the message
`waiting_on_night_window` ("Waiting for the night window (23:00 to 06:30)"). Running ones keep computing; audio and
smoothing are not affected.

**Settings at runtime** (server session 19). `GET /settings` and `PATCH /settings`
(permission `manage`, MCP `get_settings`/`set_settings`):

```json
{"conversion_night_window": "23:00-06:30", "conversion_concurrent": 1, "conversion_per_day": 3}
```

- `conversion_night_window` and `conversion_order` as above; `conversion_concurrent`: at most this
  many `convert_video` run at the same time (across all converters); `conversion_per_day` (until 1.0.0-draft.1
  `conversions_per_day`, the old name is valid until protocol 1.0.0 with a `Deprecation` header): at most this
  many start per day, with a night window per night (the day begins with the window), otherwise from
  midnight. An interrupted job that had already started once does not count again.
  Both apply only to `convert_video`; audio and smoothing are individual jobs created by hand.
- `backup_daily` ("03:30", local time): back up the data folder daily (docs/operations.md section 10,
  `backup_keep` snapshots, default off); `last_backup` shows, read-only, the last one since startup,
  `next_backup` the next start (server session 25: a time that has already passed is only
  caught up if the setting already applied at that time and the last backup is missing or older than 24 h).
- `backup_restored` (read-only, server session 38): `snapshot`, `at` and `version` from
  `<data>/restored.json`, which `cinevia-server restore` writes; missing if never
  restored. Since then the backup also contains `sources.json`; a missing backup folder
  outside the data folder is not created (disk not mounted), docs/operations.md
  "When the Pi breaks".
- `backup_checked` (read-only, server session 44, also in `GET /server` and `GET /health`): dry run of
  restoring the newest snapshot after every backup (`Backup+Check.swift`): `restore` into
  `.check-<snapshot>` in the backup folder, there checksums, `quick_check` per database (opened with
  `immutable=1`, writes nothing) and the counts from `snapshot.json` `content` (tokens, pairings, titles,
  playback states, list items, settings, sources), deleted afterwards. `result` `ok` or `error`, one
  sentence `finding` without paths and numbers (readable without a token), `finding_code` `checksum`, `unreadable`,
  `incomplete`, `schema_new`, `no_backup` or `error`. On `error`, `GET /health` names the reason
  `backup_not_restorable`. Survives restarts in `<data>/backup-checked.json`. Tests:
  `BackupCheckTests`; checkpoint S75. Rationale (daily, location of the throwaway folder) in docs/operations.md
  "Checking the backup without manual work".
- `ingest` (read-only, server session 45, task 39, item 2): state of ingest for the web client's progress
  line. Every ingest counts (startup, watcher, schedule, scan), not only scan jobs, which used to be the only
  trace outside the log and `/metrics`. During a run `running_since`, `step` (`files`, `tech`,
  `completion`), for `tech` `tech_done` of `tech_total` and `throttle` (`stream`, `load`, `stream_and_load`;
  missing = unthrottled, from `ReadThrottle.situation()`); afterwards `last`, `last_seconds`, `last_tech`. Numbers only here
  (permission `manage`), `/server` stays without them. Source `Catalog.ingestStatus()`, test
  `ReadThrottleTests.ingestStatusDuringAndAfterTheRun`.
- `backup_folder` and `backup_keep` (server session 59, owner Nov 13: backup onto the RAID, 14 snapshots,
  setup in the browser offers the folder): the folder and the number of snapshots that currently apply (API before
  configuration.json `backupFolder`/`backupKeep`). Changing: absolute path without `.`/`..`, only on a drive
  under /srv, /mnt, /media, /run/media (macOS /Volumes), in the data folder or the folder from configuration.json,
  also after `realpath` of the parent folder (`Backup.folderSuitable`); the parent folder must exist, the last component
  is created with 0700, a probe file (`Posix.writeProbe`) reveals EROFS (systemd) or EACCES before the first run.
  Snapshots 3 to 90 (`ServerSettings.backupKeepRange`). `null` = back to configuration.json (not "off").
  `Backup.dailyStart` reads both before every backup (`SettingsStore.backupTarget`), the space watch
  follows the folder (`SpaceWatch.redirect`). Decision (15) from server session 22 ("folder and snapshots only in configuration.json") is
  thereby superseded; the set of allowed locations preserves its reason. Tests: `BackupFolderTests`.
- `subtitle_automatic` (default `true`) and `subtitle_per_day` (default 30, until server session 64 it was 10, owner
  Nov 16, 2026; `null` = no limit; server session 59): recognize subtitles automatically at night, see "Subtitles automatically at night" below. `null` is invalid for
  `subtitle_automatic`.
- `tmdb_key` (server session 65, owner Nov 16, 2026): the customer's own TMDB key, write-only; `GET` reports
  only `tmdb_key_set` and `origin.tmdb_key`, log and audit only "set". `null` turns TMDB off,
  including a key from configuration.json. Takes effect without a restart from the next lookup (after the next
  ingest; `SettingsStore.onTmdb` -> `Lookup.tmdbSet`); the lookup state names TMDB, so the
  server looks up every title once more. See "TMDB as an optional setting" below. Tests: `TmdbSettingTests`.
- Missing fields stay as they are, `null` turns off (no window, no limit), `reset: true`
  discards all values from the API. Invalid values return `400` and change nothing.
- The values apply at the next assignment and persist across a restart: the server writes them
  to `settings.json` in the data folder, and they take precedence over `configuration.json` (which, for the
  system service, lives under `/etc` and is read-only there). `origin` names per field `standard`,
  `configuration` or `api`; at startup the log says which values come from `settings.json`.
  Every change appears in the log and in the audit (`settings`).
- Waiting `convert_video` jobs give the reason: `waiting_on_night_window`, `waiting_on_concurrent`,
  `waiting_on_day_limit`.

**Queue overview.** `GET /jobs/overview` (permission `read`) for a display in the
app: `count` per status (all kinds) and `video` (only `convert_video`), `next_start` and
`waiting_on` (`night_window`, `concurrent`, `daily_limit`), `started_today`, `movie_seconds` of the
open jobs, `speed` (seconds of film per second of computing time, median of the last 10
finished ones, from `started_at` to `ended_at` with self-check; about 2.7 on the Pi), `remaining_time` (pure
computing time; running ones with their reported remaining time), `eta` (simulated with night window,
daily limit and slots: `conversion_concurrent`, otherwise as many as are running right now, at least
one; running ones keep computing past the window), `used` and `used_video` (bytes of the results),
`space_estimated` (bytes per second of the results so far times `movie_seconds`) and `free` per
source of the open originals. Without a finished conversion, speed, remaining time and end are missing.
While a conversion is running (server session 22): `running_since` (start of the one running longest) and
`next_done` (now plus the smallest reported `remaining_time`, otherwise from the speed); the
converter measures the remaining time from the finished sections of this job (docs/converter.md section 9).
`converter` (server session 33): per token that has claimed in the last 15 minutes, `name`, `converter`
(name and version), `last`, `kinds` and `missing`.

**Converter without ffmpeg** (server session 33, list 32 item 11). If the converter finds no ffmpeg, it does not
exit but waits and searches again every 5 minutes (server session 31). Since then it reports each time
with `POST /jobs/claim` and `{"supports": {"kinds": [], "video": [], "audio": []}, "missing": ["ffmpeg"]}`.
Without kinds the server answers `204` immediately (no long polling), remembers the report per token in memory
(15 minutes; after a restart empty until the next report), writes a warning to the log on a change
("Converter ... reports: ffmpeg missing") and names the converter in the overview (`converter[].missing`) and in
`GET /health` the reason `converter_without_tool`. Once it claims with kinds again, the reason is gone (log
"... has all tools again"). The converter is not a device (it authenticates with a token, not via
pairing); that is why it does not appear in `GET /devices` but in the queue overview, which the
web client shows on the "Jobs" page.
Since server session 34 the reason appears only when the converter can do nothing at all because of the missing tool
(`missing` and empty `kinds`). If it reports `missing` with kinds (only tesseract missing, draft `recognize_subtitles`,
docs/converter.md section 11), the overview shows `missing`, `/health` stays `ok`, and the log has an info line
("... reports: tesseract missing, it only takes ..."). tesseract, like ffmpeg, remains a tool of the converter, never
of the server.

**Subtitles automatically at night** (server session 59, owner Nov 13, 2026; `Catalog+SubtitlePlan.swift`). The converter
recognizes bitmap tracks (PGS, VobSub) into text tracks with tesseract (`recognize_subtitles`, docs/converter.md section 11); since then
the server creates these jobs itself, without user involvement:

- *When*: every 5 minutes within the `conversion_night_window` window, without one 01:00 to 06:00 (local time), and only if
  in the last 15 minutes a converter has reported with `recognize_subtitles` in `supports.kinds`. These jobs carry
  `parameter.automatic: true` and are only handed out within the window (outside it `waiting_on_night_window`); jobs created
  by hand go out at any time as before.
- *How many*: at most `subtitle_per_day` per night (default 30, counted from the start of the window, `null` = no
  limit, then at most 50 per step). Turn on and off with `subtitle_automatic` (default on); both in
  `GET/PATCH /settings`, MCP `set_settings`, in the web client under Settings and in `configuration.json`
  (`subtitleAutomatic`, `subtitlePerDay`).
- *Which tracks*: variants that are files themselves (not inside a disc image), per language from `subtitleLanguages`
  (only `configuration.json`, default `["ger", "eng"]`) the first bitmap track that is neither forced nor for the hard of
  hearing. None if a text track already exists in that language (embedded or as a file next to it, including a recognized one),
  and never twice: if a job already exists for the variant and track, whatever its outcome (including canceled or
  failed), the server does not create a new one.
- *Forced subtitles* (server session 71, owner Nov 26, 2026; `Catalog+Untertitelerkennung.swift`): if the stored
  file, with a known runtime (`tech.duration`), has fewer than 4 items per two minutes (`Catalog.forcedThreshold`),
  it contains only overlays (signs, foreign-language passages): the server stores it as `<movie>.<language>.forced.ocr.vtt`
  (the track is then called "forced", in HLS `FORCED=YES`), records `result: {forced: true, items: n}` on the
  job (otherwise `forced: false`; without a runtime never forced) and writes to the log "Subtitles recognized for job-.. ...
  after ... (forced: 7 items in 97 min)". Forced text tracks (embedded or next to the file) do not cover a language;
  if the first bitmap track was stored as forced, the second bitmap track of the language is next (neither forced nor
  SDH), at most this one additional track per language and variant. On the Pi the gap lay between 1.43 and 9.14 items per
  two minutes (259 tracks, docs/offen.md). Existing files are renamed by `cinevia-server subtitles follow-up [--run]`
  (`Catalog+Untertitelnachzug.swift`, only finished jobs without `result`; `--run` only with the server stopped because of
  the lock; docs/operations.md "Forced subtitles").
- *Order*: first the watch history (titles with progress in any profile, most recently watched first; the episodes
  of a started series in playback order), then the watchlist (most recently added first), then everything (newer first).
- Log "Subtitles at night: n jobs created (job-.. dat-.. track n ger, ...)" and audit `subtitle_automatic`; at
  startup "Subtitles at night: on, languages ger, eng, window 01:00-06:00". Tests: `SubtitlePlanTests`.

**Thumbnails** (server session 22). Job `thumbnail` (`POST /jobs` with the `title_id` of a
DVD title; others: `400 thumbnail_only_dvd`): the server reads the DVD title as for
`convert_video` and names in `parameter` the `second` (10 % of the runtime), the byte range of the title stream
there (`from`, `to`, 4 MiB, proportionally within the section) and `width` (600); since session 23 also `positions` with
the same details for 10, 15, 20 and 25 %. The converter crops black bars and takes the first position
that is not too dark (docs/converter.md section 10); it says which one with `?second=` when delivering, and the server
stores it with the image (log "Thumbnail for job-n ...: n bytes at 919.5 s"). It is handed out without the night window
and daily limit, ahead of the `convert_video` jobs in the queue, only to converters with `thumbnail` in
`supports.kinds` (not without `kinds`; older converters thus do not claim it). Result: `PUT
/jobs/{id}/result` with `Content-Type: image/jpeg` (up to 2 MiB, header with SOF, at most 1920 pixels
per side, otherwise `400 image_invalid`); the server stores the image in the catalog's `thumbnail` table
(the backup includes it), completes the job and responds with it. After that `GET
/titles/{id}/images/poster` delivers the image if the lookup has no poster or its source does not deliver one
(also instead of `503` when the source is unreachable); `Title.images.poster` and `poster` of the title list name
the path. If a poster from Wikidata/TMDB arrives later, it takes precedence. `POST /jobs/enqueue` with
`"thumbnails": true` (MCP `enqueue_dvds` likewise) additionally creates one for every DVD title without a poster,
without a thumbnail and without an open `thumbnail` job, regardless of `cap`; `thumbnails` in
the response counts them (with `probe` the possible ones), rejections appear in `rejected`. The export
(format 4) does not carry the images; after an import on a second server, enqueue them again.

**Stills as backdrops** (server session 73, task 67, item 1; docs/converter.md section 12). The app's new interface
relies on large landscape images. If a title has no backdrop from the lookup (TMDB backdrop, Wikidata P18 landscape, also not
via its series), the converter extracts a still from the title's own variant (job
`backdrop_image`); `GET /titles/{id}/images/backdrop` delivers it (also when the lookup source is
unreachable), `Title.images.backdrop_origin` and `backdrop_origin` of the title list name `still`,
`backdrop_attribution` `source: converter`. If a backdrop from the lookup arrives later, it takes precedence.

- *Variant*: with only `title_id`, the one with the best picture, 4K (over 1100 lines) before Blu-ray/HD before DVD, then the
  wider one (`Catalog.backgroundRank`). Possible are MKV, M2TS/TS, MPEG-PS, Blu-ray and DVD disc images; not MP4 (the
  header is often at the end) and not Dolby Vision 5 without an HDR10 base (colors). Otherwise `400 backdrop_not_possible`.
- *Parameters* (the server decodes nothing, ffmpeg stays with the converter): `source` (`/files/{id}/stream`, for
  disc images `/title-stream`), `format`, `positions` at 15, 25, ..., 75 % of the runtime, each with `from`/`to` (4K 16 MiB, HD 10,
  DVD 4). For MKV every range starts at a cluster from the cues (`Matroska.markers` of the video track) and `header`
  names the file up to the first cluster (at most 32 MiB): header and range back to back form a readable MKV.
  For transport streams and MPEG-PS proportional to the size (aligned to 6144 bytes), for DVD disc images as for the thumbnail via
  the sections of the title. Plus `width` 1920, `hdr` (`pq` for HDR10, HDR10+, DV 7/8; `hlg`), `source_width`,
  `source_height`, `duration`.
- *Result*: `PUT /jobs/{id}/result` with `image/jpeg`, at most 4 MiB and 1920 wide, landscape (otherwise `400
  image_not_landscape`); catalog table `backdrop_image` (title, image, dimensions, second, job, variant), a
  new one replaces the old one. `Location` points to `/titles/{id}/images/backdrop`, the message reads "Still 1920x800".
- *Automatically at night* (`backgroundPlan`, every 5 minutes together with the subtitle planner): within the subtitle window
  (`conversion_night_window`, without one 01:00 to 06:00), only if a converter with `backdrop_image` has reported within 15 minutes,
  at most 30 per night and 10 waiting at a time, in the subtitle order
  (watch history, watchlist, rest); never twice for the same title (a failed one does not come back on its own
  either; creating it again by hand works). Not for episodes of a series that has a backdrop. Titles whose variant does not
  work at creation time (MKV without cues) are remembered by the server until the restart (log "Still for tit-.. not possible: ...").
  Self-created ones carry `parameter.automatic: true` and are only handed out within the window; log "Stills at night: n
  jobs created (...)", audit `background_automatic`.
- Locally with three Blu-ray MKVs (Blade Runner 2049, Dune, Mad Max, each 1080p 2.39:1), 8 to 12 s each on the Mac: all three without
  black bars (1920x796/800); dark positions and an image decoded as gray were discarded. Tests: `BackdropTests`
  (server), `BackdropTests` (converter, `Tests/CineviaConverterTests`).

**Still approval** (server session 73, task 68, item 2; owner decision Dec 11, 2026: show stills only
after review, prompted by a nude scene in Blade Runner 2049). A still from the converter is `unchecked`
(column `approval` of the `backdrop_image` table); as long as it is, neither `/titles/{id}/images/backdrop` nor
`Title.images` or the title list show it; the previous fallback applies there (no backdrop). With permission `manage`:

- `GET /stills` (MCP `open_stills`): the unchecked ones, oldest first, per title `image`
  (`/api/v2/stills/{id}/image`, the JPEG even before approval), dimensions, `second`, `job_id`, `discarded`;
  `?approval=all` also the approved ones. `approval_needed` names the setting.
- `POST /stills/{id}/approve` (MCP `approve_still`): visible from now on; idempotent. Audit
  `still_approved`, log "Still tit-.. approved".
- `POST /stills/{id}/discard` (MCP `discard_still`): image gone, position recorded in `background_discarded`, new
  `backdrop_image` job as if by hand (so handed out immediately, not only at night). It uses denser positions (every 5 %
  between 15 and 75 %) and leaves out all that are closer than 30 s to a discarded one; if none is left, `job`
  is missing and `reason` says why. Audit `still_discarded`. The night planner never again creates one
  for the title on its own.
- Setting `still_approval` (`PATCH /settings`, MCP `set_settings`; default on, only via the
  API): off makes the server show all stills immediately, including the unchecked ones; on again hides them again.
- Web client: "Stills" page (`#/stills`) with a grid of the open ones and "Approve" and "Discard" for each
  (discard asks for confirmation).
- Existing data: a still stored before this version is also `unchecked` (there were none on the Pi, the
  converter there is still old). Tests: `BackdropTests` (`overHTTP`, `avoidsDiscardedDigits`).

**Formats in the title list** (server session 73, task 68, item 1): `TitleSummary` additionally names `formats` (`uhd`,
`bluray`, `dvd`; best first), `resolution` (`2160p`, `1080p`, `720p`, `576p`, `480p`) and `hdr` (kinds of all
variants except `sdr`), so that the app can show chips and badges without fetching each title. Counted are reachable variants
with video, by resolution, not by origin: over 1100 lines or from 3000 wide `uhd`, over 600 lines
or from 1200 wide `bluray` (a 1080p MKV, also 1920x800 without black bars), otherwise `dvd` (also a converted DVD). From
the title list cache (width, height and HDR are read by the same query as the DVD features). Filters `GET
/titles?format=uhd` (repeatable: any one of them) and `?hdr=true|false`, likewise in MCP `search_titles`. Tests:
`FormatListTests`.

**Logos** (server session 73, task 67, item 2). Image kind `logo` under `/titles/{id}/images/logo` and
`/series/{id}/images/logo`: the title wordmark from TMDB (`/movie/{id}/images`, for episodes and series
`/tv/{id}/images`, `include_image_language=de,en,null`), language `de`, then `en`, then none; within that the best rating,
then the largest width (`Lookup.logoChoice`). TMDB provides logos as PNG or SVG, both with transparent background; the server fetches an SVG
in the PNG size `w500`, so it always delivers PNG. Only with a TMDB key and TMDB ID; without, `404 no_image`
as before. Catalog table `logo` per TMDB entry (`movie`/`tv`, address or NULL, timestamp): filled after every
lookup (`logosCatchUp`, up to 200 per run, entries without a logo again after 30 days) and on the first request for the image;
the images themselves live in `images/` like the others (180 days). `Title.images.logo` with `logo_attribution` (TMDB with
credit), `logo` in `TitleSummary` and `Series`.

**Lists for the home screen** (server session 73, task 67, item 3): `TitleSummary` additionally names `backdrop`,
`backdrop_origin` and `logo` (for landscape "Continue watching" cards; same order as the detail view,
from the title list cache, without a query per title). "Recently added" already existed: `GET
/titles?sort=-added`. Director and cast are in `Title.metadata` as before (Wikidata P57, P161);
if they are missing there, the server takes them since this session from the TMDB credits (`append_to_response=credits` on the
German request, director from the crew, at most 10 cast members by `order`, for episodes also guest stars); without either, the
field is missing.

**Workflow for the converter.** It needs a token with `read,play,convert`, on the machine:
`cinevia-server token create --name "Converter Mac" --permissions read,play,convert`.

1. **Claim:** `POST /jobs/claim` with
   `{"supports": {"video": ["hevc"], "audio": ["eac3", "flac"], "kinds": ["convert_audio"]}, "deadline": 600}`.
   - The server hands out the oldest waiting job whose `target.video` (for `smooth`) or
     `target.audio` (for `convert_audio`) is in `supports`.
   - `supports.kinds` (server extension, docs/offen.md 25): only these kinds. If omitted, all.
   - Response `200` with the job: status `running`, `editor` = token name.
   - Nothing available: `204` after up to 30 seconds. Then ask again immediately.
   - If the converter closes the connection while waiting (exited, restarted), the server stops searching for
     it and closes it too; a job that was assigned at that very moment is immediately
     `waiting` again ("Converter was no longer connected, waiting again") instead of hanging as `running` until the
     deadline expires. Because the connection is not read while waiting, the server queries the TCP state for this
     (only `ESTABLISHED` counts; server session 51, `ClaimTests`).
   - **Confirm receipt** (server session 52): If the converter closes in the same milliseconds in which the
     response goes out, the TCP state no longer shows it. For this, the converter sends
     `confirm_receipt: true` when claiming and reports immediately after receipt with `PUT /jobs/{id}/progress`
     (`status: running, progress: 0, message: "Angenommen"`; the converter still sends this German text). If the first report does not arrive within 5 s (counted from
     the assignment; a timer on the connection's event loop, the confirmation counts when the request
     arrives, not only in the pool), the job is immediately back to `waiting` ("Converter did not confirm
     receipt, waiting again") and goes to the next claimant. Log lines: "Job X assigned to NAME (tok-N),
     deadline 600 s, receipt confirmation within 5 s" and "Job X: NAME (tok-N) did not confirm receipt within 5 s,
     waiting again and will be reassigned". If the old converter does report after all (report, result,
     reference), it gets `409 job_reassigned` and stops working: no duplicate work, no second
     result. A job with an accepted result is never put back. Metric
     `cinevia_jobs_reassigned_total{reason="not_confirmed"|"connection_closed"}` (also counts the case above).
     Without the field (older converters, third-party converters) everything stays as before: the job belongs to the converter until
     the deadline expires. Only in memory: after a server restart, the deadline applies to a pending confirmation;
     if a timer is lost, the cleanup at the next claim or listing puts the job
     back. Tests `ClaimTests`, checkpoint S78 (local, check option `--vergabe`, still under its German name).
   - `supports.kinds: []` with `missing` (converter without tool): `204` immediately, see "Converter without ffmpeg" above.
2. **Fetch the original:** `GET /files/{file_id}` (tech info, tracks) and
   `GET /files/{file_id}/stream` (range requests, so resumable).
3. **Report progress:** `PUT /jobs/{id}/progress` with
   `{"status": "running", "progress": 0.42, "message": "HEVC, 61 fps"}`.
   - Report at the latest before `deadline` expires (default 300 s); every report extends it.
   - If reports stop, the job goes back to `waiting`, and another converter can
     claim it. Reports from the old one then yield `409 job_not_assigned` (after a missing
     receipt confirmation `409 job_reassigned`, step 1).
   - If its result has already been accepted (step 4) and only `done` is missing, it becomes `done` after the
     deadline expires ("Result accepted, converter did not report afterwards"), likewise
     on `status: waiting` from the converter. It is not handed out again, and no second
     result file is created (server session 41).
   - Across a server restart a running job keeps its editor and deadline. Before
     renaming from `.part`, the server records the target in the job; if it fails between renaming and
     recording, it records the result at startup before the first ingest (variant, sidecar,
     no second title). If it was still lying there as `.part`, it stays there for the converter. Tests
     `RestartTests`, end to end `scripts/check-converter-restart.sh`.
4. **Upload the result:** `PUT /jobs/{id}/result` with the finished file as the body
   (`curl -T file.mkv`).
   - `Content-Length` is required; `Expect: 100-continue` is answered.
   - The server streams to `<source of the original>/.conversions/<Name> [60 fps].mkv`
     or `[Ton E-AC-3]` (label still in German in the code), reads the header and checks it: for `smooth` the frame rate (±0.1), for
     `convert_audio` a track in the target codec.
   - If it matches: `201` with the new `File` (`role: conversion`, `derived_from` = original,
     `label` "60 fps" or "Ton E-AC-3", tech info from the result). Plus the sidecar next to it
     and the event `title.changed`.
   - If it does not match: `400` with a reason. The file is deleted, the job keeps running; upload
     again or report an error.

   **Or as a reference**, if the converter has mounted the source (server extension,
   docs/offen.md 25): it writes the file itself as `<path>.part` into the source and sends
   `PUT /jobs/{id}/result` with `Content-Type: application/json` and
   `{"path": "Movies/Dune (2021).eac3.mkv"}`.
   - `path` is relative to the source of the original, without `.` and `..`, in the folder of the original or in
     `.conversions/`, with the extension of `target.container`, and the file does not exist yet.
   - The server checks the header of `<path>.part` as on upload, renames it and responds `201`
     with the new `File`. If it does not match, `<path>.part` is deleted afterwards (`400`).
   - The scanner never reads `*.part` files or sidecars as files.
5. **Complete:** `PUT /jobs/{id}/progress` with
   `{"status": "done", "result_file_id": "dat-12"}`.
   - Or in one step with `{"status": "done", "result_path": "Movies/Dune (2021).eac3.mkv"}`
     (optional path from protocol-3): the server accepts `<path>.part` as for the reference and completes
     the job. Errors name the field `result_path`; with any other status `400`.
   - Without an accepted result: `400`.
   - On an error, instead `{"status": "error", "message": "..."}`.

Every change of a job yields `job.changed` with `{job_id, status, progress}`.
`DELETE /jobs/{id}` (permission `maintain`) cancels waiting and running jobs.

Results carry `origin: converter` (originals `original`). Their sidecar additionally names
`file.origin` and `file.conversion`, as in protocol-3: `kind`, `source` (path of the original within the
source), `target`, `parameter`, `converter` (name of the token) and `generated_at`. The sidecar of an
original omits `origin`.

Clients see the result as a second variant under `GET /titles/{id}/variants` and choose for themselves;
negotiation comes with `/playback/negotiate`.

### Companion audio (server task 70, extension `companion_audio`)

Discs (and files) that carry only DTS, DTS-HD or TrueHD for a language get an **audio file** once: per
affected track E-AC-3 (640 kbit/s, 48 kHz; 5.1 stays 5.1, 6.1/7.1 become 5.1, mono and stereo stay as they are) in a
Matroska file next to the original. The video is never copied. Owner decision of December 13, 2026: all languages of the variant,
then automatically for all affected titles (setting `companion_audio_automatic`, default off).

**Name:** for disc images `<disc image without extension>.p<playlist>.eac3.mka` (The Odyssey: `The Odyssey (2026).p800.eac3.mka`),
for files `<name without extension>.eac3.mka`; next to it `<audio file>.check.json` with the self-check (numbers per position
and track). If the name already exists (an old, invalid audio file), the job ID is added (`….eac3.job-12.mka`).

**In the catalog** the audio file is a `File` with `role: companion_audio`, `origin: converter`, `derived_from` = variant
(`dat-…`), `kind: mka`, `tech.container: mka`. It is not a variant: the server keeps it in a separate table,
its ID lies in a separate range (from `dat-1000000001`; clients still treat IDs as opaque),
`GET /files/{id}` and `GET /files/{id}/stream` know it. It **never** appears in `/titles/{id}/variants`, in
lists, duplicates or as a title of its own. The
variant lists its tracks in `tech.audio[]` after its own, like this:

```json
{"track": 20001, "codec": "eac3", "channels": 6, "language": "eng", "label": "DTS-HD MA 5.1 (companion audio E-AC-3)",
 "file_id": "dat-2301", "derived_from": 1}
```

- `track`: from **20001**; the k-th audio track of the audio file is `20000 + k` (like `a20001` in HLS). Order, language and
  title of the tracks as in the source (STN or container).
- `file_id`: the audio file; `GET /files/{file_id}/stream` serves it via Range (`audio/x-matroska`).
- `derived_from`: track number of the source track in the same variant.
- Only **valid** audio files appear: size and modification time of the original and the playlist are the same as
  at computation time. Otherwise the tracks are missing, the server computes again (with `companion_audio_automatic`), the old file stays
  in place and counts as orphaned (like a sidecar).

**Timeline:** time 0 of the audio file = time 0 of the variant. For disc images this is the timeline of the playlist: each PlayItem
from IN to OUT one after another, clip changes without a gap, the same as `/title-stream` (time = sum of the preceding lengths +
PTS − IN), `/chapters` and `hls_disc_image`. For files the time of the container (MKV: 0). The audio file has **no
encoder delay**: no `CodecDelay`, the first block has timestamp 0 and starts with the first sample (the
converter prepends 1280 silent samples, encodes and drops the first E-AC-3 frame). Every block is one
E-AC-3 frame of 1536 samples (32 ms); runtime = runtime of the playlist, rounded up to a whole frame. A
decoder that starts in the middle of the file (seeking) needs nothing else: E-AC-3 frames can be decoded individually.

**Negotiation:**
- A client with `audio_limited` (e.g. `[dts, dtshd]`: its own DTS core decoder) gets, for each language that has
  companion audio, the companion audio track instead of the DTS track: `audio[]` with `track: 20001`, `codec: eac3`, `file_id` and
  `url` (`/api/v2/files/<audio file>/stream?access=…`). Video, subtitles and the remaining tracks still come from the
  offer itself (original, `disc_image_content`/title stream). DTS tracks without companion audio stay in the offer with the
  restriction `audio_limited` (`code: audio_codec`).
- A client that fully handles the tracks of the original (DTS-HD in the receiver, no `audio_limited`) gets the
  original as before; the companion audio tracks are in the offer only where the language would otherwise be missing.
- A client without DTS gets the companion audio tracks instead of `audio_not_playable`; a variant that failed only on
  audio is thus a full offer again.
- HLS (`hls_remux`, `hls_disc_image`): the companion audio tracks are renditions `a20001.m3u8` etc. in the same group as the
  tracks of the original, with language and name; the server cuts the segments from the audio file at the boundaries of the
  video segments (whole E-AC-3 frames). This gives The Odyssey UHD an HLS offer with audio.

**Job:** `convert_audio` with `parameter.companion_audio: true`. This is the default when `target.audio` is missing or
`eac3`; `parameter.copy: true` (or another target, such as `flac`) requests the old full copy `.eac3.mkv`.
Without `parameter.tracks` the server takes all DTS, DTS-HD and TrueHD tracks whose language has no equivalent track
(AC-3, E-AC-3, AAC, FLAC, PCM … of the same language with at least as many channels, at most 6 required, no
commentary). If a valid audio file already exists: `400 companion_audio_already_present`. Only Blu-ray playlists and files, no
DVD. The server fills in on creation:
`tracks` (numbers), `track_info` (per track codec, channels, language, label, PID for disc images), `duration`, `source`
(size, modification time, playlist for validity) and for disc images `parts` (per PlayItem the byte range in the
`/title-stream`, IN and OUT in 90 kHz, start in the playlist). The converter reads the title stream or the file once,
decodes fully (ffmpeg: DTS-HD MA with XLL, DTS as core) and writes the audio file. Before delivering it, it checks it:
positions at the start, at 25/50/75 % and at the end (20 s each) and at every clip change (10 s before and after each), per track
offset via cross-correlation (at most 48 samples), error ratio below 2 kHz (at least 25 dB), level
(± 0.5 dB), no clipping, duration (playlist ± 1 frame). If anything fails, the file is not valid (`error`,
`message_code: companion_audio_check`, at most two attempts); the summary is in `Job.result.check`.
Loose files only as MKV (their time starts at 0 like that of the audio file; a loose M2TS starts at its first PTS).

**Queue** (`companion_audio_automatic`, `PATCH /settings`, default off): every minute the server creates at most
one job (`parameter.automatic: true`), and only if no companion audio job is waiting or running:

- which: original variants (Blu-ray playlist in a disc image, or MKV) with an affected track and without a valid audio file,
  at most two failed attempts per variant (by hand it continues);
- order: most recently watched or started first (playback position of any profile), then movies, then episodes;
- space: at least 200 GB free on the source, otherwise the queue stops (`paused: space`);
- playback: while a stream is running, the server creates none and hands out none it created itself (`paused:
  playback`); one already running keeps computing with `nice` and `ionice -c 3`.

`GET /jobs/overview` (and MCP `jobs_overview`) lists `companion_audio`: `with` of `affected` variants
have valid companion audio, `invalid`, jobs per status, `automatic` and `paused` (`off`, `space`,
`playback`). The web client shows "n of m variants have companion audio" and the switch in the settings.

**Orphaned:** an audio file whose original has changed, whose variant is gone or which was replaced by a newer one
stays in place. `GET /sources/{id}/findings` lists it with `reason: companion_audio_orphaned`, `path` = the
audio file, `suggestion: keep` (`finding_companion_audio_orphaned`, values `file_id` and `reason`: `original_changed`,
`variant_gone`, `replaced`, `unreadable`); deletion only by hand.

## Devices and control

A device is created on pairing (`device_id` in the `PairingResult`, capabilities from the
`PairingRequest`). The app reports changed capabilities with `PATCH /devices/{id}`.

- A device is **connected** as long as it keeps `GET /events` open with its device token.
  The first open stream yields `device.connected`, the last one closed yields `device.disconnected`;
  both set `last_connected`.
- **Commands** (`POST /devices/{id}/playback`, `/commands`, permission `control`) go out as
  `device.command` with `{command_id, device_id, command}` only to the streams of this device, also on
  replay with `Last-Event-ID`. On start, `command.command` is `start`, plus the fields
  from `PlaybackStart`; if `position` is missing, the server fills in the stored progress
  (otherwise 0). Without an open stream the server immediately answers `409 device_unreachable`.
  `202` only means "delivered".
- **State** (`PUT /devices/{id}/state`) only with the device's own token (otherwise
  `403 permission_missing`); yields `playback.state` with `{device_id, state}` and appears in
  `GET /devices/{id}`. The state lives in memory only.
- **Unpairing** (`DELETE /devices/{id}`, own device or `manage`) deletes the device and
  revokes its tokens; open streams of the device end, the next sign-in gets `401`.
  `DELETE /tokens/{id}` also closes the streams of the token.
- **Status** (R6, docs/offen.md 34): `paired` as long as the device has a valid token, otherwise
  `unpaired` (last token revoked, via the `token revoke` command, or expired). An
  unpaired device stays listed in `GET /devices`, with `controllable: false`, until `DELETE
  /devices/{id}` removes it. The status is computed from the tokens on every query; there is
  no separate column.

### Progress

`PUT /progress/{title_id}` with `{"position": 2712.4, "duration": 6721, "file_id": "dat-1",
"changed_at": "..."}` (permission `play`). The position belongs to the title; `changed_at` is the clock of the
device. If the stored position is newer, `409 progress_stale` with the valid one in
`current`. A `changed_at` ahead of the server's clock counts as the server's time, otherwise a device with a wrong
date would keep all others from saving; a stored time from the future (databases of older versions, or the server's
clock was ahead) gives way to the next report at most 120 s old and is set to the current time by an older one.
From 92 % of the duration `watched: true`, unless the client says otherwise. Every change yields
`progress.changed`. `GET /progress` lists the most recently changed first.

**Written in batches** (server session 42): a viewer reports every ten seconds. The position takes effect immediately
(`GET /progress/{title_id}`, event, `409 progress_stale`); it reaches the database in batches:
at the latest `progressSaveSeconds` (default 60, `0` = each one immediately) after the oldest pending one
(the server checks every 15 s), immediately when `watched` changes, before any other access to the table
(the "Continue watching" list, series, export, merging, cleanup: `Database.prework`), before a backup
and on shutdown (`SIGTERM`). Only the ordering of waiting conversions ("continue watching") reads without the
pending ones; a position from a minute ago is good enough for it. A power failure costs at most the last
75 seconds of playback position, never a "watched". `cinevia_write_progress_*` in `GET /metrics` shows
reports, write runs and pending entries.

### Watchlist

`PUT /lists/watchlist/{title_id}` (permission `play`) adds a title to the watchlist: `201` the first time,
then `200` with an unchanged `added_at`. `DELETE` always answers `204`, even if the title
was not on the list. `GET /lists/watchlist` lists the newest first, each item with
`title` (short form); `GET /lists/watchlist/{title_id}` answers `404 not_on_list` if the
title is not on the watchlist. Other list names yield `404 list_unknown`.

The list belongs to the **profile** (see Profiles): the active profile of the device, or for tokens without a
device, that of the token. `GET /titles` and `GET /lists/watchlist` carry `watchlisted` per title (for the
active profile); in the detail view the ETag distinguishes the profiles.

Items move along when titles are merged (the older timestamp wins). They disappear with
the title and with the profile (`DELETE /profiles/{id}`); on startup the server cleans up lists of
profiles that no longer exist. Every change yields `list.changed` with `list`,
`title_id`, `contained` and `account` (the profile ID). The export contains the lists per title and
profile. MCP: `get_watchlist` and `set_watchlist`.

### Profiles

Profiles belong to the server, not to the device: whoever picks the same profile on the TV in the living room and later
on the phone sees the same progress, the same watchlist and the same offset. There
is always a **default profile** (called "Familie" on first start); devices and tokens without a choice use
it, and the data from before profiles existed (progress, offset, watchlists of all devices) lands there after
the update.

- `GET /profiles`, `GET /profiles/{id}` (permission `read`): name, color (`#RRGGBB`), symbol (a name the
  client knows), `fsk`, `show_without_fsk`, `pin_set`, `standard`. The PIN itself never leaves the
  server; it stores it salted and hashed 20,000 times.
- `POST /profiles`, `PATCH /profiles/{id}`, `DELETE /profiles/{id}` (permission `maintain`). `null` in the PATCH
  deletes color, symbol, age rating or PIN; `standard: true` makes a profile the default. The
  default profile cannot be deleted (`409 profile_default`). Deleting takes the profile's progress,
  watchlist and offset with it; whoever had chosen it is back on the default profile.
- Switching: `PATCH /me` with `{"profile_id": "pro-2", "pin": "1234"}` or `PATCH /devices/{id}` with
  `profile_id` (each with permission `control`). The choice applies to the device (all its tokens, also after
  `POST /me/renew`); for tokens from the computer, to the token. Wrong PIN: `403 pin_wrong`; after
  5 failed attempts the profile is locked for 15 minutes (`429` with `Retry-After`, message
  `pin_locked`), even for the correct PIN, on this device. Failed attempts appear in the audit log
  (`profile_pin_wrong`), as do creation, changes to the PIN and age rating, and deletion.
- `GET /me` and `GET /devices/{id}` name the `profile_id`; so do `PlaybackProgress` and `Offset`.
- **Age rating:** with `fsk` a profile sees only titles up to that level; titles without a rating only
  with `show_without_fsk` (cautious default: hidden). Locked titles are missing from `/titles`,
  `/series` (and their episodes), `/review`, `GET /progress` (Continue watching) and the watchlist; the detail view,
  variants, images and negotiation answer `403 age_rating`, as do `/series/{id}/images/*` and
  `/series/{id}/episodes` when the profile sees no episode of the series, and so do all media paths of a
  file (stream, HLS, content, title stream, subtitles, chapters), also via `?access=`. A file
  is locked when every title it belongs to is locked. The age rating is a
  family feature, not access control against attackers: whoever has `maintain` can lift it.
  Cost: per media request (for HLS per segment) one lookup of the profile and, with an age rating, a
  lookup of the FSK in the index of the title list (load test with 10,004 titles, debug build: 3 us without,
  14 us with FSK; docs/offen.md 60).
- Event `profile.changed` (`created`, `changed`, `removed`) with the profile.
- MCP: `list_profiles` shows the profiles and the active one of the connection; watchlist, offset and
  search follow the profile of the MCP token. Switching is not possible via MCP (the PIN is a matter for the human).
- Export from version 2 with profiles (including the PIN hash), progress, offset and lists per profile and
  the choice per device and token. A version 1 file lands in the default profile on import.


### Kids area

Off until somebody sets a **parent PIN** (`PATCH /kids` with `pin`, 4 to 8 digits; only a salted hash is stored). Without it
nothing changes for anyone. `GET /kids` names the state; servers that know the area report the extension `kids_area`.

- **Children** are profiles with `child: true`: `POST /kids/profiles` with `name` and `age` (only the age, no date of birth).
  The age rating follows from it: under 6 years 0, from 6 years 6, from 12 years 12, from 16 years 16; `fsk` in
  `PATCH /kids/profiles/{id}` overrides it. A child can never be the default profile.
- **What a child sees**, in this order: the decision on the title, the decision on its series
  (`PUT /kids/releases/titles/{id}` or `/series/{id}` with `rule` `released`, `hidden` or `null`), then the age rating, or with
  `only_released` nothing else. Titles without a rating are hidden; `GET /kids/unrated` lists them for going through.
  The same check applies to lists, detail, images, negotiation and every media request.
- **Unlock:** changing anything needs the parent PIN first: `POST /kids/unlock` unlocks this one token for 15 minutes (only in memory).
  It ends with `DELETE /kids/unlock`, a new PIN, a restart, or when the device changes into a child profile. Otherwise
  `403 parent_pin_needed`, with the area off `409 kids_area_off`.
- **Time rules** (`times` of a child, off by default): an amount per day, in pieces (an episode counts 1, a film 2) or in minutes, and
  the hours in which watching is allowed, for Monday to Friday and for the weekend. Local time is that of `time_zone`; the app sets the one of the
  parents' device, because a server in a container often runs in UTC. The account comes from the progress reports
  (`PUT /progress/{id}`) of all devices: pauses, jumps and reports sent later do not count, and a title counts as a piece from two minutes on.
  When the time is over, nothing new starts (`403 kids_time_over`); what is playing may run to a natural end until `stop_by`, 15 minutes at the
  most. The app ends it at the end of the title or chapter, the server refuses the stream a little later in any case. In pieces what has been counted runs to
  its end. `PATCH /kids/profiles/{id}/today` allows more for today, a film evening or watching together (4 hours that do not count). Only the
  current day is kept. A device that plays without reporting progress starts nothing new after its hours, but its minutes are not counted.
- **Leaving a child profile** (`PATCH /me`, `PATCH /devices/{id}`) needs the parent PIN in `pin` or an unlock; a profile with
  its own PIN needs that one. After 5 wrong PINs `429` for 15 minutes, per device: a child cannot lock out the parents' phone.
- **No administration in a child profile:** the server cuts the permissions of the token to `read`, `play` and `control`, even for
  the device that otherwise has `manage`, also via MCP. `GET /me` shows the reduced ones.
- **New devices** paired while the area is on start as the strictest child until a parent chooses another profile with the PIN. Devices of a
  deleted child change to the strictest other child.
- **Switching off** (`enabled: false`) returns devices to the default profile; children and decisions stay for the next time.
- **Forgotten PIN:** set a new one with the permission `manage` (web client), or on the server machine:
  `sudo cinevia-server kids pin <new PIN>`.

Decisions move along when titles are merged ("hidden" wins) and are part of the export. A decision on a series hangs on the series ID; if a
later match changes that ID, the decision has to be made again. The protection keeps children out, not attackers: whoever manages the
server can lift everything. Audit: `kids_area`, `parent_pin_wrong`, `profile_created`, `profile_changed`.

### Negotiation

`POST /playback/negotiate` (permission `play`) rates every variant of the title:

- rejected for lack of reachability, container, video codec, resolution, HDR, bitrate,
  frame rate above `frame_rate_max` (reason `frame_rate`) or if no audio track is playable;
- limited for an HDR fallback (e.g. DV 7 as HDR10), audio only via the core, other audio tracks that
  are not playable, a missing preferred language, subtitles that cannot be rendered.

**Order:** with `frame_rate_smoothing: upfront`, first the smoothed variant whose frame rate comes closest to the
request (`frame_rate`, otherwise `frame_rate_max`) without exceeding it. Then full
before limited, preferred language before others, original before inner file before remux before conversion. A conversion with a
higher frame rate than its original counts as smoothed. If the original carries Dolby Vision that the
client supports, the smoothed variant is limited ("Dolby Vision only in the original").

**Inner file** (`disc_image_content`): a variant in `.iso`/`.img` goes to a client that does not report
`iso`/`img` via Range without repackaging. For this the server reads the playlists
or IFOs of the disc image during negotiation, only for such clients.
- Blu-ray, client with M2TS, playlist made of exactly one PlayItem that plays the whole clip
  (IN/OUT against the CLPI to within one second): `/files/{id}/content/BDMV/STREAM/<clip>.m2ts`.
- Blu-ray otherwise (several clips, seamless branching, roles, part of a clip): `/files/{id}/title-stream`
  with `container: m2ts`. The title stream lays out the clips from IN to OUT one after another (from the
  entry point before IN up to before the first entry point from OUT; if a PlayItem starts at the first entry point, from
  byte 0 with PAT and PMT). The timestamps jump at the clip boundaries as on the disc.
- **Remux alongside** (`hls_disc_image`, server session 75, task 69): if the client also reports `hls`,
  negotiation offers for the same Blu-ray or UHD variant a second offer `kind: remux` (`/hls/master.m3u8`, section HLS)
  behind the inner file or the title stream (rank as before: inner file before remux; if the remux is full and the
  inner file limited, the remux comes first). The variant is rejected only if neither works. A client
  whose engine cannot handle UHD from the disc image picks the remux itself or via a rule, such as
  `{"when": {"container": ["m2ts"], "from_resolution": {"width": 3840, "height": 2160}}, "only": {"video": []}}`: then
  only the remux remains for UHD, Blu-ray (1080p) keeps the title stream. Clients without `m2ts` already got the remux
  before as the only offer. On old devices the app does not pick the Blu-ray variant on its own (owner, December 11, 2026).
- DVD, client with `mpeg_ps` (and MPEG-2): `/files/{id}/title-stream` with `container: mpeg_ps`, the
  cells of the first program chain of the title from the VOBs of the title set.
- Angles (server session 28, selection since 29): without a choice, the first. Blu-ray: the clip of the PlayItem
  (angles 2 and up are separate clips with the same times; their names are in the PlayItem after the number
  of angles). DVD: the first cell of an angle block; its bytes are
  interleaved (ILVU) between those of the other angles. For this the server reads, per ILVU, the
  NAV pack at its start (DSI, SML_PBI: end of the ILVU and start of the next one of the same angle,
  if necessary from the last VOBU of the ILVU) and lays out the ILVUs one after another; likewise interleaved
  cells without angles (seamless branching). If the chain is missing (no NAV pack, no ILVU data),
  it stays at `501 title_stream_nested`. Chapters, subtitles from the stream and conversion
  count the time of the first cell of the block, the other angles as 0.
- Angle selection (server session 29): `?angle=n` (from 1) on `/title-stream`, `/chapters`,
  `/subtitles/{track}` (including images; the image URLs in the timeline carry it along) and `/hls`.
  Blu-ray: per PlayItem the clip of the angle, PlayItems with fewer angles play their own;
  DVD: the n-th cell from each angle block. Chapters are the same for all angles; there the
  value is only checked. How many there are is in `tech.playlist.angle` (missing when there is one; for this the server
  reads the disc images once more, meta key `angle_count`); an angle outside
  that range, a non-number, or anything other than 1 for files without angles is `400 field_invalid` with
  `field: angle` and the range. Title stream, HLS index and subtitle store keep each angle
  separately (own `ETag`). `check_title` (MCP) names variants with angles. Conversion
  (`convert_video`) still takes the first. Tests: `AngleTests` with `dvd-pal-angles` (checksum
  of the second angle from `check/tools/dvd_angles.py`) and `bdmv-angles` (clip 00002).

**Suggestions:** if only audio is missing and there is no full variant, `convert_audio`; if a
DVD fails only on MPEG-2 and the client supports H.264, `convert_video` (message `suggestion_convert_video`;
with the `converted` variant there is an offer instead); if nothing is
reachable, `check_source`. With `upfront` and no matching smoothed variant, a `smooth` job
with `parameter.frame_rate`, even if there are offers.

**Rules** (`capabilities.rules`, as in protocol 3):
- Per offer the server checks `when` against container (`hls` for `remux`), video codec and
  `from_resolution` (width or height at least that large).
- It intersects the lists from `only` with the reported ones; `audio` also applies to `audio_pass_through`,
  `max_bitrate` becomes the minimum. Several rules apply one after another.
- A reason that only arises from a rule carries `rule` (index from 0). The `hint` is placed in
  parentheses after `text`.
- Unreadable rules: `400` with field `capabilities.rules`.

**Access:** `url` carries `?access=z1_…` (for HLS also `&languages=…`), so that players without their own headers can play.
- The access is bound to the file and is valid for 6 hours, only for `/files/{id}/stream`,
  `/hls/…`, `/content/…`, `/chapters` and `/subtitles`.
- It is valid only as long as the issuing token is valid and has `play`. Revoking means `401`
  immediately.
- Form: `z1_<file>.<token>.<until>.<HMAC-SHA256>`. The key lives in `access.sqlite` (meta
  `media_key`) and survives a restart.
- An `Authorization` header takes precedence.

What is missing is in docs/offen.md 28.

## Browser client

`GET /web/` serves the reference client (`clients/reference-web`) as static files; `/web` redirects
with `301` to `/web/`, a path ending in `/` gives `index.html`. `Content-Type` by extension,
`Cache-Control: no-cache` with ETag (the browser asks every time, mostly `304`), plus
`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`. No
sign-in; the page itself obtains a token via pairing. The server does not serve hidden files, `..` or links.

- **Folder** (`webFolder`): without a setting, the first existing one of `<data>/web`, `web` next to the
  program and `clients/reference-web` in the working directory. `build-linux.sh` puts the client into
  `dist/web` (without `test/` and `tools/`); on the Pi, therefore, copy `dist/web` to `<data>/web` or
  next to the program. The log names the folder on startup.
- **Same origin:** page and API come from the same address; the client needs no CORS.
- **CORS** for pages from elsewhere: `corsOrigins` in `configuration.json`, such as
  `["https://client.local:8000"]`, `"*"` for all. The server's own address (Origin equal to the scheme and
  `Host` of the request) always counts. For allowed origins: `Access-Control-Allow-Origin` with the
  origin itself, `Vary: Origin`, `Access-Control-Expose-Headers: ETag, Location, Retry-After,
  Content-Range, Accept-Ranges, Content-Length, WWW-Authenticate`. Preflight (`OPTIONS` with
  `Access-Control-Request-Method`): `204`, `Access-Control-Allow-Methods` by path,
  `Access-Control-Allow-Headers: Authorization, Content-Type, If-Match, If-None-Match, If-Range,
  Range, Last-Event-ID`, `Access-Control-Max-Age: 600`. No cookies, hence no `Allow-Credentials`.

**Certificate in the browser** (R2): the certificate is self-signed; the browser warns on the first
visit to `https://<host>:48443/web/`, and the user confirms once:

- Safari (macOS, iOS): "This Connection Is Not Private" -> "Show Details" -> "visit this website",
  then the Mac's password for the keychain.
- Chrome, Edge: "Your connection is not private" (`NET::ERR_CERT_AUTHORITY_INVALID`) -> "Advanced"
  -> "Proceed to <host> (unsafe)". The address bar then shows "Not secure".
- Firefox: "Warning: Potential Security Risk Ahead" -> "Advanced..." -> "Accept the Risk
  and Continue".

Before confirming, compare the SHA-256 fingerprint in the browser's certificate view with
`fingerprint` from the startup output or Bonjour (hex with colons). A browser
cannot pin the key (conformance.md K3); the exception applies to the certificate. When
the server renews it (30 days before expiry, same key), the browser asks again.

## Performance check

Answers which link limits playback: disk, server, network or the device. The app measures, the server helps and stores.

- **What is measured:** each source alone (random places and long reads past the page cache), the network alone (random bytes from
  memory) and a piece of a real film, which needs all of them. `CineviaProtocol/PerformanceRules` compares the results with what the films
  of the library need (90th percentile of average and peak per class) and names one bottleneck. Fixed rules, the same in app and server.
- **One at a time:** a check holds the only place and loses it 45 seconds after its last request. While somebody is watching it is
  refused. During the check background work steps back as for a film; the check itself does not count as playback.
- **Reads only:** at most 15 seconds and 4 files per source, on a thread of its own, so that a disk that hangs does not hold up playback.
- **Machine:** from `/proc` and `/sys`, inside the service's sandbox, without root. What cannot be read is missing. In a container only a
  virtual network card is visible, so its speed is not given.
- **Reports:** `check` and `playback` (one per film watched, with every stall, its cause and the 30 readings before it), 30 days and at most
  1000, in `catalog.sqlite`. They stay on this server. The assistant reads them with `read_performance`.
- Not on the away port. A device that was away hands its playback summaries in when it is home again.

## MCP

`/mcp` is an MCP server (Streamable HTTP) for the catalog, name `cinevia`. Description of the
tools in `protocol/mcp.md`, test with Claude Code in docs/mcp-server-test.md.

- Revisions: 2026-07-28 (stateless, `server/discover`) and the old ones with `initialize` and
  `Mcp-Session-Id` (2025-11-25, 2025-06-18, 2025-03-26).
- Sign-in as with REST: `Authorization: Bearer mh1_...`, permission `read`; foreign `Origin`: `403`.
- Tools: `search_titles` (with filters like `GET /titles`), `check_title` (with metadata and
  progress), `open_matches` (with `duplicates`), `get_check_reports`, `list_genres`,
  `list_series`, `list_episodes`, `get_offset` (read); `set_offset` (play);
  `set_match`, `confirm_match`, `scan_source`, `create_job`,
  `decide_duplicates` (maintain; without the permission the result comes with `isError` and a
  sentence saying which permission is missing). `scan_source` reports progress via `notifications/progress`.
  `tools/list` is kept as a golden file in `Tests/CineviaServerTests/Golden/mcp-tools-list.json`.
- Resources: `cinevia://catalog`, `cinevia://review_list`, `cinevia://sources`,
  `cinevia://jobs` and `cinevia://titles/{title_id}`; changes in the catalog go out as
  `notifications/resources/updated`.
- Playback: `list_devices` and `cinevia://devices`, `start_playback`, `control_playback` (control). They send
  `device.command` to the paired app and wait for the state it reports.
- `read_performance` reads the state of the machine and the stored performance checks and playbacks (section Performance check).
- `help` and `list_jobs` offer the help topics and the jobs as tools, because many clients do not show resources to the model.

Backup and migration: `cinevia-server export` / `import` and `GET /export` (permission
`manage`), docs/operations.md section 10.

Claude Code: `claude mcp add --transport http cinevia https://<host>:8443/mcp --header
"Authorization: Bearer mh1_..."`. With the self-signed certificate, Node needs
`NODE_EXTRA_CA_CERTS=<data>/tls/certificate.pem`.

## Bonjour

The server announces itself as `<Name>._cinevia._tcp.local`, with its own small mDNS responder
(RFC 6762/6763, no third-party package, macOS and Linux). Since the rename (server session 77) the same instance with
the same host and the same TXT records is also announced under `_filmhort._tcp`, so that apps from before find the server
(`Product.bonjourServicesOld`; probing and conflict handling apply to both names):

    _cinevia._tcp.local         PTR  LivingRoom-Pi._cinevia._tcp.local
    LivingRoom-Pi._filmhort...   SRV  0 0 8443 raspberrypi-cinevia.local <!-- language-check: german-data -->
    LivingRoom-Pi._filmhort...   TXT  server_id=srv-57df1d4af049 key_fingerprint=<SPKI> protocol_version=1.0.0-rc.1 name=LivingRoom-Pi fingerprint=<SPKI> <!-- language-check: german-data -->
    raspberrypi-cinevia.local   A    192.168.1.20

- `name` is the display name (`--name`, otherwise the host name). `fingerprint` has the same value as
  `key_fingerprint`; the app reads `fingerprint` today (docs/offen.md 9). Without TLS both
  are missing. `server_id` as in `GET /server` (since server session 27): the app uses it to recognize a
  paired server with a new address already during discovery.
- The host name gets `-cinevia`, so that mDNSResponder or Avahi, which answer `<host>.local`,
  see no conflict. Clients pin the key; the name in the certificate does not matter.
- UDP 5353 with `SO_REUSEADDR`/`SO_REUSEPORT` alongside the system's responder; group 224.0.0.251 on
  every IPv4 interface with multicast (excluding loopback, link-local, Docker bridges). Answers
  go per interface to the group, with that interface's address; only simple resolvers (source port not 5353)
  get unicast. Interfaces are re-read every minute.
- Three probes before the announcement; if the name is taken, the server is called `Name (2)` and
  `<host>-cinevia-2.local`. A running server defends its name.
- IPv4 only; an AAAA query is answered with an NSEC (`No Such Record` instead of waiting).

Checking on macOS: `dns-sd -B _cinevia._tcp`, `dns-sd -L "<Name>" _cinevia._tcp`,
`dns-sd -G v4v6 <host>-cinevia.local`; on Linux `avahi-browse -rt _cinevia._tcp`.
Without multicast (different network, VPN, VM behind NAT) as a simple resolver:
`dig @<address> -p 5353 _cinevia._tcp.local PTR`.

**Checked on the Pi (November 8, 2026, Linux build 2423af7, port 48443).**
- Startup log: `Bonjour: cinevia-pi._cinevia._tcp.local. on eth0 192.168.178.148`. The 14 Docker bridges
  are left out.
- `/proc/net/igmp`: 224.0.0.251 (`FB0000E0`) on eth0 with 2 members (Avahi and Cinevia).
- It answers a query from port 5353 to the group on eth0 after 39 ms to 224.0.0.251:5353
  (tcpdump: `1/0/3 PTR cinevia-pi._cinevia._tcp.local.`, 390 bytes with SRV, TXT and A).
- Unicast query from a different network (`dig`): PTR with TTL 10.
- The Pi's firewall (nftables, `policy drop`) lets 192.168.0.0/16 in.
- A `dns-sd -B` in a VM attached via NAT to 192.168.64.0/24 sees nothing: multicast does not
  pass through the NAT. The old server on port 48080 (`/tmp/cinevia-server`) dates from before
  Bonjour and announces nothing.

## Events

`GET /events` (permission `read`) is an SSE stream (`text/event-stream`). Each event comes with `id`,
`event` and `data` with the schema `Event`.

- `types=job.,title.` filters by prefix (with the dot).
- Every 20 seconds `: lebt` arrives (keep-alive comment).
- The server keeps the events of the last 10 minutes. With `Last-Event-ID` it replays the
  missed ones.
- If the ID is older, or comes from an earlier run (the IDs start at the start time in
  milliseconds), `stream.gap` comes first; the client then reloads.

### Announced restart

A restart in the middle of a movie is the most annoying thing a server can do. Therefore (server session 42,
extension `restart_announcement`):

- **Installing waits for viewers.** If the path leads to a restart (`automatic`, `self` under
  systemd) and a stream is running (media request in the last 20 s, `last.streamRunning`), the server downloads and checks
  immediately and then waits: `step: wait`, `waiting_until`. It checks every 2 s; 20 s after the
  last segment it continues. After **10 minutes** it gives up: `state: failed`,
  `reason: stream_running`, the downloaded archive is gone, the version stays `available`, audit
  `update_failed`. A further attempt while a stream is still running immediately gets
  `409 stream_running` (not another ten minutes); without a stream it runs normally.
- **`despite_stream: true`** (body of `POST /update/install`, MCP `install_update`)
  does not wait. That is the explicit decision of the administrator, never the default.
- **Announcement before every restart:** `server.restart_announced` with `{seconds, scheduled_at, reason, version}` goes to
  every event stream, regardless of permission (the `types` filter applies; whoever filters adds `server.`).
  10 seconds, 30 with a running stream. Whoever opens their stream during the announcement gets it at the start
  with the remaining time. `GET /update` shows `step: announcement` and `restart_at`. On the `self` path
  the swap has already happened by then (that bothers nobody), and the restart follows the announcement; on the `automatic` path
  the server writes the job for the helper only after the announcement (the helper swaps and restarts as soon as
  the job is there). `seconds` therefore means "at the earliest".
- **Cancellation:** if installing fails after the announcement (the helper reports an error),
  `server.restart_canceled` with `{reason}` follows.
- Without a restart (`self` without systemd: `restart_needed`; `manual`) the server does not wait and announces
  nothing. If it ends during `wait` or `announcement` (power gone), nothing is installed; on the
  next start the version shows up as `available` again.

Clients show "Server restarting in n s", keep the position and reconnect afterwards (the
browser client does this: a notice above every view, also above the video). A `SIGTERM` from outside
(`systemctl restart`, shutdown) announces nothing: the server only learns of it when it is supposed to end.

## IDs

| Prefix | What |
|---|---|
| `tit-<n>` | Title |
| `dat-<n>` | Variant (`File` in the protocol) |
| `ort-<n>` | Location |
| `job-<n>` | Job |
| `qu-<name>` | Source |

Variants and locations stay stable as long as source and path stay the same (docs/offen.md 6).
Clients treat IDs as opaque. Since titles were introduced, `dat-<n>` means the variant, no longer
the file on disk; old IDs from `GET /files` are no longer valid.

## Checksums

The server computes SHA-256 only on request, never during ordinary ingest (on the Pi
77 MiB/s, docs/offen.md 3): `POST /sources/{id}/scan` with `checksums: true` (server session 27,
web "with checksums", MCP `scan_source`).

- After ingest, the scan reads every video and disc image file in full that has no checksum yet (new,
  changed or never computed), without duplicates (hard links, links), without missing files and `.part` files; with `path`
  only in that folder. In 1 MiB chunks; `progress` by bytes, message `scan_checksums`.
- Throttled like the converter: if `conversion_night_window` is set and closed, it waits
  (`scan_checksums_waiting`, checks every 5 s); during a stream every chunk is followed by a
  pause as long as the read. Ingest of other sources does not wait for it.
- `DELETE /jobs/{id}` cancels (`canceled`); what has already been computed stays. A restart
  ends the scan as usual (`scan_restart`); the next one continues with the rest.
- Result in `file.sha256` of the catalog: `File.sha256`, `Location.sha256`,
  `SourceItem.sha256` (only as long as the file on disk still has the size and modification time
  from back then), the sidecar (`file.sha256`) and the export (`variants[].sha256`, taken over on import
  like the head checksum). If the file changes, the checksum is dropped.
- The head checksum (size, first and last MiB) for migration is unaffected by this; the server computes it
  on every ingest.
- At the end `scan_done_with_checksums` with `checksums` (computed) and `skipped` (changed,
  vanished or unreadable during the read). MCP `scan_source` returns with
  `checksums` after ingest; the checksums keep running.
