# Conformance for third-party clients (Protocol 2.0.0)

What a client must be able to do at minimum to count as compatible (docs/analyse.md section 7.4),
and how this is checked. The basis is `openapi.yaml` (REST, protocol `2.0.0`) and `mcp.md`. A
developer should be able to run the check alone against a test server with synthetic test data;
the result is a check report that they submit along with the request for the badge.

Terms: **MUST** is mandatory for the tier, **SHOULD** is shown in the report but not required,
**MAY** is optional. The wording of the badge ("compatible with <product name>") is fixed as soon
as the name is fixed; the client must not carry the product name as its own name
(docs/analyse.md section 10).

## 1. Tiers

| Tier | Short | What for |
|---|---|---|
| **A: Playback** | discover, pair, search, play, remember position | minimum for the badge |
| **B: Controllable** | A plus remote control via events | client may be listed as "controllable" (target for `start_playback`) |
| **C: Maintenance** | B plus checking and changing matches | management clients, web interfaces |

A pure script or MCP client is not covered by the badge; only section 2.1 applies to it.

## 2. Minimum requirements

### 2.1 Basics (all tiers)

| No. | Requirement | |
|---|---|---|
| G1 | Speaks only `/api/v2/...` and checks `GET /server` first: `protocol_versions` must contain a version with major number 2, otherwise a clear message "server too old/too new" instead of misbehavior. A higher minor version on the server is not an error; if an older server lacks an operation, the answer is `404` (versioning rule in openapi.yaml). v1 (old): `/api/v1` is the earlier wire format with German names, kept unchanged for existing clients (`protocol/legacy-v1/openapi.yaml`); new clients do not use it. | MUST |
| G2 | Ignores unknown fields in responses and unknown values in open lists (e.g. new `extensions`, new event types). Unknown enum values for `status`, `kind`, codecs do not cause a crash. | MUST |
| G2a | Sends only the current names; a `Deprecation` header in a response shows that it used an old name (log hint for the developer, not an error for the user). | SHOULD |
| G3 | Evaluates errors by `code` from `application/problem+json`, not by `title`/`detail`. Shows `detail` to the user when no text of its own fits. | MUST |
| G3a | Translates texts from the server (`detail`, reasons and suggestion in negotiation, `reason` on the review list, `value` of evidence, `message` of jobs) by `<field>_code` and fills in `<field>_values` (protocol/messages.md). For an unknown code it shows the server's text (English in v2); it never parses text. | SHOULD |
| G4 | Handles `401` (token invalid -> offer to pair again), `403` (permission missing -> hint), `404`, `409`, `429`/`503` with `Retry-After`. | MUST |
| G5 | Uses the cursor (`next`) for lists and does not assume that one page contains everything. | MUST |
| G6 | Counts durations and positions in seconds, points in time as RFC 3339 UTC. | MUST |
| G7 | Sends `User-Agent` with client name and version. | SHOULD |
| G8 | Respects rate limits: search at most every 150 ms while typing, state reports at most 1/s. | MUST |

### 2.2 Discovery, pairing, security (tier A)

| No. | Requirement | |
|---|---|---|
| K1 | Finds servers via DNS-SD `_cinevia._tcp` (clients from before the rename: `_filmhort._tcp`, which the server keeps announcing; a client browses for both and merges hits with the same `server_id`) and reads the TXT records `version`, `name`, `tls`, `fingerprint`, `path` (with `tls=0` without fingerprint, connection via `http`); if `server_id` is in the TXT, it matches an already paired server with a new address by it (if it is missing, as before only after `GET /server`). In addition, manual entry of address and port. It may probe reachability cheaply with `GET /health` (without token), on `404` with `GET /server`. | MUST (manual), SHOULD (DNS-SD) |
| K2 | Pairs via `POST /pairing` and `POST /pairing/{id}/confirm` with the six-digit code. Shows the user where the code appears. | MUST |
| K3 | TLS: compares the key fingerprint (SHA-256 of the SPKI, Base64, `key_fingerprint`) with TXT `fingerprint` or the pairing response and stores it (trust on first use). The value survives renewal of the certificate with the same key. On a later mismatch the client aborts and warns; it accepts a changed certificate only after explicit confirmation. | MUST |
| K4 | Stores the token in the platform's secure storage (Keychain, Android Keystore, Credential Locker), never in plain text in settings or logs. | MUST |
| K5 | Offers "Unpair device" (`DELETE /tokens/{id}` for its own token). | SHOULD |
| K6 | Does not pass on `access` URLs (no sharing, no logging) and uses them only for playback. | MUST |

### 2.3 Catalog and search (tier A)

| No. | Requirement | |
|---|---|---|
| S1 | Search via `GET /titles?search=` while typing, canceling superseded requests. | MUST |
| S2 | Shows the match status visibly when it is not `confirmed` (label "Suggestion" or "Open"). A client must not present unconfirmed titles as certain. | MUST |
| S3 | Shows titles with `available: false` as not playable instead of hiding them or failing on playback. | MUST |
| S4 | Episodes grouped by `series.season`/`series.episode`. | SHOULD |
| S5 | Images via `/titles/{id}/images/{kind}?width=` in a suitable size, with `If-None-Match`. | SHOULD |
| S6 | Backdrop and logo (since server session 73): landscape cards and the header area take `backdrop` from `TitleSummary` or `Title.images` (every `backdrop_origin`, including `still`), the lettering from `logo` (PNG, transparent background) and, without it, the title as text; a missing field means "no image", never wait for `404`. With `logo_attribution`/`backdrop_attribution` carrying `credit` (TMDB), show the credit. The example server serves `logo` from `<demo>/logo/<title-id>.png`. | SHOULD |

### 2.4 Playback (tier A)

