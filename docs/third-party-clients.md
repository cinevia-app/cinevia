# A third-party client in one day

A guide for developers building their own client for Cinevia: from the first `GET /server` to the
check report. The model is the reference client in the browser (`clients/reference-web`), which gets by
with nothing but `protocol/openapi.yaml` and `protocol/conformance.md`. The numbers in square brackets
(G1, K2, W4 ...) are the requirements from `conformance.md` section 2. Whatever is a MUST there applies
to the level A mark.

`openapi.yaml` is always authoritative. The examples below are real responses from the example server
(shortened, `access` and tokens masked). Field names and values may still change until version 2.0.0
is final.

## Plan for the day

| Time | Step | Section |
|---|---|---|
| 1 h | Set up the check server and test media, `GET /server` | 1, 2 |
| 1 h | Pair, store the token, unpair | 3 |
| 1.5 h | Title list with cursor, search as you type, show status | 4 |
| 1.5 h | Determine capabilities, negotiate, choose an offer, explain a rejection | 5 |
| 1.5 h | Playback (Range or HLS), audio, subtitles, chapters | 6, 7 |
| 1 h | Read progress, report it, resolve conflicts | 8 |
| 0.5 h | Errors by `code` | 9 |
| 1 h | Check with the test media, submit the check report | 10, 11 |

Level B (remote control via `GET /events`) and level C (maintenance) are not part of this day.

## 1. Preparation

**Check server.** Until the check mode exists (`conformance.md` 3.1), the example server from
`CineviaMCP` serves as the counterpart. It has the example catalog (a movie with DTS-HD and PGS, series
episodes in a disc image, a DVD, UHD with DV 7 ...) and, with `--test-media`, eight real small media files:

```bash
check/test-media.sh                         # creates check/test-media/ (ffmpeg, python3; ~12 s, 70 MB)
cd CineviaMCP
swift run mcp-example-server --port 8799 --token secret --test-media ../check/test-media
```

Or as a container, with the test media under `/test-media`:

```bash
docker build -f check/Dockerfile -t protocol-check .
docker run --rm -p 8799:8799 -e MCP_TOKEN=secret protocol-check \
    mcp-example-server --host 0.0.0.0 --port 8799 --test-media /test-media
```

`--token secret` is a fixed token with all permissions, handy for `curl`. The client should still pair
by itself (section 3).

**Limits of the example server.** It speaks plain HTTP only, without TLS, so K3 (key pinning) cannot be
checked there. It offers HLS remux but serves nothing under `/hls/...`. It sends no CORS headers. For
TLS, HLS and the final sign-off you also need a run against a real server (`cinevia-server`, for example
on a Raspberry Pi; for setup see `docs/server.md`).

**Browser clients.** The real server serves files from its `webFolder` under `/web/` (the reference
client, for instance) and sends CORS headers only to its own address and to the origins in
`corsOrigins` in the configuration. A browser client served from anywhere else must be listed there.
For development, the reference client's development server serves the page and forwards `/api/` to a
real server, with an SPKI pin:

```bash
cd clients/reference-web
python3 tools/dev-server.py --server https://<server>:48443 --pin <key_fingerprint>
```

## 2. Connecting [G1, G2, G6, G7]

Everything lives under `/api/v2/`. First, `GET /server` (without a token):

```json
{
  "extensions": ["mcp", "findings", "update", "sources_runtime", "setup", "health", "metrics", "pairing_waiting"],
  "name": "Example server",
  "pairing_open": true,
  "protocol_version": "2.0.0",
  "protocol_versions": ["1.0.0-rc.1", "2.0.0"],
  "server_id": "srv-example",
  "software": { "name": "mcp-example-server", "version": "0.1.0" }
}
```

- [G1] If `protocol_versions` contains no version with major number 2, the client reports
  "Server too old/too new" and makes no further calls.
- [G2] Ignore unknown fields and unknown values of open lists. New codecs, status values or event
  types must not cause a crash; the decoder must read enums as open.
