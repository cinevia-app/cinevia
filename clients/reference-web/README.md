# Reference client in the browser

Proof that a third-party client gets by with only `protocol/openapi.yaml` and `protocol/conformance.md`:
plain HTML, CSS and JavaScript, without a build step and without third-party packages. First recommendation
from docs/plattformen-analyse.md (sections 4 and 5.3).

Flow: enter the server address, pair with a PIN, browse the title list with search and cursor (the search is ranked
by the server; hits outside the title are named in the list as "found in: cast" etc. from `match_reason`), open a
title with its variants and technical details, negotiate playback, play it in the native `<video>` via the
HLS remux offer, report progress and resume next time. Audio track and subtitles can be chosen as far as HLS
carries them; image subtitles (PGS, VobSub), which HLS does not carry, the client fetches as images from the
server (extension `subtitle_images`, below). Chapters come from `GET /files/{id}/chapters`.
A saved audio and subtitle offset of the variant (`GET /files/{id}/offset`) is shown below the video; the
browser cannot apply it (the app does that).

## Structure

| Path | Content |
|---|---|
| `core/` | Protocol without DOM: `connection.js` (URL, token, errors by `code`, G1/G3/G4), `catalog.js` (pairing, titles, chapters, progress), `capabilities.js` (W1), `negotiate.js` (W2/W5/W8), `progress.js` (reporter, G8), `storage.js` (localStorage), `profiles.js` (load and switch profiles; the selection sits at the top of the header, PIN on request), `messages.js` (message codes in English, G3a). Every rule carries its number from conformance.md in a comment. |
| `core/catalog.js`: posters (server session 61) | `posterDisplay` reads `images.poster`, `poster_origin` and `poster_attribution`: `candidate` and `thumbnail` are shown fitted (16:9 area, `object-fit: contain`), never cropped to portrait; posters, unknown origin and older servers in portrait as before. `imageAttribution` turns the attribution into the line below the image: author, license (link to the license text), source (link to the page of the image); only `https` addresses become links. `window.referenceWeb.state().poster` names origin, fit, parts of the attribution, size of the image and of the area. |
| `core/text-tracks.js` | Subtitle group in HLS (server session 40): recognize the text tracks of the MKV and subtitle files as TextTracks of the `<video>` (forced, SDH, file), default from the remembered choice (language and SDH or "off", `localStorage` via `storage.js`), otherwise forced subtitles in the audio language automatically; they follow the audio until the user chooses. |
| `core/subtitles.js` | Image subtitles (W6, server session 29): image tracks of the variant (for a conversion without its own, those of the original, `derived_from`), schedule `format=images` with `503 subtitle_being_read` (progress, `Retry-After`), forced track of the audio language, content rectangle and placement (axes separate, anamorphic DVD), `ImageLoader` with at most two requests in flight and preloading. |
| `core/admin.js` | Administration (server session 25): jobs with overview, enqueue (preview, then create), retry, cancel; settings (form, validation, changed fields only); sources with orphaned sidecars and cleanup; server status from `/server` and `/health`; `progressLine` (server session 45): ingest, tech, backup and its check in one line with status and next step, from `ingest` and `backup_*` in `/settings`. `recognize_subtitles` (server session 47): track and language in the line, result as a track from 10001 (`recognizedTrack`), `nextStep` from `missing` of the converters in the overview, created from the title page (`recognizeSubtitles`, form only with `manage` from `GET /me`). Pages `#/jobs`, `#/settings`, `#/sources`, `#/server`; operation in docs/operations.md. |
| `core/setup.js` | Setup of a fresh server (server session 31): `setup: open` in `/server` leads to the page `#/setup` instead of pairing: first access (`POST /setup`, only from the local network), disks with suggested folders (`GET /setup/drives`, folders inside a chosen one drop out), create sources (`POST /sources`), converter defaults, waiting pairings with code (`GET /pairing`, every 3 s). Later via "Setup" in the navigation. |
| `core/events.js` | Event stream (server session 42): SSE via `fetch` (EventSource cannot send a token), reader for blocks in chunks, reconnect with `Last-Event-ID`; `RestartState` turns `server.restart_announced` and `server.restart_canceled` into the hint "Server restarts in n s" above every view. Only with the extension `restart_announcement`, filter `types=server.` |
| `core/keyboard.js` | Operation without a mouse and with a screen reader (server session 43): what Escape closes, focus on a change of view, `Announcer` (the same text not twice, running states at most every 15 s), announcement of the restart, new pairings, button names with context. Operation in docs/operations.md "Operation without a mouse"; `window.referenceWeb.accessibility()` to look it up. |
| `index.html`, `style.css`, `app.js` | User interface. `app.js` builds the DOM only via `textContent`, never via `innerHTML`. |
| `core/language.js`, `core/texts.js`, `core/locale-de.js` | UI language (server session 55): every text the client sets itself is in `texts.js` (English, the base) and `locale-de.js` (German, complete). `t(key, values)` fills in `{name}`; in `index.html` elements carry the key as `data-t` (text) or `data-t-placeholder`, `data-t-aria-label`, `data-t-title`. It is chosen in the header ("Language": like the browser, Deutsch, English; remembered in `localStorage`), otherwise the first browser language that exists, otherwise English. `<html lang>` follows the choice so that screen readers read the live regions in the right language; `messages.js` translates server messages by their code into the same language. The protocol stays unchanged. |
| `tools/dev-server.py` | Development server (standard library only): serves the folder and forwards `/api/` to a server, with an SPKI pin. |
| `test/core.test.mjs`, `test/admin.test.mjs`, `test/setup.test.mjs`, `test/keyboard.test.mjs`, `test/openapi.test.mjs` (every path from `core/` is in openapi, every job kind in the filter) | Tests for the core with a fetch mock: `node --test test/*.test.mjs` (from Node 20; Node 24 reads a folder as argument as a module and aborts, Node 26 accepts it again). |
| `test/language.test.mjs` (server session 55) | Both languages with the same keys, placeholders and markers, no German leftovers in English, every used key present, choice by browser and switch, core texts in English. The other core tests run in English (`setLanguage("en")`); `setup.test.mjs` goes through the setup end to end, `accessibility.test.mjs` also checks the views with `de-DE` and the switch. |
| `test/accessibility.test.mjs` (server session 50) | In a real browser against a throwaway server: sets it up via `/web/` and checks every view (setup, pair, title list, title, review, jobs with enqueue, settings with backup, server, sources with an opened source) with axe-core (WCAG 2.2 A/AA and best-practice, light and dark) and a keyboard-only pass (Tab until out, Shift+Tab back, role and name from the accessibility tree, visible focus, nothing hidden reachable, Enter and Escape). Needs `cd test && npm ci` (playwright-core and axe-core, test dependencies only, not in `dist/web`), Chromium (`npx playwright-core install chromium-headless-shell`) and a build of `cinevia-server` (`CINEVIA_SERVER` or `.build/debug`); if something is missing it is skipped, in CI (`ACCESSIBILITY_REQUIRED=1`) not. `ACCESSIBILITY_SHOW=1` prints tab sequences and axe results per view. |
| `test/safari.html`, `test/safari.js` | Flow test in a real browser, without WebDriver (see below). |