| No. | Requirement | |
|---|---|---|
| W1 | Negotiates with `POST /playback/negotiate` before every playback and honestly reports what the device can do (only codecs it really decodes or passes through; `max_bitrate` measured or conservative). It reports known platform dependencies as `rules` (e.g. webOS: no DTS from 2160p) instead of leaving out a codec entirely. No guessing based on file extensions. | MUST |
| W2 | Takes the first offer unless the user chooses otherwise. `limited` is shown together with the `limitations` (e.g. "DV 7 as HDR10", "DTS-HD core only"). | MUST |
| W3 | If `offers` is empty, the client shows the reasons from `rejected` and the `suggestion` instead of an unexplained error. | MUST |
| W4 | Plays `protocol: range` via HTTP Range: requests with `Range`, correct handling of `206`, `200` (server without Range -> abort with message), `416`, `307` (federation, follow `Location`, keep `access`), `503` (source offline). Seeking via new Range requests, not by loading the whole file. | MUST |
| W5 | Plays at least one of the kinds `original` (mkv or mp4) or `remux` (HLS). A client that can only do HLS reports `container: ["hls"]` and gets only remux offers. | MUST |
| W6 | Subtitles: renders embedded subtitles itself or uses `/files/{id}/subtitles/{track}` (WebVTT or image schedule). Forced subtitles (`forced: true`) in the selected audio language are shown by default. | MUST |
| W7 | Chapters from `/files/{id}/chapters` (or from the container), jumping to chapters. | SHOULD |
| W8 | Audio track selection by the user's `languages`; switchable during playback. | MUST |
| W9 | Never triggers transcoding on the server on its own; conversions only as a job (`POST /jobs`) and only at the user's request. | MUST |

### 2.5 Progress (tier A)

| No. | Requirement | |
|---|---|---|
| F1 | Reads `GET /progress/{title}` before starting and offers "Resume at ...". | MUST |
| F2 | Reports the position with `PUT /progress/{title}` on pause, stop, leaving and during playback at most every 10 s; `changed_at` is the device's clock time. | MUST |
| F3 | Handles `409 progress_stale`: adopts `current`, does not overwrite blindly. | MUST |
| F4 | Attaches the position to the title, not to the file (switching variants keeps the position). | MUST |

### 2.6 Controllable (tier B)

| No. | Requirement | |
|---|---|---|
| B1 | Keeps a connection to `GET /events` with the device token while running, resumes after a drop with `Last-Event-ID`, reconnects with growing wait time (1, 2, 4 ... at most 60 s). On `stream.gap` it reloads its state. | MUST |
| B2 | Executes `device.command`: `start` (with negotiation as in W1), `pause`, `next`, `stop`, `jump`, `relative`, `chapters`, `audio_track`, `subtitles`. It ignores unknown commands and reports `error` in its state. | MUST |
| B3 | Reports its state with `PUT /devices/{id}/state` immediately on every change, otherwise at most 1/s, and `error` with `message` when a command fails. | MUST |
| B4 | Reports its capabilities with `PATCH /devices/{id}` after every app update and when the output changes (e.g. a different AV receiver). | MUST |
| B5 | Implement `volume` where the platform allows it. | MAY |
| B6 | A device list (remote app, management) shows `status: unpaired` as such, offers no commands to unpaired devices and offers removal with `DELETE /devices/{id}`. Unknown `status` values count as `unpaired`. | SHOULD |

### 2.7 Maintenance (tier C)

| No. | Requirement | |
|---|---|---|
| P1 | Review list from `GET /review`, per title with `reason` and evidence (`matches` green/red/gray). | MUST |
| P2 | Sets matches with `PUT /titles/{id}/identity` and `If-Match`; handles `412` (reload, show the change) and `409 title_locked` (unlock only after asking). | MUST |
| P3 | Confirming is a separate, explicit action by the user; no automatic confirmation of suggestions. | MUST |
| P4 | Scans (`POST /sources/{id}/scan`) with progress from `scan.*` events. | SHOULD |

## 3. Test plan

### 3.1 Test server

A server in test mode (`--test-mode`, planned) with fixed synthetic data that triggers all the cases
below. The cases correspond to the MCP example catalog (`CineviaMCP/Sources/ExampleCatalog`):

| Test fixture | Purpose |
|---|---|
| Movie, confirmed, MKV H.264 + DTS-HD (en) + AC-3 (de) + PGS, progress 2712 s | normal case, audio track selection, limited offer |
| Two episodes from one disc image, suggestion, DTS audio only | grouping, rejection without DTS, `disc_image_content` |
| DVD disc image, open, MPEG-2 + VobSub | status open, MPEG-2 rejection, image subtitles |
| UHD disc image, open, HEVC HDR10 + DV 7, TrueHD Atmos, over a 40 Mbit/s link | HDR fallback, bitrate, conversion suggestion |
| UHD MKV, open, HEVC HDR10 + DV 8, DTS-HD MA (en) + E-AC-3 (de) + PGS | rules: DTS from 2160p (webOS), DV only from MP4/HLS (Android TV), subtitles per container (Apple TV) |
| Small real files (10 s, synthetic, in the repo): MKV, MP4, M2TS, .iso, .img | actually play Range playback |
| Fault switches | `503` for a source, `307` to a second test server, certificate change, `stream.gap`, `429` |

The test server records every request and generates the report from it (which check points were
observed, with timestamps). Anything that cannot be observed (e.g. "shows label") is documented by
the developer with a screenshot in the report.

### 3.2 Test steps