- Offer newer operations only if their name is listed in `extensions` (`findings`, `update`,
  `sources_runtime`, `setup`, `health`, `metrics`, `pairing_waiting`; fields `angle`,
  `match_reason`). Servers before 0.3.0 do not list them: then the versioning rule applies, and a
  missing route answers `404` with `detail_code` `path_unknown` (check point S69).
- [G6] Durations and positions are seconds (floating point), points in time are RFC 3339 in UTC.
- [G7] `User-Agent: my-client/0.3.0`. Where the platform forbids this (browsers), the name goes in
  `client` of the pairing request.

The real server additionally reports `key_fingerprint` (SHA-256 of the SPKI, Base64). K3 needs it.

In the reference client: `core/connection.js` (`Connection`, `ProtocolError`, `normalizeAddress`).

## 3. Pairing [K1 to K6]

**Discovery [K1].** Manual entry of address and port is required; DNS-SD `_cinevia._tcp` (TXT
`version`, `name`, `fingerprint`, `path`) is recommended.

**Request pairing [K2].** `POST /pairing` without a token:

```json
{ "device_name": "My Client", "device_kind": "web", "platform": "web",
  "client": { "name": "my-client", "version": "0.3.0" } }
```

Response `201`:

```json
{ "code_length": 6, "device_name": "My Client", "valid_until": "2026-11-09T19:25:27Z",
  "id": "pair-2ee1789d", "status": "waiting" }
```

The six-digit code appears on the server (web interface, startup output, log), never in the response.
The client tells the user where to find it and asks for it. With the example server it is in the log:
`Pairing pair-…: device "My Client" (web, web) is requesting pairing. Code 123456, valid until …`.

**Confirm.** `POST /pairing/{id}/confirm` with `{"code": "123456"}`. A wrong code yields `400` with
`code: code_wrong` and the number of remaining attempts in `detail`. On success you get `200`:

```json
{ "device_id": "ger-0011", "permissions": ["read", "play", "control"],
  "token": "mh1_…", "token_id": "tok-0001" }
```

The token is returned only this one time. From now on, send `Authorization: Bearer mh1_…` with every
request.

- [K3] TLS: on first contact, compare the fingerprint with the one from TXT or `GET /server`, store it,
  and verify it on every connection. A renewal with the same key does not change it. If it differs
  later, the client aborts and warns; it continues only after explicit confirmation.
- [K4] Keep the token only in the platform's secure storage (Keychain, Android Keystore, Credential
  Locker), never in settings or logs.
- [K5] "Unpair device": `DELETE /tokens/{token_id}`, response `204`. `401` or `404` count as done.
- [K6] Never log, share or display URLs containing `access=` (section 6).

In the reference client: `core/catalog.js` (`requestPairing`, `confirmPairing`, `unpair`),
`core/storage.js`.

## 4. Catalog and search [S1 to S5, G5, G8]

`GET /titles?limit=50` returns one page; if there are more, `next` holds a cursor for
`GET /titles?after=<next>` [G5]. Never assume that one page is everything.

`GET /titles?search=testmedium%20h264` while typing [S1]: at most every 150 ms [G8], and cancel
superseded requests (`AbortController`, `URLSessionTask.cancel()`). The search is typo-tolerant
("divde" finds "The Divide").

```json
{
  "items": [
    { "kind": "movie", "id": "tit-0106", "year": 2026, "runtime_expected": 10.01,
      "poster": "/api/v2/titles/tit-0106/images/poster", "relevance": 1, "status": "open",
      "title": "Testmedium h264-1080p23976-sdr", "available": true }
  ],
  "total": 2
}
```

- [S2] `status` is `confirmed`, `suggestion` or `open`. Everything except `confirmed` gets a visible
  marker.
- [S3] `available: false` means the source cannot be reached right now. Show the title, but do not
  make it playable.
- [S4] Group series episodes by `series.season` and `series.episode`.
- [S5] Load images via `/titles/{id}/images/{kind}?width=` in a suitable size, with `If-None-Match`.

`GET /titles/{id}` returns the full title with `variants` (one `File` each, with `tech` and
`locations`) and `progress`.