The page provides `window.referenceWeb.state()`. It returns only numbers and states (view, list, offer,
`readyState`, `currentTime`, audio tracks, progress), never tokens or access URLs.

## Starting

The server sends no CORS headers (see findings). Page and API therefore need the same origin. The server
itself serves the folder under `/web`; for development the development server does that:

```bash
cd clients/reference-web
python3 tools/dev-server.py --server https://pi.local:48443 \
    --pin rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ=
open http://127.0.0.1:8000/
```

Leave the address field empty, then the same origin applies. `--pin` is the `key_fingerprint` from
`GET /server`. Without `--pin` the development server does not check the key and warns.
It masks access URLs and tokens in its log (K6).

`python3 -m http.server` is enough only if the server allows CORS and the browser trusts the certificate.
Neither is the case today.

Instead of pairing, a token can be entered under "Enter token by hand", for example one from
`cinevia-server token create --name Web --permissions read,play`.

### Flow test

```bash
python3 tools/dev-server.py --server ... --pin ... \
    --pairing-log /path/to/server.log --test-report report.jsonl
open -a Safari "http://127.0.0.1:8000/test/safari.html?title=tit-235&direct=https://192.168.178.148:48443"
```

`test/safari.html` loads the app in an iframe (same origin) and operates it via the DOM: pair, page further,
search, open a title, negotiate, play, switch the audio track, jump, pause, reload and resume; before that a
keyboard round (every admin view: focus on the heading, no element without a name, no positive tabindex; open a
source and close it with Escape, steps `keyboard`, `keyboard-escape`, `keyboard-escape-empty`). Afterwards it
deletes the progress and unpairs, also after an abort. It reports every step as a JSON line to
`POST /_test/report`. It gets the pairing code via `GET /_test/code` from the mirrored server log
(`ssh ... tail -F log > server.log`). Both test endpoints exist only with the two switches.

