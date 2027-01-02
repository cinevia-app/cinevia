# check

Conformance check of a server against `../protocol/openapi.yaml`. Level A: self-description, sign-in,
pairing, search, titles, negotiation (with `capabilities.rules`), range stream with `206` and `416`,
event stream (S01 to S24), language codes (S38), test media (S40, with `--test-media`), title list with
`after`, sources and the `conversion` filter (S54). Level B: devices, commands only to the target device,
state, `Last-Event-ID` and `stream.gap` (S25 to S33). Level C: review list, identity with `ETag`,
`If-Match`, `412` and `409 title_locked` (S34 to S37), check reports (S39), duplicate movies (S44,
without a decision), a `video_convert` job for a DVD (S53, created and cancelled right away). The points
are listed in `../protocol/conformance.md` 3.4. Only Foundation and URLSession, plus the types from
`../CineviaProtocol`.

```bash
swift build
.build/debug/proto-check --url http://127.0.0.1:8443 --token mh1_... --report report
```

| Option | |
|---|---|
| `--url` | server, with or without `/api/v2` |
| `--token` | token with at least `read` and `play`, for B also `control`, for C `maintain` (also `CHECK_TOKEN`). Without a token the check pairs by itself |
| `--pairing-log FILE` | server log; the check reads the pairing code from it (the server's pairing line with `Code 123456`) |
| `--pairing-code C` | fixed code |
| `--insecure` | accept a self-signed certificate; S03 still compares the SPKI hash with `/server` |
| `--pin SPKI` | accept only the certificate with this SPKI hash (Base64) |
| `--file ID` | file for the range points when the server has no titles |
| `--sse-seconds S` | how long to wait for a sign of life in the event stream (default 25) |
| `--level A\|B\|C` | level (default A); B and C always pair a device and need the code for it |
| `--only S01,S19` | only these points (ranges like `S01-S07` are expanded) |
| `--test-media FOLDER` | folder with the test media and their expected values (`test-media.sh`); for S40 |
| `--scan` | S61 really scans a source (`POST /sources/{id}/scan`); without it only the error cases that create nothing (for servers where nothing may be scanned) |
| `--move FOLDER` | S73: folder in a source of the (local) server in which the check creates a subfolder of its own, renames and deletes a test medium in it and removes it at the end; needs `--test-media` and `--scan`. Never against a server with real movies |
| `--restart-probe` | S74 really installs the offered version (waits for a stream the check holds itself, then `despite_stream`, announcement, restart). Only against the throwaway server from `scripts/approval-probe.sh` (probe build with a short deadline). Never against a real server; without the option S74 only reads |
| `--snapshot FILE`, `--old-snapshot FILE` | S68 and S70: remember the server state in a file and compare against it later |
| `--detect`, `--assignment` | run the detection and assignment points that change the catalog |
| `--report PATH` | writes `PATH.md` and `PATH.json` |
| `--quiet` | no line per point on stdout |

Exit code 0 when no MUST point deviates, otherwise 1; 2 on a wrong invocation. If the check paired by
itself, it revokes the token at the end (`DELETE /tokens/{id}`) and notes that under hints.

## Against the example server

```bash
cd ../CineviaMCP && swift run mcp-example-server --port 8799 2> example.log &
cd ../check && swift run proto-check --url http://127.0.0.1:8799 --pairing-log ../CineviaMCP/example.log

# Level C: example server with a fixed token (all permissions), a device is paired anyway
MCP_TOKEN=checksecret swift run mcp-example-server --port 8799 2> example.log &
swift run proto-check --url http://127.0.0.1:8799 --pairing-log ../CineviaMCP/example.log \
    --level C --token checksecret --sse-seconds 5 --report reports/example-server-level-c
```

## Against the server

```bash
swift run cinevia-server start --without-tls --port 8843 --data /tmp/checkdata \
    --source /path/to/movies 2> server.log &
cd check && swift run proto-check --url http://127.0.0.1:8843 --pairing-log ../server.log --report report
```

With TLS the same without `--without-tls`, with `https://` and `--insecure`. A separate `--data` keeps
the check out of the real catalog and the real tokens.

**Sample** (since server session 72): S15, S17, S45 and S47 no longer take the first 100 titles of
`GET /titles` ("old sample", all Pi runs up to 64), but read all pages (200 each, at most 10) and take
first the first title with genres, the first episode, the first movie without DVD conversion and the
first extra, then every n-th title across the whole catalog, at most 100 in total (`PlanSample.swift`).
If S45 finds no Blu-ray with H.264/HEVC and AC-3 among the disc images from S41 (still the first 100
titles), it searches the sample. The report names the selection as a hint ("Sample (S15/S17/S45/S47):
…"). All other points stay with the first 100 titles.

The reports of 08.11.2026 (example server levels A to C, server on `main` with and without TLS) are in
`../pruefen/berichte/`; the deviations are listed in `../protocol/reconciliation.md`. <!-- language-check: german-data -->

## Test media

`test-media.sh` generates small, copyright-free media with known expected values in `test-media/` and
verifies them against these values right afterwards (docs/test-bench.md, layer c). Needs `ffmpeg`,
`ffprobe` and `python3`; the tools in `tools/` use only the standard library. Runs in about 45 s and
stores about 250 MB. Only the expected values (`<name>.expected.json`) are checked in.

```bash
check/test-media.sh                               # generate and verify all of them
check/test-media.sh --only bdmv-two-clips         # one of them
python3 check/tools/test_media.py verify          # verify only
```

| Medium | Content |
|---|---|
| `h264-1080p23976-sdr.mkv` | H.264 1920x1080, 24000/1001, BT.709; AC-3 5.1 `ger` 440 Hz, E-AC-3 2.0 `eng` 660 Hz, AAC 2.0 `fre` 880 Hz; SRT `ger` and SRT `ger` forced; 4 chapters |
| `hevc10-2160p23976-hdr10.mkv` | HEVC Main10 3840x2160, HDR10 (PQ, BT.2020, mastering display, MaxCLL 1000, MaxFALL 400); E-AC-3 5.1 `ger`, AC-3 2.0 `eng`; SRT; chapters |
| `h264-576p25-pal.mkv` | H.264 720x576, 25 frames/s, SAR 64:45 (16:9); two AC-3 2.0; SRT; chapters |
| `h264-1080i2997-pulldown.mkv` | 240 film frames at 23.976 hard-pulled to 1080i 29.97 (3:2, top field first); two AC-3; chapters |
| `*-m2ts.m2ts` | 1080p23.976 and the pulldown medium as M2TS (192-byte packets, PIDs as on a Blu-ray), audio `deu`/`eng`/`fra` in the file |
| `bdmv-two-clips/` | BDMV with `index.bdmv`, `MovieObject.bdmv` (PlayPL 0), `00000.mpls` with two clips (6.006 s and 4.004 s, `connection_condition` 1), 4 chapters, CLPI with EP_map; counter and audio continue across both clips |
| `dvd-pal-two-chapters/` | VIDEO_TS: VMGI with First-Play (JumpTT 1), one title, two chapters (cells at 0 and 6.0 s), MPEG-2 PAL 16:9, AC-3 `de` 440 Hz and `en` 660 Hz |
| `dvd-pal-subtitles/` | like `dvd-pal-two-chapters`, plus two DVD bitmap subtitles (dvdsub from a `.sup` written by `tools/pgs.py`, substream 0x20 `de` with displays at 1.0 and 6.5 s, the second in cell 2; 0x21 `en` at 3.0 s), palette in the PGC, attributes in the VTSI |
| `bdmv-subtitles/` | like `bdmv-two-clips`, plus PGS `deu` (PID 0x1200, displays at 1.0 and 7.0 s, the second in the second clip) and `eng` (0x1201, 4.0 s) in STN and CLPI |
| `dvd-pal-angles/` | one title with two angles: cell 1 (6.0 s) without angles, then an angle block of two interleaved cells (four ILVUs of two VOBUs each, alternating, DSI with SML_PBI/SML_AGLI); angle 2 counts from 1000 and has the second subtitle at a different position; the expected values give size and SHA-256 of the stream of angle 1 |
| `bdmv-angles/` | like `bdmv-two-clips` with one PGS track `deu` (1.0 and 7.0 s); PlayItem 1 is multi-angle, angle 2 is clip `00002` (counter from 1000, subtitle at 60,80) |
| `loose/` | files for the reader tests without expected values (`tools/loose.py`): `h264_aac.mkv`, `hevc10_hdr10_ac3_aac_eac3.mkv` (three audio tracks, SRT, chapters), `mpeg2_ac3.mkv`, the same as M2TS and DVB TS, and four NTSC VOBs (soft pulldown, plain 29.97, hard telecine, real fields) |

Every frame carries a strip at the top: on the left a bit field (marker white/black, then 24 bits of the
frame number, white = 1), next to it a flash field that is white in the first frame of every full
second, below them frame number and timecode as digits. Position and size of the strip are in the
expected values (`video.counter`), so that a recording (layer d) can read it without text recognition.
Audio: channel k of a track has the base tone + 10 Hz * k, plus a click (10 ms, 3 kHz) every full
second. The verification reads every frame back (with pulldown every field, pattern 2, 3, 2, 3),
measures the frequency of every channel and compares tracks, languages, `forced`, chapters, color
information and field order. The reader in the core (`BlurayDisc`, `DVDDisc`) also reads BDMV and
VIDEO_TS without errors; that was a manual run, not a test in the repository.

Limits: Homebrew's ffmpeg has neither `drawtext` (the strip is rendered in Python and fed in as raw
video) nor a PGS encoder; so `tools/pgs.py` writes the bitmap subtitles itself as `.sup` (ffmpeg copies
them into the M2TS or encodes them as dvdsub into the VOB), the MKVs have only SRT. The NAV packs of the
DVDs are empty (menu navigation with libdvdnav does not work, reading the IFO does), and chapters lie on
GOP boundaries. The pulldown is hard (burned-in fields); soft pulldown (RFF flags in MPEG-2) would be
another case.

The example server takes the media as additional titles (`tit-0101` ...) with
`--test-media check/test-media`: real bytes via `/stream`, disc folders via `/files/{id}/content/{path}`,
tech and `/files/{id}/chapters` from the expected values. S40 then checks a server against the same
expected values: find the variant with the file name of the medium, compare tech (duration, resolution,
frame rate, interlacing, HDR, audio with codec, channels and language in the B form, subtitles with
`forced`, number of chapters), chapter times and the bytes at the start and in the middle. For a real
server, have it scan the folder `test-media/` as a source and point `--test-media` at a copy.

## Container

`Dockerfile` builds the example server and the check into one image, with the test media under
`/test-media`: a stage `media` on `ubuntu:24.04` with ffmpeg and python3 generates and verifies them
(ffmpeg does not go into the image), the build runs on `swift:6.4.2-noble` (with
`--static-swift-stdlib`), the runtime is `ubuntu:24.04` with `libcurl4t64` (user `check`, reports under
`/reports`). The self-test starts the example server with the test media from `/test-media` and checks
S40 too (`TEST_MEDIA=` turns that off). The context is the repository root, because the packages refer
to each other with `../`; `Dockerfile.dockerignore` keeps out `.build` and old reports (BuildKit).

```bash
docker build -f check/Dockerfile -t proto-check .
docker build -f check/Dockerfile --build-arg TEST=1 -t proto-check .   # plus swift test of all three packages

# Self-test: example server in the container, level C against it (LEVEL=A|B|C, exit code of the check)
docker run --rm -v "$PWD/reports:/reports" proto-check

# Example server alone, for a client that connects from outside
docker run --rm -p 8799:8799 -e MCP_TOKEN=secret proto-check \
    mcp-example-server --host 0.0.0.0 --port 8799

# Check a server on the network
docker run --rm -v "$PWD/reports:/reports" proto-check \
    proto-check --url https://192.168.178.148:48443 --insecure --token mh1_... --level B \
    --report /reports/pi
```

On Linux the check does not see the certificate: FoundationNetworking (libcurl) does not ask the
delegate for it. `--insecure` turns off certificate validation there (environment variable
`URLSessionCertificateAuthorityInfoFile=INSECURE_SSL_NO_VERIFY`). S03 then only checks that
`key_fingerprint` is Base64 of 32 bytes and is listed as skipped in the report; the check refuses
`--pin` on Linux. For S03 and `--pin`, run the check on macOS.

Not built: there is no Docker here. Only verified: both programs build with the Static Linux SDK for
`aarch64-musl` (`TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl`), and
`docker/self-test.sh` passes with the macOS binaries in `PATH` (39 passed with S40, S03 skipped without
TLS). The stage `media` is untested: Ubuntu 24.04 ships ffmpeg 6.1, the media were generated and
verified with ffmpeg 9.0.2.
To verify on the first real build: that the tag `swift:6.4.2-noble` has this name, that libcurl is
enough at runtime (the build calls both programs with `--help` for that) and that `swift test` passes
under Glibc (so far it ran only on macOS).

## Tests

```bash
swift test
```

Starts the REST layer of the example catalog in the same process: the plan must pass, and it must find
two deliberately bent responses (wrong total size in `Content-Range`, `401` as text). If the test media
have been generated, level C also runs with `--test-media` (S40 must pass, a flipped byte in the stream
must be found by S40); otherwise this test is skipped.

## Open

- S03 and `--pin` only on macOS: `Security` determines the SPKI hash (P-256 and P-384). The event
  stream and bounded reads go through a data task with a delegate and also run on Linux.
- S36 briefly changes a title on the server (`year`) and restores it; if restoring fails, it appears as
  a deviation in the report.
- The plan does not check `429` during pairing, because nine waiting pairings block real devices.

## Night runs on the Pi

The internal tools for evaluating nights on the Pi are in `../pruefen/nacht/` (see `LIESMICH.md` there). <!-- language-check: german-data -->