| ID | Req. | Step | Expected | Evidence |
|---|---|---|---|---|
| T01 | G1 | Test server reports `protocol_versions: ["3.0.0"]` | client reports a version conflict, no further calls | log, image |
| T02 | G2 | Responses contain extra fields and event type `test.unknown` | no crash, normal display | log |
| T03 | K1 | Announce the server via DNS-SD | client lists it by name | image |
| T04 | K2 | Pair, once with a wrong code, then the right one | error message, then success; one token | log |
| T05 | K3 | Certificate with a new key after pairing (and one with the old key) | new key: client aborts and warns; old key: keeps playing | log, image |
| T06 | G4 | Revoke the token on the server | client offers to pair again | log, image |
| T07 | S1, G8 | Type "divde" | hit "The Divide"; requests at least 150 ms apart; superseded requests canceled | log |
| T08 | S2 | Show an episode (suggestion) and a DVD (open) | labels visible | image |
| T09 | G5 | Catalog with 120 titles, `limit` 50 | client fetches three pages | log |
| T10 | W1 | Play a movie | `negotiate` before `stream`, capabilities plausible for the device | log |
| T11 | W4 | Playback, then seek far twice | Range requests, no full downloads | log |
| T12 | W4 | `307` to a second server | client follows and plays | log |
| T13 | W4 | Source returns `503` | understandable message, no hang | image |
| T14 | W2, W8 | Movie with DTS-HD (en), client without DTS | German AC-3 selected, limitation visible | log, image |
| T15 | W3 | DVD (MPEG-2) on a client without MPEG-2 | reasons and conversion suggestion visible; job only at the push of a button | log, image |
| T16 | W2 | UHD with DV 7 on a client with HDR10 but no DV 7, sufficient link | offer `limited`, "as HDR10" visible | log, image |
| T16a | W1, W2 | UHD MKV with DTS-HD on a client with the rule "no DTS from 2160p" | E-AC-3 selected, limitation with `rule` visible | log |
| T17 | W6 | Movie with PGS on a client without a PGS renderer | subtitles via image schedule visible and correctly timed (+-100 ms) | image, log |
| T18 | W6 | Forced subtitles in the audio language | on by default | image |
| T19 | F1, F2 | Resume a movie, play 60 s, pause | offer "Resume at 45:12"; `PUT /progress` on pause, meanwhile at most every 10 s | log |
| T20 | F3 | Server holds a newer position | client adopts `current` | log |
| T21 | F4 | Switch variant (MKV -> disc image) | position stays | log |
| T22 | B1 | Drop the event stream on the server side | reconnect with `Last-Event-ID`, wait time grows | log |
| T23 | B1 | Send `stream.gap` | client reloads its state | log |
| T24 | B2, B3 | `POST /devices/{id}/playback` from outside, then `pause`, `jump`, `subtitles` off | executed, state report per command < 1 s | log |
| T25 | B2 | Command `test.unknown` | ignored, state `error` with message | log |
| T26 | B4 | Restart the app | `PATCH /devices/{id}` with capabilities | log |
| T27 | P2 | Two clients change the same title | the second gets `412` and reloads | log |
| T28 | P2, P3 | Change a locked title | asks before `locked: false`; no automatic confirmation | log, image |
| T29 | K4, K6 | Inspect the client's token storage locations and logs | token only in secure storage, no `access` URLs in logs | report |

Tier A: T01 to T21 and T29 (T03 only if DNS-SD is implemented), tier B additionally T22 to T26,
tier C additionally T27 and T28.

### 3.3 Procedure

1. The developer starts the test server locally (container or binary) and pairs the client.
2. Test steps in the order of the table; the test server switches the fault cases on request
   (`POST /test-mode/case/{id}`, only present in test mode).
3. The test server writes the report (JSON and Markdown); the developer adds the images.
4. Submission with the client version. The badge applies to the major version of the protocol; for
   a new minor version a repeated run of the automatic steps is enough.

### 3.4 Checking the server (`check/`)

The opposite direction: whether a server keeps what clients rely on according to section 2. The
program `proto-check` in the package `check/` runs the points below against a server URL and writes
the report as Markdown and JSON (usage in `check/README.md`). Without `--token` it pairs by itself;
it reads the code from the server's log (`--pairing-log`) and revokes the token again at the end.
Exit code 0 if no MUST point deviates.