## 5. Negotiation [W1 to W3, W5, W9]

Before every playback, `POST /playback/negotiate` [W1]. The client honestly reports what the device
decodes or passes through, not what the file extension suggests:

```json
{
  "title_id": "tit-0106",
  "capabilities": {
    "container": ["mp4", "hls"],
    "video": ["h264", "hevc"],
    "hdr": ["sdr"],
    "audio": ["aac", "ac3", "eac3"],
    "subtitles": ["webvtt"]
  },
  "languages": ["de", "en"]
}
```

Known platform dependencies belong in the capabilities as `rules` (e.g. webOS: no DTS at 2160p and
above) instead of leaving out the codec entirely. `max_bitrate` should be measured or conservatively
estimated. A client that can only do HLS reports `container: ["hls"]` and receives only remux offers
[W5].

Response for the H.264 test medium:

```json
{
  "title_id": "tit-0106",
  "offers": [
    {
      "rank": 1, "kind": "remux", "protocol": "hls", "container": "hls", "suitability": "full",
      "limitations": [], "file_id": "dat-0106", "location_id": "so-0106",
      "video_codec": "h264", "hdr_effective": "sdr", "frame_rate": 23.976, "bitrate": 6159371,
      "audio": [
        { "track": 1, "codec": "ac3", "language": "ger", "via_core": false },
        { "track": 2, "codec": "eac3", "language": "eng", "via_core": false },
        { "track": 3, "codec": "aac", "language": "fre", "via_core": false }
      ],
      "subtitles": [],
      "url": "/api/v2/files/dat-0106/hls/master.m3u8?access=…"
    }
  ],
  "rejected": []
}
```

- [W2] Take the offer with the lowest `rank` that the client can really play. With
  `suitability: limited`, show the `limitations` ("DV 7 as HDR10", "DTS-HD core only").
- [W3] If `offers` is empty, show the reasons from `rejected` and the `suggestion`. For the DVD with
  the same capabilities:

```json
{
  "title_id": "tit-0102",
  "offers": [],
  "rejected": [
    { "file_id": "dat-0102",
      "reasons": [ { "code": "container", "text": "The device cannot read a disc folder with mpeg_ps" } ] }
  ],
  "suggestion": {
    "action": "request_conversion",
    "job": { "kind": "conversion", "file_id": "dat-0102",
             "target": { "container": "mp4", "video": "hevc", "audio": "eac3", "max_bitrate": 30000000 } },
    "text": "The device cannot read a disc folder with mpeg_ps. Request a conversion (create_job)?"
  }
}
```

- [W9] Send the `job` as `POST /jobs` only when the user presses a button, never on its own.

In the reference client: `core/capabilities.js` (capabilities from `canPlayType` and
`MediaSource.isTypeSupported`), `core/negotiate.js` (`negotiate`, `chooseOffer`,
`explainRejection`).

## 6. Playback [W4, W5, K6]

The offer's `url` is relative to the server address and carries `access=`. It is valid without an
`Authorization` header, so that a native player can open it directly, and it expires [K6].

**`protocol: range`** [W4]: single files (`/files/{id}/stream`) and, for disc images and disc folders,
`disc_image_content` (`/files/{id}/content/<path>`, such as `BDMV%2FSTREAM%2F00000.m2ts`). The client
requests with `Range: bytes=...` and handles:

| Status | Meaning | Client |
|---|---|---|
| `206` | Part as requested | play |
| `200` | Server ignores Range | abort with a message, do not load the whole file |
| `416` | Range out of bounds | start over |
| `307` | Federation | follow `Location`, keep `access` |
| `503` | Source offline | clear message, respect `Retry-After` |

Seeking means a new Range request, not preloading the file.

**`protocol: hls`** (extension `hls_remux`): `master.m3u8`, then the playlists and segments (fMP4) it
names. Repackaging only, no re-encoding: video unchanged, audio only in HLS-compatible tracks (AAC,
AC-3, E-AC-3), text subtitles as WebVTT, image subtitles via `/subtitles`. For disc images,
`?playlist=` selects the playlist. With the example server this URL is dead (section 1).