A WebDriver run with `safaridriver` would need `sudo safaridriver --enable`. That is not enabled on this
VM, hence the flow test without WebDriver.

### Subtitles in HLS

The server lists all text subtitles (tracks of the MKV and files like `Film (2001).de.srt` next to it) in the
group `ut` with `DEFAULT=NO`; the client decides which one runs at the start (`core/text-tracks.js`): the
language chosen last (with SDH if there was one), otherwise forced captions in the language of the audio
(the selection shows "automatic"; a change of audio takes the matching forced track). The client remembers
"Off" too; forced captions still appear then. Subtitle files carry "(file)" in their name.

### Image subtitles

Tracks from `GET /files/{id}/subtitles` with `images` in `offered` appear in the subtitle selection as
"Images from the server". Once chosen, the client fetches the schedule; if the server is still reading the track
(disc images, M2TS), the line below shows the progress and asks again after `Retry-After`. The PNGs lie as their
own layer (`#imageSubs`) over the video, scaled by `resolution` to the visible picture (bars taken into account);
the currently visible ones and the next ones (up to 30 s) are loaded, at most two at a time, the 24 used last
are kept. Without chosen subtitles the client takes the forced image track in the audio language, otherwise the
only forced one (like the app). `state().imageSubs` names track, status, number of entries and the visible
rectangles in pixels.

Checked on 10.11.2026 in Safari 27 (flow test `?title=tit-15&jump=5&search=bildtitel`) against a local <!-- language-check: german-data (search term of that run) -->
server with an MKV from the test media (H.264, AC-3, two VobSub tracks from `dvd-pal-untertitel`, the
English one marked as forced, one PGS track from `bdmv-untertitel`), played as HLS remux: the forced track 4
chosen automatically; all three tracks visible, rectangles in the content rectangle 672x378 at x=160
recalculated (VobSub `x=100, y=460, 200x40` -> 253, 302, 187x26; PGS `x=100, y=900` -> 195, 315);
"Off" empties the layer.

## Deviations from conformance.md

| No. | Requirement | In the browser |
|---|---|---|
| K3 | Pin the key (SPKI) | Not possible in the browser: the page does not see the certificate. The development server pins in its place; under `/web` the connection the user trusted on the first visit protects it. The pairing view shows the fingerprint for comparison. |
| K4 | Store the token securely | There is no keychain, only `localStorage` (key `reference-web.connection`). "Unpair" revokes the token (`DELETE /tokens/{id}`) and deletes the entry. |
| G7 | `User-Agent` with client and version | The browser does not allow setting `User-Agent`. Client and version are in `client` of the pairing (`reference-web 0.1.0`). |
| – | Events (SSE) | Used only for the restart announcement (`core/events.js`). `EventSource` cannot send an `Authorization` header; the client reads the stream with `fetch`. |

## Findings against the Pi (09.11.2026)

Server `https://192.168.178.148:48443`, binary of 08.11.2026, `extensions: ["hls_remux"]`, 476 titles.
Tested with Safari 27.0.1 (macOS 27 in the VM) and Chrome 156. (The server spoke protocol v1 then; names below
are the current v2 names.)