| No. | Point | | Ref. |
|---|---|---|---|
| S01 | `GET /server` without token: `200`, schema `ServerInfo`, major version 2, no catalog data | MUST | G1 |
| S02 | `HEAD /server`: `200` without body, same Content-Length | SHOULD | |
| S03 | with TLS: `key_fingerprint` is Base64 of 32 bytes and equals the SPKI hash of the presented certificate | MUST | K3 |
| S04 | without token: `401` `not_authenticated` as Problem Details, `WWW-Authenticate: Bearer` | MUST | G3, G4 |
| S05 | wrong token: `401` `not_authenticated` | MUST | G4 |
| S06 | unknown path: `404` `not_found` | MUST | G3 |
| S07 | wrong method: `405` `method_not_allowed` with `Allow` | MUST | |
| S08 | `POST /pairing`: `201`, `PairingProcess` with `waiting`, `code_length` 6, `valid_until` in the future, with TLS including the fingerprint; `GET /pairing/{id}` the same | MUST | K2 |
| S09 | `POST /pairing` with a wrong type: `400` `invalid_request` | MUST | |
| S10 | wrong code: `400` `code_wrong`; unknown process: `404` | MUST | T04 |
| S11 | right code: `200` `PairingResult` with token and at least `read`, `play`; afterwards `paired`, a second confirmation `410` `pairing_expired`; the token works | MUST | T04 |
| S12 | search with a typo (one letter missing in the longest word of a title) finds the title among the first three | MUST | S1, T07 |
| S13 | all pages via `next` (first with `limit=1`, then large enough for about 50 pages): no duplicates, count equals `total`; `limit=0` gives `400` | MUST | G5, T09 |
| S14 | `GET /titles/{id}`: schema `Title`, `ETag`; unknown title `404` | MUST | |
| S15 | negotiation with a broad profile for up to ten titles: every offer fits the reported containers, codecs, HDR, audio and `max_bitrate`; sorted by `rank`; limited only with reasons | MUST | section 4 |
| S16 | negotiation when nothing fits: no offers, every rejected variant with a reason | MUST | |
| S17 | negotiation with rule `when {}` `only {audio: [aac]}`: no other audio in the offer, a reason names `rule: 0` | MUST | section 4 |
| S18 | `HEAD /files/{id}/stream`: `Accept-Ranges: bytes`, Content-Length, strong `ETag`, `Last-Modified`, Content-Type | MUST | W4 |
| S19 | `bytes=0-1023`: `206`, `Content-Range: bytes 0-1023/<n>`, 1024 bytes | MUST | W4 |
| S20 | `bytes=512-1535` (same bytes as in S19), `bytes=-100`, `bytes=<n-10>-`, an end beyond the file is truncated | MUST | W4 |
| S21 | `bytes=<n>-`: `416` `range_unsatisfiable`, `Content-Range: bytes */<n>` | MUST | |
| S22 | `If-Range` with a matching ETag: `206`; with a different one: `200` with full length | MUST | |
| S23 | stream without token: `401` | MUST | K4 |
| S24 | `GET /events`: `text/event-stream`, a keep-alive or an event within 25 s; every `data` is an `Event` | MUST | B1 |
| S38 | languages of the tracks (up to 20 titles) and of the offers are ISO 639-2/B (`ger`, not `de` or `deu`); negotiation for a title with German audio with `languages` `[de]`, `[ger]`, `[deu]`, `[de-DE]` never reports the reason `language` | MUST | W8 |
| S41 | If the server lists `disc_image_content`: for an `.iso`/`.img` among the first 100 titles (Blu-rays first, plus at least one DVD), `GET /files/{id}/content/` returns a `DiscImageFolder` with empty `path` and `BDMV` or `VIDEO_TS`, `/content/BDMV%2F` the folder with `path` `BDMV/`, sorted by name, `size` exactly for files. Negotiation with M2TS and MPEG-PS without `iso`/`img`: every offer for a disc image is `disc_image_content`, `range`, for Blu-ray `container: m2ts` and the first 1920 bytes are M2TS packets (0x47 every 192 bytes), for DVD `container: mpeg_ps` and a pack header `00 00 01 BA` at the start; `url` to `/content/` or `/title-stream`. Without disc image or extension: skipped; without such an offer only a hint | SHOULD | docs/offen.md 47 |
| S45 | If the server lists `hls_remux`: for a Blu-ray variant from S41 with H.264/HEVC and AC-3, E-AC-3 or AAC (also as core), negotiation with only `hls` and `mp4` yields a `remux` offer; `master.m3u8` has `#EXT-X-STREAM-INF`, the sum of `EXTINF` in `v.m3u8` is at most 1 s off `tech.duration`, `v-init.mp4` starts with `ftyp`, `v-1.m4s` with `moof`. If the server lists `hls_disc_image` (since server session 75), the same variant with `m2ts` and `hls` yields exactly two offers, `disc_image_content` and `remux`. Without such a variant: skipped, without an offer only a hint | SHOULD | docs/offen.md 47, task 69 |
| S46 | `GET /files/{id}/offset` of a variant: `Offset` with `file_id`, values within the limit; `PUT` with only `audio_ms` keeps `subtitle_ms`, sets `changed_at`, `GET` afterwards the same; `subtitle_ms` above the limit: `400 field_invalid` with `field`; afterwards restore the old value. Without the endpoint: skipped | SHOULD | docs/offen.md 53 |
| S47 | First title with `genres` in the summary: `GET /titles/{id}?language=de` has `metadata` with `text_language` `ger` and the same `genres`; `genre_ids` of equal length, `cast` at most 10, `fsk` an FSK rating, `release_date` `YYYY` or `YYYY-MM-DD`, `imdb_id` `tt<digits>`, `language` ISO 639-2/B; `language=eng` and `Accept-Language: en-US` give `text_language` `eng`; `language=xx`: `400`. With `metadata.families`: the summary starts with the family names (without `other`), names as in `protocol/genre-families.md` in the text language. Without titles with metadata: skipped | SHOULD | docs/offen.md 55 |
| S48 | `GET /genres`: `GenreList`, every `count` at least 1, sorted descending; `GET /titles?genre=<id>` of the most frequent genre returns exactly `count` titles, all with the name in `genres`; `year_from=1900&year_to=2100&sort=-year` only titles with `year`, descending; `sort=runtime` ascending; `fsk=7`, `sort=rating`, `year_from` after `year_to`, `year_from=99`: `400 invalid_request`. With families (`genres` per item): `other` last, names as in `protocol/genre-families.md`, `language=en` the same families with English names, `genre=` with the English name of the first family and with the Q-ID of one of its genres returns titles. Without `/genres` (404 `path_unknown`) or without genres: skipped | SHOULD | docs/offen.md 55, 57 |
| S49 | Watchlist of the account (token from `--token`): for the first title not yet on the list, `PUT /lists/watchlist/{id}` `201`, a second `PUT` `200` with the same `added_at`; `GET` of the item `200`; `GET /lists/watchlist` has it as the newest with `title` in summary form; `GET /titles` carries `watchlisted: true`; `GET /lists/<unknown>` `404`; `DELETE` twice `204`, in between `GET` of the item `404`. Without `/lists` (404 `path_unknown`) or a token without `play`: skipped | SHOULD | docs/offen.md 57 |
| S50 | Permission matrix (`protocol/permissions.md`, `x-permission` in openapi.yaml): every protected operation without token `401`, every operation whose permission the `--token` lacks (permissions from `GET /me`) `403`. Sends only requests that must be rejected; operations with `404 path_unknown` count as not implemented (hint), paths whose permission depends on the object (own device, own token) are left out | MUST | protocol/permissions.md |
| S51 | Images: from the first 40 detail views `images.poster` and `images.backdrop`, plus `poster` and `backdrop` of the series; load up to 8 backdrops and 8 posters: `200`, Content-Type `image/*`, the bytes are JPEG, PNG or WebP and match the Content-Type (`ImageDimensions.type` from CineviaProtocol), width and height readable, a backdrop is landscape (at least 4:3; landscape posters only a hint). A backdrop that the detail view does not list, and an unknown image kind, give `404 not_found`. Without images: skipped | SHOULD | docs/offen.md 59, 60 |
| S52 | Profiles: `GET /profiles` with exactly one default profile, without a `pin` field; `profile_id` from `GET /me` is in the list; `GET /profiles/{id}` as in the list, an unknown one `404`. With `maintain` and `control`: create a test profile with FSK 0 and a PIN (`201`, `pin_set`, PIN not in the response; color `red` gives `400`), `PATCH /me` with a wrong PIN `403 pin_wrong`, with the right one `200`; afterwards `/titles` shows the same titles as `/titles?fsk=0`, and a title above it gives `403 age_rating`, as does a file of only this title (`/files/{id}`, `/stream` with Range, `/chapters`) and its poster (or `404`, hint); `/series` lists no new series, and a series missing there gives `403 age_rating` for `images/poster` (if the image exists) and `episodes`; a hint with the time of 30 Range requests without and with the FSK profile (cost of the media lock); switch back, delete the profile (`204`, then `404`). Without the permissions only the read check | SHOULD | docs/offen.md 59 |
| S43 | `GET /series`: `SeriesList` without duplicate IDs; per series the seasons (ascending) add up to `episodes`, `watched` at most `episodes`, `first_episode` with `series`. For the first 5 series `/series/{id}/episodes` returns that many episodes, sorted by season and episode, the first is `first_episode`, `next_episode` is among them; `?season=` of the last season gives exactly its episodes. Unknown series: `404`. Without `/series` (404): skipped | SHOULD | docs/offen.md addendum b |
| S44 | `GET /review`: each group in `duplicates` has at least two movies without a series, `reason` set, no title in two groups, `tmdb_id` matches the titles, no differing years; `?title=` lists only its groups. `POST /review/duplicates` with an unknown `decision` and with only one title `400`, with an unknown title `404`, without token `401` (decides nothing). Without `duplicates`: skipped | SHOULD | docs/offen.md 36 |
| S54 | `GET /titles?limit=1&next=<next>` gives `400` (the parameter is called `after`; `200` with the first page is a deviation), `after=<next>` the second page; `GET /sources` with every `source_id` from the locations of the first title, `GET /sources/{id}` and `404` for an unknown one; `GET /titles?conversion=possible` only items with `conversion: possible`, likewise `waiting`, `running`, `done`; `conversion=soon` gives `400`. Read only | SHOULD | docs/offen.md 61 |
| S53 | With `maintain`: for a DVD variant (`iso`/`img`, MPEG-2, no `.mpls`) `POST /jobs` with `kind: convert_video` and `parameter.only_seconds: 10` gives `201` (or `200` with an existing one, which then stays); `target` `h264`/`mkv`; `parameter.sections` without gaps from 0 to `size` at 2048 bytes, audio streams 0x80 to 0xCF, subtitles 0x20 to 0x3F, `color_table` with 16 colors; waiting with `space` from 1 and in `GET /jobs?status=waiting` with spaces 1, 2, 3, ...; `crf: 40` gives `400`; `POST /jobs/batch` with this DVD title and a title without a DVD gives exactly one item (the open job, not duplicated) and the other title in `rejected` (if the DVD title is already converted: no item, `rejected` with `already_converted`); `DELETE` gives `200`, then `status: canceled`. Computes nothing. Without a DVD or without the kind: skipped | SHOULD | docs/offen.md 60 |
| S55 | `GET /server`: if `load` is present, `loadavg` has three values from 0, `iowait_percent` 0 to 100, `catalog_ms` from 0 (values as a hint). Then per round 20 parallel `GET /titles?limit=1` with the same token, until `429` arrives or 200 have been sent: without `429` only a hint (the limit is allowed, not required). With `429`: problem `too_many_requests`, `Retry-After` in whole seconds from 1 (`detail_code` not `request_limit`: hint); `GET /files/{id}/stream` with `Range: bytes=0-0` during the block gives `206` (media do not count); with `manage` a `request_limit` row in `GET /audit`; after `Retry-After` `200` again. Otherwise the check's client waits out `Retry-After` on every `429` (at most three times per request, up to 10 s each) | SHOULD | docs/offen.md 62 |
| S56 | With `maintain`: `POST /jobs/enqueue?probe=1` with `cap: 500` gives `200` with `probe: true`, without `job_id`, `new` = number of titles, `remaining` = `possible - new`, `movies + episodes = new`, no movie after an episode; `possible` as in `GET /titles?conversion=possible` (`total`); the number of waiting jobs stays the same; `cap: 501` gives `400`; every item in `skipped` names `title_id` or `path` and a `reason`, no title is also in `title`. Creates nothing | SHOULD | docs/offen.md 63 |
| S57 | `GET /jobs/overview`: `video` per status at most `count`, `used_video` at most `used`, `speed` exactly when `measured` > 0, `waiting_on` one of `night_window`, `concurrent`, `daily_limit`, with waiting `convert_video` jobs a `next_start`, `video.waiting` as in `GET /jobs?status=waiting&kind=convert_video`. With `manage`: `GET /settings` with `origin` for all fields and the same values as the overview, `PATCH /settings` with `{}` changes nothing, `conversions_per_day: 0` gives `400` and changes nothing. Without `manage` `403` for the settings. Changes nothing | SHOULD | docs/offen.md 64 |
| S58 | `GET /sources` without `orphaned_sidecars`, `GET /sources/{id}` with them (paths unique); up to five titles from them that are still in the catalog have a location with this path and `reachable: false`. `POST /sources/{id}/cleanup?probe=1` splits exactly these sidecars into `moved` and `remains` (`cleanup_attached`), `title_removed` only from them, afterwards the same list; unknown source `404`, `probe=maybe` `400`. Without `maintain` skipped. Changes nothing | SHOULD | docs/offen.md 65 |
| S59 | `GET /titles?available=true` only available titles without `available_reason`, `?available=false` only unavailable ones with a known reason (`disc_image_missing`, `source_unreachable`, `being_copied`); the two parts do not overlap and together add up to `total` of the whole list; `available=maybe` `400`. Read only | SHOULD | docs/offen.md 66 |
| S60 | `GET /health` without token `200` with at most `status`, `version`, `runtime_seconds`, `catalog_ready`, `setup`, `reasons`, `update_available` and `backup_checked` (allowed since server session 44); `status` `ok` or `limited` with reasons; `GET /metrics` without token `401`, with a token without `measure` `403` (`permission_needed`, `permission: measure`), with `measure` `200` in Prometheus text format; if the server does not know `/metrics`, `404` as a hint. Read only | SHOULD | server session 24 |
| S61 | `GET /sources/{id}/content` across all pages (`after`) sorted by `path` without duplicates, without hidden paths, `media_kind`, `sidecar` and `available_reason` from the known values, `orphaned` only on sidecars; `?sidecar=orphaned` lists exactly the `orphaned_sidecars` from `GET /sources/{id}`; `path=..` and `sidecar=maybe` `400`, unknown source `404`. `POST /sources/{id}/scan` for an unknown source `404`, with `path: ../outside` `400` (creates nothing). Only with `--scan`: `202` with a job `kind: scan` and `Location`, a second scan right after it `409 scan_running` with the same `job_id` (or `202` if the first is already done), the job ends `done` with `progress` 1. On the Pi without `--scan` | SHOULD | task 20 item 2 |
| S62 | Extension `subtitle_images` in `GET /server`; an MKV with a PGS or VobSub track, otherwise a disc image or an M2TS (`--file` or from `/sources/{id}/content`, at most 60 examined); `503 subtitle_being_read` with `Retry-After` and `percent` in `detail_values` (also on the first fetch of an MKV image track) is waited out for up to 180 s: `images` only for `pgs`/`vobsub`; `format=images` `200` `application/json` as `SubtitleImages` with `resolution`, `number` ascending, `start` <= `end`, area not empty, `image` = `/api/v2/files/{id}/subtitles/{track}/images/{number}`; `Accept: application/json` selects `images`; first, middle and last PNG `200` `image/png` with signature and IHDR size = `width` x `height`; unknown number `404`, text track `406`. Read only; without a suitable file skipped | SHOULD | task 20 item 3 |
| S63 | Without `search` no `match_reason`; a movie from `GET /titles` with a year and a word of at least five letters: the whole title (also in capitals with punctuation) hits it with `match_reason` `title` and comes first, the first four letters with the year as `title`, `title_start` or `title_words`, two swapped neighbors with the year as `typo`, the title with a different year does not, with its own year as `title`; a title with an umlaut also with `ae` and without the dots as `title`; a name from the cast (metadata) finds the title. Every list: `relevance` falls, `title` before `title_start` before `title_words` before `title_partial` before `typo` before `content`. Read only; without a suitable movie skipped | SHOULD | task 24 item 3 |
| S64 | `setup` in `GET /server` (`open` or `done`) and the same in `GET /health`; `GET /setup/drives` without token `401`; set up: `POST /setup` `409 already_set_up` (from outside the local network `403 only_local_network`), open: not sent; with `manage`: drives with an absolute path, `free` at most `size`, suggestions below them with videos, `GET /pairing` only waiting ones with a code, `POST /sources` with a relative or missing path `400`; without `manage` `403`. Changes nothing; the first start is checked by scripts/check-first-install.sh | SHOULD | task 25 item 2 |
| S65 | `GET /update` without token `401`; without `manage` `403`; with `manage`: `version` equals `software.version` from `GET /server`, known `state` and `mode`, `channel` empty or http(s); `update_available` in `/server` and `/health` equals `available.version` (missing if none); `POST /update/install` with `0.0.0-check` `409 no_update` (during a run `update_running`), never `202`. Never sent: `POST /update/check` and an install without `version`. Changes nothing | SHOULD | task 26 item 3 |
| S66 | A movie from `GET /titles` with at least two words (letters, digits): all words without spaces hit it as `title`, the first two written together with the rest as `title` or `title_start`; `GET /jobs/overview`: per `converter` a `name`, `last` at most 15 minutes old, a converter with `missing` and empty `kinds` exactly when `GET /health` lists `converter_without_tool` (`missing` with `kinds`, such as only `tesseract`, has not been a reason since server session 34). Read only | SHOULD | task 27 item 3 |
| S67 | For each reachable source `GET /sources/{id}/findings`: exactly the paths from `orphaned_sidecars` of `GET /sources/{id}`, sorted by `path` without duplicates; `disc_image_missing` + `sidecar_orphaned`, `titles_in_catalog`, `with_candidate` and `suggestions` match the findings; `reason` `disc_image_missing` exactly when a title is `in_catalog`; `suggestion` follows from the candidate (`name_and_size` -> `move`, otherwise `recompute`) or, without one, from `attached` (`keep`, otherwise `sidecar_orphan`), `suggestion_code` `finding_<suggestion>`; at most five candidates are a reachable location of their first variant; afterwards the same `orphaned_sidecars`; unknown source `404`. Without `manage` skipped. Read only | SHOULD | task 28 item 3 |
| S68 | Restore from backup, only with `--snapshot FILE`: if the file is missing, the point records the snapshot from `GET /server` (`server_id`, `name`, `key_fingerprint`, `setup`), `/me`, `/devices`, `/sources`, `/titles?limit=200`, `/progress`, `/lists/watchlist` and `/settings` (changeable fields); if it exists, after `cinevia-server restore` (or `install-server.sh --restore`) every one of these fields is the same, the same token works (pairings remain), `setup` is not `open`, and `GET /settings` lists `backup_restored` with `snapshot` not after `at` and a `version`. Without `manage` skipped. Read only; end to end in `scripts/check-first-install.sh` ("Pi broken") | SHOULD | task 32 item 3 |
| S69 | `GET /server` `extensions`: for each listed name from `findings`, `update`, `sources_runtime`, `setup`, `health`, `metrics`, `pairing_waiting`, the associated routes do not answer `404` with `detail_code` `path_unknown` (checked with `GET` or a method the route does not have, and unknown IDs; without effect); an unknown route gives `404` with `detail_code` `path_unknown`. `angle` and `match_reason` are fields (S41, S63). Read only | SHOULD | task 32 item 4 |
| S70 | Data directory of an older version, only with `--old-snapshot FILE`: if the file is missing, the point records on the old server the same queries as S68 (routes with `404` and fields it does not deliver are missing from the snapshot) and `software.version`; if it exists, the current server on the same data directory answers every query, every field delivered back then is the same (lists without order), `setup` is `done`, the same token works, every device paired back then is still `paired`, and `GET /settings` can be read completely (defaults for new fields). Without `manage` skipped. Read only; end to end with the servers of 0.2.0 (fdcab94) and 0.3.0 before setup (2a82413) in `scripts/check-old-data.sh` | SHOULD | task 33 item 2 |
| S71 | With `hls_remux`: a file with text subtitles in HLS (`--file`, a movie with a subtitle file next to it according to `GET /sources/{id}/content`, or an MKV with a text track): every `EXT-X-MEDIA:TYPE=SUBTITLES` with `GROUP-ID`, a `NAME` unique within the group, `URI` and `AUTOSELECT=YES`, `LANGUAGE` as a BCP 47 tag, `FORCED` only `YES`/`NO`; every `EXT-X-STREAM-INF` names the group; every subtitle playlist is `application/vnd.apple.mpegurl` without `EXT-X-MAP`, with `EXT-X-ENDLIST`, the same `EXTINF` as the video playlist and only `.vtt` segments; segments 0, 1, 2, middle and end of each playlist are `text/vtt`, starting with `WEBVTT`, with `X-TIMESTAMP-MAP=MPEGTS:`, cues ascending, each within the time span of its segment (10 s leeway for estimated `EXTINF`). Without a suitable file skipped. Read only; locally with an MKV track and two subtitle files, `hls_two.py` also counts the WebVTT segments | SHOULD | task 33 item 3 |
| S72 | Subtitle files as tracks (server session 40, read only): a file with a subtitle file next to it (`--file`, according to `GET /sources/{id}/content`, otherwise the variants of the first titles): `GET /files/{id}/subtitles` lists the files with `file`, numbers from 10001 in sequence and by name, tracks of the technical data below them, `format` `srt`/`ass`/`webvtt`, `offered` `webvtt` and `raw`, `language` ISO 639-2/B, not `standard`; the first four as WebVTT (`text/vtt`, `WEBVTT`, cues ascending) and in the original (`application/x-subrip`, `text/x-ssa` or `text/vtt` with `charset=utf-8`, valid UTF-8, `Content-Disposition`); `format=images` `406 format_not_available`, the number after the last `404`; negotiation for direct playback with `webvtt` lists the files in the variant's offer with `mode: webvtt` and `file`; in HLS (if offered) the same number of `s<n>.m3u8` in the same order, language and `FORCED`. Without a subtitle file skipped | SHOULD |
| S73 | Files in motion (server session 41, only locally with `--move FOLDER`, `--test-media` and `--scan`; creates its own subfolder in a folder of a source and removes it again): copy a test medium and scan the subfolder, stream `206` and HLS `200`, set progress and watchlist; rename: immediately `503 file_moving` (`code` and `detail_code`) with `Retry-After` for stream, HLS and chapters; after the scan the same `dat-` with the same bytes, the same title with progress and watchlist; delete: `503`, after the scan `404` without `Retry-After`. Without `--move` skipped (never on the Pi) | SHOULD |
| S74 | Update with consideration for viewers (server session 42, extension `restart_announcement`; skipped without it). Always, read only: `GET /events?types=server.` opens (`200`, `text/event-stream`) and delivers only `server.*`; `POST /update/install` with `despite_stream` as text gives `400`, with `despite_stream: true` and a version not on offer `409 no_update` without a run; `GET /update`: `waiting_until` only with `step: wait` and at most ten minutes ahead, `restart_at` only during a run, `reason: stream_running` only with `failed` and `available`. With `--restart-probe` (really installs; only against the throwaway server from `scripts/approval-probe.sh`, never against a real one): while a stream is running `202`, then `running`/`wait` with `waiting_until`, a second attempt `409 update_running`; after the deadline `failed` with `stream_running`, version still `available`, no event; a third attempt `409 stream_running` with `detail_code`; with `despite_stream: true`, `server.restart_announced` (`seconds` >= 1, matching `scheduled_at`, `reason: update`, `version`) arrives in the stream, `restart_at` in the state names the same time, until shortly before `scheduled_at` the old version answers, after that the server reports the new one and `done` |
| S75 | Backup checked (server session 44, read only, does not trigger a backup): if the server has completed a dry run of the restore, `GET /server` and `GET /health` (without token) list the same `backup_checked`; `result` `ok` or `error`, `snapshot` and `at` are times with `snapshot` not after `at`, no absolute path in the `finding`; with `error` a `finding_code` and `/health` `limited` with `backup_not_restorable`, with `ok` without this reason; if `/health` lists the reason without a finding, that is a deviation. With a token allowed to use `GET /settings`, the same finding is there. Without a finding (no dry run yet, older server) skipped; locally after `cinevia-server backup` before the start |
| S76 | Recognize subtitles (server session 46, tier C, only with `--detect`: creates a job, only against a local server). Looks for an MKV file with a PGS or VobSub track (`--file` first); `POST /jobs` with `recognize_subtitles` and `track` gives `201` (or `200` for an open one) with `parameter.format` as the track and `tesseract_language` (`deu` for `ger`), a second time `200` with the same job; track 9999 `400 track_unknown`, without `track` `400 integer_from`, a text track of the same file (also a subtitle file from 10001) `400 track_no_image`, a disc image `400 recognize_subtitles_only_file`; `PUT /jobs/{id}/result` with `text/vtt` to the waiting job `409`; the first image with `rendering=ocr` is a PNG of double width and height, with `border=16` additionally 32 pixels
wider and taller (server session 51), `border` without `rendering=ocr` and `rendering=large` `400`. The check's own job is canceled afterwards. If `GET /jobs/overview` lists a converter with `recognize_subtitles` (reported within the last two minutes; server session 50), it gets up to 90 s to claim; if it claims, S76 waits up to three minutes for `done` with `subtitles_recognized` and checks the new `.ocr*.vtt` as a track from 10001 in `/subtitles` (WebVTT with cues, `track_no_image` for it). So every run puts one more file next to the sample |
| S77 | Ingest state (server session 48, tier A, read only, does not trigger an ingest; needs a token with `manage`, otherwise skipped, likewise without the field): `GET /settings` twice; `ingest.running_since` and `last` are times, `tech_done`, `tech_total`, `last_tech` and `last_seconds` not negative, `tech_done` at most `tech_total`; `step`, `throttle` and `tech_*` only with `running_since`, `last_*` only with `last`; a running pass does not start before the end of the last one; within the same pass `tech_done` does not go back, `last` does not go back; `GET /server` without token does not list the numbers. An unknown `step` is a hint (open list) |
| S78 | Assignment with receipt confirmation (server session 52, tier C, only with `--vergabe`: creates a token with `read`, `play`, `convert` and a `smooth` job, only against a local server without a running converter; needs a token with `maintain` and `manage`). Claims its own job with `confirm_receipt: true` and reports nothing (a converter that dies right after claiming): after about 5 s (4 to 15 s) `status: waiting` without `editor`, message "not confirmed"; a late report from the old converter results in `409 job_reassigned`. Claimed again and confirmed immediately with `PUT .../progress`: still `running` after 7 s. Released (`status: waiting`) and claimed without `confirm_receipt` (older converters): still `running` after 7 s (as before until the deadline). Afterwards the job is canceled and the token revoked. If an older waiting `smooth` job is claimed first, S78 returns it and is skipped |
| S79 | Companion audio (server session 76, read only): if the server lists `companion_audio`, the check looks among the disc images from S41 and the sample for a variant with audio tracks from 20001. Every such track is `eac3` and has a `file_id` (not the variant); `derived_from` names a DTS, DTS-HD or TrueHD track of the same variant with the same language; the variant's own tracks are below 20001. The audio file is not listed in `/titles/{id}/variants`, `GET /files/{file_id}` has `role: companion_audio`, `container: mka` and no picture, `GET /files/{file_id}/stream` with `Range: bytes=0-3` gives `206` with the EBML header. Negotiation with `audio_limited: [dts, dtshd]` offers a track from 20001 (except in remux with `url` to the stream of the audio file); `GET /jobs/overview` has `companion_audio` with `with` between 1 and `affected`. Without such a variant: skipped | SHOULD | task 70 |
| S40 | With `--test-media`: for every test medium (`check/test-media.sh`) there is a variant with its file name; duration, resolution, frame rate, interlacing, HDR, audio tracks (codec, channels, language in the B form), subtitles with `forced`, `chapter_count` and `GET /files/{id}/chapters` match `<name>.expected.json`; `/stream` or `/content/{path}` returns the same bytes as the file at the start and in the middle. Without test media on the server: skipped | SHOULD | W1, W4 |