The reference client plays in the native `<video>` element: HLS only where the browser supports it
natively (Safari), Range only for MP4. An MKV-capable player reports `mkv` in `container` and then also
receives `original` via Range.

## 7. Audio, subtitles, chapters [W6 to W8]

- [W8] Choose the audio track according to the user's `languages`, and let the user switch it during
  playback. Watch out for language codes: the catalog uses ISO 639-2 (B form, `ger`, `fre`), HLS
  `LANGUAGE` uses BCP 47 (`de`). Compare only the primary language (`core/negotiate.js`,
  `hauptsprache`).
- [W6] Subtitles from the container or via `/files/{id}/subtitles/{track}` (WebVTT; for image
  subtitles, an image timeline). Show forced subtitles (`forced: true`) for the selected audio language
  by default.
- [W7] Chapters via `GET /files/{id}/chapters` (for disc images with `?playlist=`):

```json
{ "items": [ { "number": 1, "start": 0, "title": "Chapter 1" },
             { "number": 2, "start": 2.5, "title": "Chapter 2" } ] }
```

## 8. Progress [F1 to F4]

- [F1] Before starting, `GET /progress/{title_id}`. `404` means there is no saved position yet.
  Otherwise offer "Resume at 45:12".
- [F2] `PUT /progress/{title_id}` on pause, stop, leaving, and during playback at most every 10 s.
  `changed_at` is the device's clock (ahead of the server's clock it counts as the server's time):

```json
{ "position": 600.0, "duration": 6721.0, "file_id": "dat-0001", "changed_at": "2026-11-09T20:00:00Z" }
```

- [F3] If the server has a newer position, it answers `409` with `code: progress_stale` and the
  position in `current`. The client adopts it instead of blindly overwriting it.
- [F4] The position belongs to the title, not to the file: switching variants keeps the position.

The client may set `watched`. If it is missing, the server sets it from 92 % of the duration on.
`DELETE /progress/{title_id}` (response `204`) resets the position.

In the reference client: `core/catalog.js` (`getProgress`, `setProgress`) and
`core/progress.js` (`ProgressReporter`, 10 s interval, report on pause and on leaving).

## 9. Errors [G3, G4]

Every error comes as `application/problem+json`:

```json
{ "type": "about:blank", "title": "Unauthorized", "status": 401,
  "code": "not_authenticated", "detail": "Token missing (Authorization: Bearer ...)" }
```

- [G3] Base decisions only on `code`, never on `title` or `detail`. Show `detail` when no text of
  your own fits.
- [G4] `401`: offer to pair again. `403`: a permission is missing, show a hint. `404`, `409` depending
  on the call. `429` and `503`: wait for `Retry-After`, do not retry immediately.

## 10. Checking with the test media

The test media (`check/README.md`, section on test media) have known nominal values in
`check/test-media/<name>.expected.json`. On the example server with `--test-media` they are the titles
`tit-0101` to `tit-0108` ("Testmedium <name>"). What you see and hear during playback:

- **Strip at the top of the picture**: on the left, a bit field with the frame number (white/black
  marker, then 24 bits, white = 1), next to it a flash field that is white in the first frame of every
  full second, and below them the frame number and timecode as digits. After jumping to chapter 2 of
  the H.264 medium (2.5 s), frame 60 must be shown (2.5 × 23.976). Position and size of the strip are
  given in `video.zaehler`; a capture can read it without text recognition.
- **Audio**: a test tone per track, 440 Hz German, 660 Hz English, 880 Hz French; channel k is
  10 Hz × k higher, plus a click every full second. An audio track switch is therefore audible, a
  swapped channel measurable, and the click against the flash field shows the offset between picture
  and sound.
- **Subtitles**: `U01 00:00:01.000` and so on at the times given in the nominal values; the forced
  track shows `F01 00:00:05.000` from 5 to 6 s.