**CORS missing.** `OPTIONS` returns `405` with `allow: GET, HEAD`, and no response carries
`Access-Control-Allow-Origin`. A `fetch` with `Authorization` from another origin therefore already fails at
the preflight. Consequence: nothing works without a proxy or `/web` on the server.

**Self-signed certificate.** Even before CORS matters, the browser refuses the connection to the Pi. Safari
reports "TypeError: Load failed", Chrome "Failed to fetch". An `<img>` on the same address fails as well,
although images need no CORS; that points to the certificate. The HLS offer directly in the `<video>` (with
`access`, so without a header) ends with `MediaError` 4. A user would first have to open
`https://<server>:48443/` and explicitly trust the certificate. Under `/web` that happens on the first visit
anyway, so delivery by the server is the right way.

**Safari: HLS works.** With `tit-235` (MKV, H.264, seven AC-3 tracks, one DTS track, 19 subtitles):

- Capabilities: container `mp4`, `hls`; video `h264`, `hevc`, `av1`; HDR only `sdr` (the VM has no
  HDR screen); audio `aac`, `ac3`, `eac3`, `flac`, `opus`, `alac`; subtitles `webvtt`.
- Negotiation yields one offer: `remux`/`hls`, restricted. The DTS track is not playable, and the 19
  subtitle tracks are not in the remux.
- Playback in 1920×1080, duration 9872.9 s, `readyState` 4. The master playlist has `EXT-X-VERSION:7`, an
  AUDIO group `ton-ac-3`, `CODECS="avc1.640029,ac-3"` and fMP4 segments of about 6 s.
- `video.audioTracks` returns all 7 tracks with `language` in BCP 47 (`en`, `fr`, `de`, `it`, `es`,
  `th`). The app enables the German track per `navigator.languages`; switching to another one continues
  without interruption.
- A jump to 600 s and pause work. Three `PUT /progress` with `200` follow, the display reports
  "Progress 10:02 saved". After a reload the title view offers "Resume at 10:02".
- `video.textTracks` is empty because the remux carries no subtitles.

**Chrome 156: no offer for typical files.** `canPlayType("application/vnd.apple.mpegurl")`
returns `"maybe"`, and `video/x-matroska` is reported. Chrome cannot do AC-3 and E-AC-3, only `aac`,
`flac`, `opus`. For `tit-235` there is therefore no offer ("No playable audio track (ac3, dts)"), with the
suggestion `convert_audio` to AAC. Pairing, list and search work as in Safari. On the Pi none of the 476 titles
has AAC audio: 217 have only AC-3, 99 only DTS, 57 AC-3 and DTS, 46 AC-3 and TrueHD, 18 DTS-HD and 16 no audio.
In Chrome nothing plays there without `convert_audio`. Whether Chrome plays the HLS offer natively remains to be
checked with an AAC variant or the test server (docs/plattformen-analyse.md 5.1). Firefox is not tested; it has no
native HLS.

**Endpoints missing on the Pi.** `GET /files/{id}/chapters` and `/files/{id}/subtitles` returned `404`
"unknown path". The app then shows "The server does not know GET /files/{id}/chapters." Posters
(`/titles/{id}/images/poster`) exist on main by now, not yet on the Pi; at that time the app showed no posters.

## Later options

- **hls.js** (MIT, without dependencies) would play HLS in Chrome and Firefox via Media Source Extensions.
  It is deliberately not included: no third-party packages. It also only helps once the audio suits the
  browser; Chrome does not play AC-3 via MSE either (`isTypeSupported` is in the finding under
  `capabilities.finding`). It could be added with one line before `startPlayback()`: `if (!canHls && Hls.isSupported())`
  `new Hls().loadSource(url)` and `attachMedia(video)`, otherwise native `<video>`.
- **Subtitles as WebVTT** in HLS (`EXT-X-MEDIA TYPE=SUBTITLES`) or via `/files/{id}/subtitles`
  as `<track>`. The client shows image subtitles (PGS, VobSub) since server session 29 as their own layer
  (section image subtitles).
- **Posters** in list and title view, once the Pi has the endpoint.