Tiers B and C (`--stufe B`, `--stufe C`) additionally check the counterparts to 2.6 and 2.7. The
device is the one from the pairing in S11; it holds its stream with the device token. Control,
observation and maintenance use `--token` (permissions `read`, `play`, `control`, for C also
`maintain`). Without `--token` the device token is also the control token; "only to the target
device" (S29) and "foreign token" (S30) then cannot be checked and appear as a hint in the report.

| No. | Point | | Ref. |
|---|---|---|---|
| S25 | `GET /devices` contains the paired device, `GET /devices/{id}` returns it; unknown device `404` | MUST | |
| S26 | `PATCH /devices/{id}` with its own token takes over `capabilities`; empty object `400` | MUST | B4 |
| S27 | `POST /devices/{id}/playback` to a device without an open stream: immediately (under 2 s) `409` `device_unreachable` | MUST | section 4 |
| S28 | The device is `connected` while its stream is open, and no longer after closing it (within `--sse-seconds`) | MUST | B1 |
| S29 | `playback` and `commands` give `202` with acknowledgment; `device.command` with `command_id`, SSE `id` and `event` arrives at the target device and on no other stream; unknown command `400` | MUST | B2, T24 |
| S30 | `PUT /devices/{id}/state` with its own token `204`, `playback.state` appears in the stream and in `GET /devices/{id}`; with a foreign token `403` `permission_missing` | MUST | B3 |
| S31 | `Last-Event-ID` of an event from S28 to S30: all later ones follow, in order, without the named one, without `stream.gap` | MUST | B1, T22 |
| S32 | unknown `Last-Event-ID`: the first event is `stream.gap` | MUST | B1, T23 |
| S33 | `types=playback.` delivers only `playback.*` (and `stream.gap`) | SHOULD | |
| S34 | `GET /review`: only `open` and `suggestion`, `open` first, every item with `reason`; `status=suggestion` filters; all pages (as in S13) without duplicates, count equals `total` | MUST | P1 |
| S35 | `GET /titles/{id}/identity` with a strong `ETag`; unknown title `404` | MUST | P2 |
| S36 | `PUT` with a matching `If-Match`: `200`, new `ETag`; with the old one `412` `etag_stale` (SHOULD: with `current`). The check restores the title afterwards (`null` deletes a field) | MUST | P2, T27 |
| S37 | locked title without `locked: false`: `409` `title_locked`, title and `ETag` unchanged | MUST | P2, T28 |
| S39 | `GET /titles/{id}/check-reports`: a list of `CheckReport`, newest first, each with `menus: not_checked` and a consistent `result`; `last_check` in the title names the newest; unknown title `404`; `PUT` with `passed` and a deviation `400` (writes nothing) | MUST | |
| S42 | Last (tier B, with `--token`): `DELETE /tokens/{id}` of the device token from S11, then `GET /devices/{id}` `200` with `status: unpaired` and not `controllable`, also in `GET /devices`; `DELETE /devices/{id}` `204`, then `404`. If `--token` may not remove it (`403`, without `manage`), the device stays unpaired and the report names it | SHOULD | R6 |