- **Cases**: H.264 1080p23.976 (three audio tracks, two subtitle tracks, four chapters), HEVC HDR10
  2160p (HDR fallback), PAL 25 fps with SAR 64:45 (aspect ratio), 1080i29.97 with hard 3:2 pulldown
  (fields, pattern 2, 3, 2, 3), the same as M2TS, a BDMV with two clips (transition at 6.006 s without a
  jump in the counter) and a VIDEO_TS with two chapters (the second at 6.0 s).

The server itself is checked by `proto-check` (check point S40 compares tech data, chapters and bytes
with the nominal values). There is no automatic check for the client yet. Until the check server
records requests (`conformance.md` 3.1), the developer works through check steps T01 to T21 and T29
from `conformance.md` 3.2 by hand and documents them with a log and a screenshot. A client log that
records every request with method, path (without `access`), status and time is helpful. T07 (interval
>= 150 ms), T11 (Range requests only) and T19 (report at most every 10 s) can be read directly from it.

Without TLS on the example server, T05 (K3) and T12 (`307`) remain open; use a real server for those.

## 11. Check report

The client submits the report on a run with `PUT /titles/{title_id}/check-reports` (permission
`maintain`, so with a token that has it). For each variant, device model and software, the server keeps
only the newest report. Schema `CheckReport` in `openapi.yaml`, levels in `docs/test-bench.md`:

```json
{
  "file_id": "dat-0106",
  "checked_at": "2026-11-09T18:30:00Z",
  "check_plan": "1",
  "device": { "model": "MacBook Pro (M3)", "kind": "web", "output": "built-in display, SDR" },
  "software": { "name": "my-client", "version": "0.3.0 (17)", "system": "macOS 27.0",
                "engine": "Safari 27 <video>" },
  "levels": ["reference_disc"],
  "result": "deviations",
  "deviations": [
    { "feature": "chapters", "nominal": 5.0, "actual": 5.047, "severity": "should", "time": 5.0,
      "message": "Jump to chapter 3 lands on frame 121 instead of 120" }
  ],
  "not_checked": [ { "feature": "audio_channels", "reason": "Browser downmixes 5.1 to stereo" } ],
  "menus": "not_checked"
}
```

- `levels`: `reference_disc` for the test media, `inner` for measurements via app control,
  `reference_comparison` against ffmpeg, `outer` via HDMI capture.
- `deviations` is empty if and only if `result` is `passed`. `feature` is an open list (`duration`,
  `chapters`, `frame_rate`, `resolution`, `hdr`, `audio_track`, `audio_channels`, `audio_offset`,
  `subtitle_time`, `subtitle_track`, `jump`, `fortsetzen`).
- `menus` is always `not_checked`: the server does not play disc menus.

The example server accepts the report (`200`, with `id`) and returns it under
`GET /titles/{id}/check-reports`. For the mark, this must be accompanied by the report on the check
steps from section 10, including the client version (`conformance.md` 3.3).

## 12. Documenting deviations

Whatever a platform does not allow is stated openly in the report, together with the substitute. The
reference client shows how (`clients/reference-web/README.md`, section on deviations from the
conformance requirements):

| No. | Deviation in the browser | Substitute |
|---|---|---|
| K3 | The page cannot see the certificate. | The development server pins the SPKI; under the server's `/web/`, protection comes from the connection the user trusted on first visit. The pairing view shows the fingerprint for comparison. |
| K4 | No keychain, only `localStorage`. | Unpairing revokes the token and deletes the entry. |
| G7 | `User-Agent` cannot be set. | Name and version in `client` of the pairing request. |
| – | No events (SSE): `EventSource` does not send an `Authorization` header. | Not needed for level A; it would work with `fetch` and a stream. |

## References

| What | Where |
|---|---|
| REST interface, schemas, examples | `protocol/openapi.yaml` |
| Requirements, levels, check steps | `protocol/conformance.md` |
| MCP tools (for script clients) | `protocol/mcp.md` |
| Reference client | `clients/reference-web/` (`core/*.js`, tests in `test/`) |
| Test media, server checks, container | `check/README.md` |
| Test bench, levels, features | `docs/test-bench.md` |