The file for S18 to S23 comes from the first offer of S15, otherwise from `--file`; if the server
has no titles, the check takes (with a hint in the report) the first file from `GET /files`.

## 4. What the server guarantees in return

So that clients can rely on it, the following applies to every server that reports `2.x`:

- No fields are removed or reinterpreted within `2.x`; new fields are optional only. The exception
  were the pre-releases before `1.0.0`: since `1.0.0-rc.1` a renamed field remains an alias for one
  version (accepted in requests, also present in responses, header `Deprecation` per RFC 9745) and is
  dropped with `1.0.0`; a client uses the new name. Today: `conversion_per_day` (old
  `conversions_per_day`), MCP lists `after` (old `from`).
- Error codes (`code`) stay stable; new codes are only added.
- Range per RFC 9110 for all `/stream` and `/content` paths.
- `negotiate` never suggests a variant that does not fit the reported capabilities; it evaluates
  `capabilities.rules`, and a reason caused by a rule names it (`rule`).
- Devices that are not connected are reported immediately as `device_unreachable`, never silently
  buffered.

## 5. Open

- Test mode and a test server for clients do not exist yet. The MCP example server has a tier A REST
  layer (`/api/v2`: server, pairing, search, titles, negotiation, Range stream with synthetic bytes,
  event stream with keep-alives), plus tiers B and C, and passes 3.4 in all three tiers; it still
  lacks the fault switches (`503`, `307`, certificate change, `stream.gap`).
- Synthetic test files (10 s per container) still have to be generated (converter or ffmpeg on the
  development machine, once, result into the repo).
- Whether DNS-SD becomes mandatory for tier A: not possible on web clients, therefore SHOULD for now.
