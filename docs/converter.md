# Converter: motion smoothing to 60 frames/s as a second variant

As of November 8, 2026; since the merge into main with a service (`serve`, section 7). Spike for the optional converter (docs/analyse.md 3 and 4,
docs/plattformen-analyse.md 5.6): motion smoothing that the playback device cannot manage live is
computed in advance on a Mac on the network and stored as a second variant of the same title. The live path in
the app is a separate track; this text describes only the converter part, the measurements on the
Mac Studio (M5 Max) and the design for integrating it into the server.

## 1. What is built

New executable target `cinevia-converter` in `Package.swift` (only `swift-argument-parser` as a
dependency; neither the server nor the core was touched). Commands, Matroska reader, HDR metadata and
MP4 fixup are platform-neutral; everything using VideoToolbox and AVFoundation sits behind `#if os(macOS)`
and on Linux builds into a program that can only do `show`.

    swift build -c release --product cinevia-converter
    .build/release/cinevia-converter smooth <input.mkv> <output.mp4> [--frame-rate 59.94] [--mode highQuality|lowLatency]
                                               [--codec hevc] [--quality 1-100 | --bitrate-mbit n] [--seconds n] [--overwrite]
    .build/release/cinevia-converter show <file.mkv>            tracks, frame rate, color information (Colour element)
    .build/release/cinevia-converter check <file.mp4> [--count]  what AVFoundation sees in the output

Pipeline in `Sources/cinevia-converter/Smoothing.swift`:

| Step | Component | Note |
|---|---|---|
| Reading | own Matroska reader (`Matroska.swift`) or `AVAssetReader` (`Source.swift`) | AVFoundation does not open MKV (-11828 "Cannot Open"), not even the test files; hence a small, read-only EBML reader: tracks, CodecPrivate, Colour/MasteringMetadata, SimpleBlock/BlockGroup, all three lacing types, memory-mapped. It is a stopgap until the shared demuxer comes from the core (docs/analyse.md 6.2, component "EBML/Matroska demuxer"); it knows no cues, chapters or attachments and does not seek. MP4/MOV go through `AVAssetReader` (same pipeline behind it). |
| Format description | `CMVideoFormatDescriptionCreate` with `hvcC`/`avcC` from CodecPrivate plus color extensions (primaries, transfer, matrix, mastering display, content light level) from the Colour element | HEVC packets in Matroska are length-prefixed, exactly what VideoToolbox wants |
| Decoding | `VTDecompressionSession`, output `x420` (10 bit) or `420v` (8 bit), flags Asynchronous + TemporalProcessing | Output in display order; bounded queue (12 frames) as back pressure |
| Intermediate frames | `VTFrameProcessor` with `VTFrameRateConversionConfiguration` (macOS 15.4, mode `highQuality`) or `VTLowLatencyFrameInterpolationConfiguration` (macOS 26, mode `lowLatency`) | Frame rate conversion works exclusively in `64RGBAHalf` (16-bit floating-point RGB), the low-latency variant only in `420v` (8 bit). Conversion there and back via `VTPixelTransferSession`; source frames go unchanged from the decoder into the encoder, only computed frames take the RGB detour. |
| Encoding | `VTCompressionSession` HEVC Main10 (Main for 8-bit sources), hardware, B-frames, keyframe every 2 s | Color properties, `MasteringDisplayColorVolume`, `ContentLightLevelInfo`, `HDRMetadataInsertionMode = Auto`: the SEI end up in the bitstream, `colr`/`mdcv`/`clli` in the MP4. If mastering information is missing in the container, it is taken from the first decoded frame (decoder attachments from the SEI). Bitrate: `--quality` (only if the encoder knows `kVTCompressionPropertyKey_Quality`) or `--bitrate-mbit`, otherwise 1.6x the total bitrate of the source. |
| Writing | `AVAssetWriter` MP4, video and audio passed through, pulled via `requestMediaDataWhenReady` | Audio copied: AC-3, E-AC-3, AAC (AAC with ES_Descriptor as cookie, otherwise the writer produces a broken `esds`). TrueHD, DTS, DTS-HD, FLAC, PCM, Opus are not copied, with a notice (job `convert_audio`, section 5). The language code carries over. Subtitles and chapters do not come along (the app reads them from the original). |
| Fixup | `MP4Fixup.swift` | AVAssetWriter does not write `dac3`/`dec3` boxes when passing through (ETSI TS 102 366 Annex F); without `dec3` AVFoundation misses the E-AC-3 track entirely. The boxes are derived from the first frame (`AudioHeader.swift`) and added to the `moov` afterwards. For that, `moov` sits at the end of the file (`shouldOptimizeForNetworkUse = false`); range delivery therefore costs a seek to the end, which AVPlayer and Infuse handle. |

Time grid: target PTS are fractions (59.94 = 1001/60000); source times from Matroska (rounded to 1 ms)
are snapped to the `DefaultDuration` grid if they are close to it. For each pair of source frames,
all target times in the interval are generated; phase 0 takes the source frame unchanged, everything else
is computed by the processor (for 23.976 -> 59.94 alternating phases 0/0.4/0.8 and 0.2/0.6; 1438 of 1799
frames of the 30 s file are computed). `lowLatency` can only multiply by whole numbers
(23.976 -> 47.952 or 71.928, not 59.94) and otherwise aborts with a clear message.

## 2. Measurement on this Mac

Mac Studio M5 Max, 128 GiB, macOS 27.2, Xcode 27.1, release build, no ffmpeg. CPU time via
`getrusage` for the own process; GPU and Neural Engine load are not included in it
(ANEServices threads run in the process: frame rate conversion uses the Neural Engine).
Test files from the test data folder of the app host (synthetic, 23.976 fps, HDR10 PQ BT.2020 with mastering
display 1000/0.0001 cd/m2, MaxCLL 1000, MaxFALL 400).

| Run | Source | Target | Wall | Source frames/s | Target frames/s | s per film minute | x real time | CPU (cores) | Size |
|---|---|---|---|---|---|---|---|---|---|
| 1080p HDR10, highQuality | 720 frames 23.976 fps, 30.0 s, 24.9 MiB (6.6 Mbit/s) | 1799 frames 59.94 fps, 1438 computed, HEVC Main10 11.1 Mbit/s | 15.1-15.6 s | 46-48 | 116-120 | 30-31 | 1.93-1.99 | 0.96-0.97 | 43.1 MiB, 1.73x |
| 2160p HDR10, highQuality | 240 frames 23.976 fps, 10.0 s, 21.1 MiB (17.2 Mbit/s) | 599 frames 59.94 fps, 478 computed, Main10 28.3 Mbit/s | 14.8 s | 16.2 | 40.5 | 88.7 | 0.68 | 0.78 | 34.6 MiB, 1.64x |
| 2160p HDR10, highQuality, `--quality 60` | as above | Main10 with Quality 0.6: 55.4 Mbit/s | 14.4 s | 16.6 | 41.5 | 86.4 | 0.69 | 0.74 | 66.5 MiB, 3.15x |
| 720p H.264 SDR 25 -> 50, highQuality | 750 frames, 30.0 s, 10.9 MiB | 1499 frames, 749 computed, HEVC Main 4.9 Mbit/s | 16.5 s | 45.5 | 91.0 | 32.9 | 1.82 | 0.84 | 18.0 MiB, 1.66x |
| 720p H.264 SDR 25 -> 50, lowLatency | as above | as above | 3.9 s | 191 | 381 | 7.9 | 7.63 | 0.31 | 18.0 MiB |
| 1080p HDR10 23.976 -> 47.952, lowLatency | as row 1 | 1439 frames, 719 computed, Main10 11.1 Mbit/s | 8.4 s | 86 | 172 | 16.7 | 3.59 | 0.25 | 43.1 MiB |
| MP4 input (own 60p output) 59.94 -> 119.88, AVAssetReader path, 3.5 s | 210 frames 1080p | 419 frames 119.88 fps | 4.8 s | 44 | 88 | 82 | 0.73 | 0.86 | 19.3 Mbit/s |

How to read this:

- `highQuality` (optical flow) manages about 46 source frames/s at 1080p regardless of the source
  codec (HEVC 10 bit and H.264 8 bit equally fast); the processor is the bottleneck, not the decoder or
  encoder. 2160p costs 2.9 times as much (16 source frames/s), i.e. roughly linear in the pixel count (4x) with some
  gain from fixed costs.
- CPU load is just under one core (decoder thread, pixel copies, writer); the actual work is done by
  the GPU and Neural Engine, which `getrusage` does not see. The Mac stays usable meanwhile.
- `lowLatency` is 4-8x faster, but computes in 8 bit 4:2:0 and only whole-number multiples;
  unsuitable for 23.976 -> 59.94, possible for 25 -> 50 and 29.97 -> 59.94 (SDR without restriction).
- A second 1080p run (variance) was 3 % off the first.
- `--quality 60` takes effect with hardware HEVC (the encoder knows `kVTCompressionPropertyKey_Quality`), but
  yields 55 Mbit/s at 2160p, twice the bitrate default; the quality level is therefore more suited to
  visual checks, the bitrate to regular operation.
- The 2160p test file lacks mastering information in the container; the decoder supplies it from the SEI
  of the bitstream (attachments on the first frame), and the output carries it again (there it says 1000/0.0005 cd/m2,
  as it is in the bitstream of the test file).
- Several ANEServices threads run in the process during computation, so frame rate conversion uses
  the Neural Engine; on an Intel Mac or in a VM without ANE, expect considerably less
  (not measured).

Checking the output with `check --count` (AVFoundation reads the format description):
`hvc1`, HEVC profile 2 (Main10), 10 bit, 59.940 fps nominal and from the timestamps, primaries
BT.2020, transfer PQ, matrix BT.2020, mastering display and content light level identical to the
input, all audio tracks with channel count and language. For the 2160p file without mastering information in the
container, see the row in the table.

## 3. Estimate for a 2-hour film

From "seconds per film minute" (highQuality, 23.976 -> 59.94) for 120 minutes of film on this Mac:

| | 1080p | 2160p |
|---|---|---|
| Compute time `highQuality` | 60-62 min (1.9-2.0x real time) | 173-178 min, just under 3 h (0.68x real time) |
| Compute time `lowLatency` (whole numbers only, 8 bit) | 33 min at 47.952 | not measured, estimated 95-100 min |
| Frames | 172,627 source -> 431,568 target frames | same |
| Video data at default (capped at 16 or 40 Mbit/s) | 14.4 GB | 36 GB |
| Video data at 1.6x source without cap (Blu-ray 25 Mbit/s, UHD 60 Mbit/s) | 36 GB (40 Mbit/s) | 86 GB (96 Mbit/s), above Level 5.1 Main tier |
| Audio (copied, AC-3 5.1 + E-AC-3) | 0.7 GB | 0.7 GB |

The bitrate default `1.6x source` is therefore capped by resolution (2160p 40, 1080p 16, below that
8 Mbit/s); real Blu-rays and UHDs have higher source bitrates than the test files, and HEVC at 60p
needs less for intermediate frames (B-frames, well predictable with motion compensation) than the
ratio of frame counts. Whether 40 Mbit/s is visibly sufficient for a UHD conversion is a
visual check on the TV (open).

For a collection: 100 films at 1080p come to 1.4 TB and 100 h of compute time; 50 UHDs to 1.8 TB and 150 h. The
converter runs as a background job overnight; a Mac mini M4 with the same Neural Engine should be
about as fast as the M5 Max, because the GPU cores hardly matter here (to be checked).

Limits:

- **Dolby Vision is lost.** The decoder delivers only the base layer (HDR10); RPU and enhancement layer
  are neither read nor regenerated. The second variant is always HDR10 (`hdr: [hdr10]`), even if
  the original carries `dv7`/`dv8`. The same goes for HDR10+ (dynamic metadata).
- **Quality loss from re-encoding.** Every source frame is re-encoded (hardware HEVC with
  B-frames, no second pass); computed frames additionally take the detour through 16-bit RGB.
  At 1.6x source bitrate the loss is small but present; bitrate and `--quality` are the
  knobs. The `lowLatency` mode computes in 8 bit and is not recommended for HDR (banding).
- **Artifacts of frame interpolation** at cuts, fast motion, burned-in subtitles and
  end credits; the processor is not told about cuts (`submissionMode` is always `sequential`),
  scene-cut detection via frame difference is still missing.
- **Audio:** only AC-3, E-AC-3, AAC come along. TrueHD/DTS-HD need `convert_audio` (section 5) or
  the app plays the audio from the original (same time base, output PTS 0 = first source frame).
- **Subtitles, chapters, multiple playlists** do not come along; the app takes them from the original
  (same time base). Disc images (`.iso`, `.img`, BDMV) are not yet accepted as input: that comes with the
  demuxer from the core.
- **macOS 15.4+ only** for `highQuality`, macOS 26 for `lowLatency`; on x86 Linux there would be
  no comparable frame rate conversion without ffmpeg (`minterpolate` is orders of magnitude slower).
- **Resolution:** the configuration accepts up to 8192x4320; 2160p is checked, 1080p sources are not
  upscaled.

## 4. Integration into the server (draft)

Principle from docs/analyse.md 3: the server never decodes or transcodes. The converter is a separate
program on a powerful computer, fetches jobs and places results as files next to the original;
the server takes them into the catalog as an additional variant.

### 4.1 Job kind `smooth`

`JobKind` in `protocol/openapi.yaml` gets `smooth` (and `convert_audio`, section 5). Created
via `POST /jobs` (permission `maintain`), bound to a file (`file_id`), so that with several
variants it is clear which one is computed:

    POST /api/v2/jobs
    { "kind": "smooth", "title_id": "tit-0004", "file_id": "dat-0005",
      "target": { "container": "mp4", "video": "hevc", "frame_rate": 59.94 },
      "parameter": { "mode": "highQuality", "quality": 60 } }

`target` is extended by `frame_rate` (number); `parameter.mode` and `parameter.quality` or
`parameter.bitrate` are kind-specific. On creation the server checks: the file is `mkv` or `mp4`
(later also disc images), video `hevc` or `h264`, the source frame rate is lower than `target.frame_rate`,
and there is no variant yet with `tech.video.frame_rate >= target.frame_rate` and `origin: converter`
(otherwise `409` pointing to the existing variant). The app offers the job where today it
turns on live smoothing: "Device cannot compute this live, have it computed in advance?"

### 4.2 Claiming, progress, result

The converter runs as a daemon (`cinevia-converter serve --server https://pi:8443 --token ...`,
built, section 7) with permission `convert` and asks via long polling:

    POST /api/v2/jobs/claim
    { "supports": { "video": ["hevc"], "audio": ["ac3", "eac3", "aac"], "kinds": ["smooth"],
                "frame_rate_max": 120, "resolution_max": { "width": 8192, "height": 4320 } },
      "deadline": 600 }

`JobClaim.supports` gets `kinds` (list of `JobKind`), `frame_rate_max` and
`resolution_max` for this; that way a Mac with macOS 15.4 only claims what it can compute, and a later Linux
converter with ffmpeg only `convert_audio`. The response is the `Job` with `editor` = name of the
converter. In addition, the converter needs the location of the source and a target to write to:

- Reading via `GET /files/{id}/stream` (range; a token with `convert` may do that) or, if the Mac has
  mounted the source (NFS/SMB, `Location.path` relative to the source plus a local mount path in the
  converter configuration), directly from the file system. The Matroska reader works memory-mapped, i.e.
  locally or over a mount; for HTTP range it would need a seekable read source (comes with
  the core demuxer). Recommendation to start with: a mount, as for ingest today.
- Writing next to the original over the same mount (section 4.3). Without a mount: `PUT /jobs/{id}/result`
  as an upload into the source folder, which the server accepts and stores (new endpoint, permission `convert`;
  at 20-40 GB per film, better left for a second stage).

Progress every 2-5 s via `PUT /jobs/{id}/progress` with `progress` (share of film time)
and `message` (e.g. "Frame 41200 -> 103000, 46 source frames/s, 1.9x real time"), which extends the
deadline; the server passes this on as the event `job.changed`. The first report comes right after
claiming and confirms receipt (`confirm_receipt`, server session 52, see "Confirm receipt" below). At the end `status: done`
with `result_file_id` once the server has ingested the new file (see 4.3), or
`status: error` with `message` (e.g. "Audio truehd cannot be copied" as a notice, not an error;
"VTFrameRateConversionConfiguration not available" as an error). If the converter aborts or the
deadline passes, the job falls back to `waiting`; a half-written output
(`<file>.60p.mp4.part`) is overwritten on the next attempt.

### 4.3 Location, naming scheme, catalog

The result sits in the same folder as the original, named `<file without extension>.60p.mp4` (at 50 fps
`.50p.mp4`, at 120 `.120p.mp4`; the number is the rounded target frame rate). It is written to
`<name>.part` and renamed at the end, so that the scanner never sees a half file. MP4 rather than MKV because
AVAssetWriter writes MP4 and AVPlayer/third-party clients play MP4 without remuxing; MKV as output comes
with a dedicated muxer in the core, then also with TrueHD/DTS copying and subtitles.

The scanner recognizes `*.<n>p.mp4` next to an existing file as a variant of the same title
(not as a new title, nor as a mismatch), creates it as a `File` with `role: conversion`,
`derived_from: <original ID>`, `label: "60p smoothed"` and sets the measured `frame_rate` (59.94)
in `tech.video`. New in the `File` schema: `origin` with `original | converter | import`
(default `original`), so that clients and retention reliably recognize conversions, even without the
naming scheme. `tech.video.frame_rate` already exists; `hdr` is `[hdr10]`, never `dv*`.

The sidecar `<title>.cinevia.json` (docs/analyse.md 4.1) also records the variant, with job parameters
(mode, quality, converter version), so that a later recomputation with a better algorithm
(`VTFrameRateConversionConfiguration.Revision`) knows what is there.

### 4.4 Selection at playback

`POST /playback/negotiate` gets `frame_rate_smoothing: live | upfront | none` in the client capabilities
and `frame_rate_max` (what the device can output; Apple TV 4K: 60). If the client answers `upfront`, the
server ranks the variant with `origin: converter` and a matching `frame_rate` ahead of the original
(`kind: conversion` in the `Offer`, `limitations: [{code: hdr_fallback, text: "Dolby Vision only in the
original"}]` if the original carries DV). The audio comes from the variant if it carries the desired track;
otherwise the app plays the video of the variant and the audio from the original (same time base).

### 4.5 Retention

Conversions are derived data and can be recomputed at any time. Rules (server configuration,
`conversions.retention`, proposed):

- Default: keep as long as the original is there. If the original disappears (scanner: `reachable: false`
  for longer than 30 days, or deleted by the user), the conversion is reported as orphaned and deleted after
  another 30 days.
- Optional space limit per source (e.g. 500 GB for conversions); above it the server deletes the
  conversion that has gone unplayed the longest (`progress.last`), never originals.
- Recomputation after an algorithm revision only on request (job with `parameter.renew: true`).
- Order of magnitude: section 3; at 1.6x source bitrate each smoothed UHD costs about 1.6x the original.

## 5. Second job type `convert_audio` (described only)

MP4 cannot carry TrueHD and DTS-HD MA, and browsers, Tizen, webOS cannot decode them
(docs/plattformen-analyse.md 5.6). A `convert_audio` job creates an additional
audio track `E-AC-3` (up to 7.1, 48 kHz, 768 kbit/s) or `AAC` from a file:

    { "kind": "convert_audio", "file_id": "dat-0005", "target": { "audio": "eac3", "tracks": [1] } }

For this the converter runs on the Pi or any Linux computer and calls ffmpeg as an external program
(`ffmpeg -i <source> -map 0:a:0 -c:a eac3 -b:a 768k <file>.de.eac3.mka`); ffmpeg is only
called, not linked, and the Apache-licensed server stays free of GPL code. The Pi 5 manages audio transcoding
in software considerably faster than real time (TrueHD 7.1 -> E-AC-3 roughly 10-20x). The result is a
pure audio file next to the original (`<file>.<language>.eac3.mka` or `.mp4`), in the catalog an
`AudioTrack` with `origin: converter` on the same `File`, which the server offers as an
additional track during negotiation; the app plays video from the original and audio from the side file. For the
smoothed variant this means: `smooth` copies what MP4 carries, and `convert_audio` supplies the
rest as a side file; alternatively `smooth` can mux an existing E-AC-3 side file in right away
(parameter `audio_from: [dat-...]`, proposed). On the Mac, `convert_audio` could also run via AudioToolbox
(AAC yes, but there is no E-AC-3 encoder there), hence ffmpeg on the Pi as the first route.

## 6. Open

1. Scene-cut detection before the processor (frame difference, then `submissionMode: random` and no intermediate frames
   across the cut), otherwise ghosting at hard cuts.
2. Bitrate default: 1.6x source is an assumption; a visual check on the TV is pending, as is
   whether `--quality` takes effect with hardware HEVC (measurement series).
3. MKV output and TrueHD/DTS copying need the muxer from the core; until then MP4 plus `convert_audio`.
4. Disc images as input (playlist from MPLS/CLPI, M2TS demuxer) only with the core demuxer.
5. ~~Daemon operation (`serve`)~~: built (section 7). Open: `frame_rate_max`/`resolution_max` in
   `supports`, scene-cut detection, recomputation after a revision.
6. Protocol changes for the protocol session: `JobKind` + `smooth`, `convert_audio`;
   `JobCreation.target.frame_rate`; `JobClaim.supports.kinds|frame_rate_max|resolution_max`;
   `File.origin`; `Capabilities.frame_rate_smoothing|frame_rate_max`; the reason code `hdr_fallback` already exists.
7. `VTFrameRateConversionConfiguration` is available on macOS 15.4 and iOS 26, not on tvOS: so the
   live path in the app on the Apple TV does not go through this API (note for the other track).

## 7. Service: `cinevia-converter serve`

    cinevia-converter serve --server https://pi.local:8443 --token-file ~/.converter-token \
        --key <key_fingerprint> [--source-mount /Volumes/Movies | qu-movies=/Volumes/Movies ...] \
        [--work-folder <folder>] [--ffmpeg <path>] [--deadline 600] [--once] \
        [--space-at-least 20] [--log <file> [--log-size 10]] [--parallel N]

- **Token** with `read,play,convert` (`cinevia-server token create --name "Converter Studio"
  --permissions read,play,convert`). `--token-file` keeps it out of the process list; it is passed to curl
  via stdin (`-K -`).
- **HTTP via curl** as an external program, with `--pinnedpubkey` set to `key_fingerprint`
  (from `GET /api/v2/server` or the server's startup output). Without `--key`, curl checks the
  certificate the way the system does. No FoundationNetworking; the converter also builds statically for Linux
  (`scripts/build-linux.sh`, 56 MB because of `Process` and the full Foundation).
- **What it claims** (`supports.kinds`, a server extension): `smooth` only on macOS 15.4 and later
  (`supports.video: [hevc]`), `convert_audio` if ffmpeg is present (`supports.audio: [eac3, ac3, aac, flac, pcm]`).
  `convert_video` if ffmpeg has libx264 (`ffmpeg -encoders`; `supports.video: [h264]`, section 9);
  `thumbnail` if ffmpeg is present (section 10).
  So a Linux computer or the Pi with ffmpeg claims audio and DVD jobs, no smoothing.
- **`smooth`** starts the converter's own `smooth` command as a subprocess (`--frame-rate` from the job,
  `mode`, `quality`, `bitrate_mbit` if set) and reads its progress from stderr. As a
  subprocess so that a cancellation reliably shuts down VideoToolbox. It needs the file: without a mount it first downloads
  the original into the working directory (`-C -`, resumable) and deletes it afterwards.
- **`convert_audio`** calls ffmpeg: `-map 0 -c copy`, for each track from `parameter.tracks`
  `-c:a:<k> eac3 -b:a:<k> 640k -ar:a:<k> 48000` and, with more than 6 channels, `-ac:a:<k> 6` (ffmpeg's
  E-AC-3 and AC-3 carry at most 5.1; `parameter.channels` takes precedence). `<k>` is the position of the track in
  `tech.audio`. Video, all other audio and subtitle tracks, chapters and attachments stay as they
  are. Without a mount, ffmpeg reads the original as a stream from the server (`curl | ffmpeg -i pipe:0`), without
  an intermediate copy. Progress from `-progress pipe:1` against `tech.duration`.
- **Result with `--source-mount`:** next to the original, `<name>.eac3.mkv` (or `.flac.mkv`, ...) or
  `<name>.60p.mp4`; if the name already exists, with the job ID (`<name>.60p.job-7.mp4`).
  It writes `<name>.part`, then `PUT /jobs/{id}/result` with `{"path": ...}`; the server
  checks, renames and registers the variant (docs/server.md, Jobs). Without a mount: result in the
  working directory, then upload (`curl -T`); the server puts it in `.conversions/`.
- **Progress** every 5 s (`PUT /progress`, extends the deadline). `409` or `404` in response means:
  the job has been canceled or assigned elsewhere; the converter stops ffmpeg or `smooth` and deletes
  the half output. Errors go out as `status: error` with the last line from ffmpeg or `smooth`.
- **Confirm receipt** (server session 52): when claiming, the converter sends `confirm_receipt: true` and
  reports immediately upon receipt, before any work, `status: running, progress: 0, message: "Accepted"`.
  If the server answers that with `404` or `409` (the confirmation came only after 5 s, and the job is already back to
  `waiting` or with someone else: `409 job_reassigned`), it does not start ("no longer assigned
  at the server, not started") and claims anew. If the server is unreachable at that moment, it starts anyway;
  the next report after 5 s shows whether the job is still its own (otherwise abort as below). This way a
  job hangs for at most 5 s instead of until the deadline (600 s) when a converter ends exactly during the response.
  A server without the extension ignores the field; the first report does no harm there. Test `ServiceTests`
  (`confirmationTooLate`, first report in `audioOverMount`).
- **SIGINT/SIGTERM:** cancel running work, clean up, release the job at the server
  (`status: waiting`, "Converter disconnected, waiting for resumption"), exit. It can immediately be
  assigned again; finished sections of `convert_video` stay in the work folder for resuming.
- **Crash or power failure in the middle of a job** (server session 41): while it is working on a job,
  that job is recorded in `<work-folder>/laufend.json` (ID and, with a mount, its own
  `<name>.part` in the source). On the next start, as soon as the server answers, and then hourly,
  it resolves what is recorded there:
  - `running` and the result has already been accepted (only `done` did not arrive): report `done`;
  - `running` and still assigned to it: delete its own `.part`, release the job (`waiting`), then claim it
    again like any other. That way it restarts immediately instead of after the deadline expires; `convert_video`
    resumes from the finished sections;
  - `done`, `error`, `canceled` or unknown: delete its own `.part`, remove the entry;
  - assigned to another converter or `waiting`: touch nothing (whoever claims it rewrites the same
    `.part`).
  This way a result is produced at most once: the server does not reassign a job whose result was accepted
  (deadline expired or `waiting` reported: `done`), and if the server itself fails between renaming the `.part` and
  registering it, it registers the result on startup (docs/server.md,
  Jobs). Checked end to end with `scripts/check-converter-restart.sh` (local, needs
  `check/test-media`): kill -9 of converter and server in the middle of a job, then a dummy converter
  via curl that crashes after uploading.
- **Original on the move** (server session 41): if someone moves or deletes the original while
  the converter is downloading it, the server answers `503 file_moving` with `Retry-After`; the converter
  tries again with a growing pause and continues downloading, after ingest under the same ID. If it is gone for good
  (`404`), the job ends as `error` with `message_code: file_missing`, and the work folder is
  emptied. As long as the original is missing or moving, the server does not assign the job
  (`message_code: waiting_on_file`).
- **Connection errors** when claiming: new attempt after 10 s, the pause doubles up to 300 s;
  once the server answers again, "Server reachable again" appears in the log and the pause is back to 10 s.
  Wrong token or missing permissions: exit with a message.
- **Server gone during the work** (restart, network, response 5xx or 429): the converter keeps computing
  ("Server not reachable (...), continuing to compute") and reports as soon as the server answers again
  ("Server reachable again after ..., resuming reports"). The server keeps running jobs with their deadline
  across a restart; only after the deadline expires does it release the job (then `409`, the converter
  aborts). Uploading or reporting the result, `done` and `error` are retried with the same
  growing pause until the deadline (`--deadline`) is up. Since server session 47 this also covers downloading the
  original (resumed with `-C -`), the ranges of the title stream (`convert_video`, `thumbnail`) and
  `GET /files/{id}` before the work ("Download ...: ...; new attempt in n s"); previously a
  job ended as `error` if the server restarted exactly during the download (pipeline 29991). Not
  retryable is the stream into ffmpeg (`convert_audio` without a mount): if it breaks off, the job ends with
  `error` and can be retried.
- **Space:** below `--space-at-least` GB free (default 20) in the work folder or on a mount
  it claims nothing, writes `space_low` to the log once ("Space low in ...: 12.3 GB free, at least
  20 GB") and checks again every 5 minutes; a running job computes to the end. With `--once`
  it exits with an error instead. `--space-at-least 0` turns the check off.
- **Cleanup:** at startup and then hourly it looks at the leftovers in the work folder
  (`job-<n>.*`: half downloads, sections of `convert_video`) and asks the server about the
  job. If it is `done`, `error`, `canceled` or unknown (404), it deletes the leftovers and
  writes their size to the log. Leftovers of a job that is still `waiting` or `running` stay (a
  converter resumes there).
- **Log:** without `--log` to stdout, with a timestamp (ISO 8601), under systemd without one (the journal has
  its own). With `--log <file>` into the file, rotated to `<file>.1` from `--log-size` MB (default 10)
  on; no more than one old file is kept.
- **Failed jobs** are listed at the server with `message` and `message_code`
  (`GET /jobs?status=error`); `POST /jobs/{id}/retry` (permission `maintain`) creates the
  same job anew (docs/operations.md 4).

Measured in the VM (Apple Virtual Machine, macOS 27, ffmpeg 8 from Homebrew), server local with TLS:

| Job | Input | Result | Time |
|---|---|---|---|
| `convert_audio` eac3, mount | Dune (2021), 35.9 GB, 2:35:26, TrueHD 7.1 eng and deu | both tracks E-AC-3 5.1 640k, 48 kHz; AC-3 and 3 PGS copied; 29.6 GB | 208 s (45x real time), 80 MB memory |
| `convert_audio` eac3, mount | 2 s test film, DTS 5.1 | `Kleiner Film (2024).eac3.mkv` next to the original, variant `Audio E-AC-3` | under 1 s |
| `convert_audio` flac, without mount | as above | stream from the server, upload to `.conversions/` | under 1 s |
| `smooth`, without mount | as above | error sent to the server: `VTFrameProcessor.startSession ... error -19730` (the VM has no access to frame rate conversion) | |
| wrong `--key` | | curl: `public key does not match pinned public key`, exit | |

Real smoothing with `serve` is still pending: it needs a physical Mac (docs/offen.md 26).

Tests: `Tests/CineviaConverterTests` against a fake server (SocketHTTP from CineviaMCP) with real
ffmpeg: audio over a mount and over HTTP, errors from ffmpeg, smoothing with a fake runner without a mount,
cancellation by the server (409), wrong token, empty poll, cancellation of a subprocess;
`VideoConversionTests` for section 9; `LongRunTests`: server restarts during the work
(converter keeps computing and reports done), server not there at startup (claiming with a growing pause),
`space_low`, cleanup of the work folder, log rotation, `restartAfterCrash` (laufend.json).

## 8. Procedure on the Pi: converting the audio of Mad Max

Server on the Pi: `/tmp/cinevia-server-new`, port 48443, data `/tmp/cinevia-data-new`, source
`/mnt/raid/film-sicherung/mediathek`. Converter: `/tmp/cinevia-converter`, ffmpeg 7.1.5 from the
system. On Linux the converter only claims `convert_audio` (no `smooth`).

**1. Create two tokens** (on the Pi; the server may keep running):

    /tmp/cinevia-server-new token create --data /tmp/cinevia-data-new \
        --name "Converter Pi" --permissions read,play,convert
    /tmp/cinevia-server-new token create --data /tmp/cinevia-data-new \
        --name "Maintenance" --permissions read,maintain

- The converter token needs exactly `read,play,convert`: `play` for the stream without a
  mount, `convert` for claiming, progress and result.
- The job is created by a token with `maintain`; the converter token may not do that (`403 permission_missing`).
- Put the converter token in a file so that it does not appear in the process list:
  `umask 077; echo 'mh1_…' > ~/.converter-token`.

**2. Get the key ID.** The server has a self-signed certificate; without
`--key`, curl rejects it (`curl: (60) SSL certificate problem`) and the converter exits.

    curl -sk https://127.0.0.1:48443/api/v2/server | grep -o '"key_fingerprint":"[^"]*"'

It also appears in the server's startup output as `Key ID (SPKI SHA-256): …`.

**3. Start the converter:**

    /tmp/cinevia-converter serve --server https://127.0.0.1:48443 \
        --token-file ~/.converter-token --key '<key_fingerprint>' \
        --source-mount /mnt/raid/film-sicherung/mediathek

- `--source-mount` is the path under which the converter sees the source. On the Pi it is the same
  as for the server. The converter's user needs **write permission** in the film's folder, because
  the result ends up next to the original.
- With several sources: `--source-mount qu-1=/mnt/…` per source (ID from `GET /sources`).
- Startup line: `Converter at https://127.0.0.1:48443: convert_audio, mount /mnt/raid/…`. After that
  it waits via long polling. `--once` claims exactly one job and exits afterwards.

**4. Search for the title and create the job** (with the maintenance token):

    T='mh1_…'   # maintenance
    curl -sk -H "Authorization: Bearer $T" 'https://127.0.0.1:48443/api/v2/titles?search=Mad%20Max'
    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"kind": "convert_audio", "title_id": "tit-…", "target": {"audio": "eac3"}}' \
        https://127.0.0.1:48443/api/v2/jobs

- Without `parameter.tracks`, the converter converts all DTS, DTS-HD and TrueHD tracks. For Mad Max
  these are both TrueHD tracks (eng, deu). The `201` response names them as `parameter.tracks`.
- Only one track: `"parameter": {"tracks": [1]}`. A different channel count: `"parameter": {"channels": 2}`.
- An identical open job is not created twice (`200` with the existing one).
- History: `GET /jobs/{id}` or the event `job.changed` on `/events`.

**5. Where the variant ends up:** next to the original, with the same name and `.eac3.mkv`:

    /mnt/raid/film-sicherung/mediathek/Filme/Mad Max Fury Road (2015).mkv          original
    /mnt/raid/film-sicherung/mediathek/Filme/Mad Max Fury Road (2015).eac3.mkv     new
    … (2015).eac3.mkv.cinevia.json                                                 sidecar

While the work is in progress the file is called `… .eac3.mkv.part`; the scanner skips it. On a cancellation
(Ctrl-C, `DELETE /jobs/{id}`, error from ffmpeg) the converter deletes it.

**6. How it appears in the catalog:** `GET /titles/{id}/variants` shows a second file with
`role: conversion`, `derived_from` = original, `label: "Audio E-AC-3"`, tech data from the
result. The job has `status: done` and `result_file_id`. In addition there is the event
`title.changed`. `POST /playback/negotiate` offers the variant as `kind: conversion` if
the client supports E-AC-3 and not TrueHD.

**Cross-check on the Mac (VM, November 8, 2026)** with the same file and the same procedure: local
server with TLS, Homebrew ffmpeg 8, `--once`.

| Input | Result | Time |
|---|---|---|
| Mad Max Fury Road (2015).mkv, 32.8 GB, 2:00:23, h264, TrueHD 7.1 Atmos eng and deu, 3 PGS | dat-2 `Filme/Mad Max Fury Road (2015).eac3.mkv`, 23.7 GB; both tracks E-AC-3 5.1 640k, video and PGS copied | 158 s, 85 MB memory |

**On the Pi (November 8, 2026, owner):** the same job with `--once` and `--work-folder`, ffmpeg 7.1.5.
Converter log: `job-1: computed in 13:40`, then `job-1: done, dat-269 Mad Max Fury Road (2015).eac3.mkv`.
That is a good five times as long as in the VM; at 2:00:23 of running time, just under nine times real time.

Server log for it: `Job job-1 assigned to converter Probe (tok-2)`, then `Result dat-2 for job-1
… accepted in the source`, then `Job job-1: done`. On the Pi it takes many times as long: the audio
is re-encoded, and the 32 GB cross the RAID twice.
## 9. DVDs to H.264: `convert_video`

For clients without MPEG-2 (Apple TV without its own decoder, browsers, many TVs), the title of a
DVD is encoded to H.264 once and placed next to the disc image as the `converted` variant. The disc image
stays as it is. You create the job yourself (docs/server.md, Jobs) or negotiation suggests
it:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"kind": "convert_video", "title_id": "tit-…"}' https://127.0.0.1:48443/api/v2/jobs

The converter needs ffmpeg with libx264 (Homebrew, Debian `ffmpeg`). It does not need ffmpeg's DVD
reader: the server reads the IFO and delivers the title as a program stream
(`GET /api/v2/files/{id}/title-stream`), and the converter fetches it in byte ranges.

**Flow per section** (about 5 minutes, `parameter.sections`, boundaries at VOBU boundaries):

1. Load the range: `curl -r from-to` to `<work-folder>/<job>.video/part-k.vob` (around 170 MB).
2. Extract the subtitles itself: every 2048-byte pack with private stream 1 and substream `0x20+n`
   goes unchanged to `part-k/sub-<stream>.sub`, the PTS at the start of each image to `part-k.json`.
   When probing, ffmpeg does not see subtitles that start late in the movie, and it copies DVD subtitles
   without a color table.
3. Encode: `ffmpeg -i part-k.vob -map 0:v:0 -map 0:i:0x80 … -c:v libx264 -profile:v high -preset <p>
   -crf <c> -pix_fmt yuv420p -aspect 16:9 -vf setfield=prog -c:a copy -sn -f matroska part-k.mkv`.
   - Audio: AC-3, DTS and MPEG copied, LPCM as FLAC; tracks selected by their ID in the program stream
     (`0:i:0x80`) so that order and language match the IFO.
   - Video: `soft_pulldown` (NTSC film) with `fps=24000/1001`. With `interlaced`, `idet` decides
     over 1500 frames of the first section:
     - if at least 20 % of the frames have a repeated field ("Repeated Fields" top + bottom),
       it is **hard telecine** (NTSC film with burned-in 3:2 pulldown, 2 of 5 frames = 40 %):
       `fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate` reassembles the fields
       into film frames (`bwdif` only for frames that still comb afterwards) and drops the
       duplicate fifth frame: 23.976 frames/s instead of 29.97 with judder. Log and progress:
       "hard telecine (idet: n of m frames with repeated field), fieldmatch,decimate";
     - otherwise: if fields predominate, `bwdif` (only frames with the interlaced flag), otherwise nothing.
       Many PAL DVDs carry the flag and are progressive (Gattaca: 1445 of 1500 progressive frames).
     True interlaced and progressive video do not repeat fields (measured: 0 of 61 and
     121 frames, respectively), except for still images.
   - Preset: `medium` on macOS, otherwise `veryfast` (Pi); `parameter.preset` takes precedence.
4. Done: `part-k.mkv` and `part-k.json` are kept, `part-k.vob` is deleted.

**At the end**, the sections are joined with the concat reader (without re-encoding), per subtitle stream the
`.sub` files are joined and an `.idx` is written with size, color table, language and `index: n` (ffmpeg's vobsub reader
only takes packs of this substream) and the times shifted by the section's offset, plus
chapters (`ffmetadata`) and languages. The default is the first audio track. Subtitles have no default;
forced ones are `forced`. Subtitle streams without a single subtitle in the encoded range are dropped.
The result is named `<Name>.title-N.h264.mkv` and is placed next to the disc image (with a mount) or
uploaded.

**Sections in parallel** (server session 22): `--parallel N` encodes up to N sections of a job
at the same time (default: half the cores, at least 1; so 2 on the Pi 5, 4 on a Mac with 8 cores). The
interlace decision (`idet`) is made beforehand on the first open section, then the sections go to the free
slots in order; each writes `part-k.mkv` and `part-k.json` as before, and
joining takes them in order of their numbers. Resuming and the self-check are
unchanged: after an abort, only the sections without a finished `part-k.json` are encoded (with 2 in parallel
these can be two partially done ones). The log says "21 sections, 2 at a time", the progress
"sections 3, 4 of 21, ...". If one section fails, the other is aborted.

**Progress and remaining time:** per section from `-progress`, reported as `progress` (movie seconds of all
finished and running sections, including those from an earlier run) and `remaining_time`. The remaining time comes from the
measured section times of this job (loading to done, encoding time per movie second), divided by
the number of sections that can still encode at the same time, plus 4 % for joining and the self-check.
As long as no section has finished: sequentially from the throughput since the start, in parallel no estimate (the
first sections share the cores; in the measurement the estimate was 291 s instead of 140 s).
`GET /api/v2/jobs` shows both, `GET /api/v2/jobs/overview` additionally `running_since` and `next_done`.

**Measured in parallel** (server session 22, Mac with 8 cores in the VM, debug build, Homebrew ffmpeg 9,
local server without TLS, all of Gattaca: 1:42:10, 21 sections, `preset: veryfast`, CRF 18, without mount):

| `--parallel` | Time | CPU (user) | Memory | Self-check |
|---|---|---|---|---|
| 1 | 2:44 (165 s, 37 x real time) | 751 s | 770 MB | 153250 frames, 6130.000 s, 20 seams without findings |
| 2 | 2:30 (151 s, 41 x) | 745 s | 1.07 GB | same |
| 4 | 2:30 (151 s) | 763 s | 2.0 GB | same |

On the Mac, libx264 already uses about 4.5 of 8 cores with one section; two gain 9 %, four nothing
more (loading and joining remain). Remaining time with 2 in parallel: from the first finished section (21 s),
127 s reported against 130 s actual, after that accurate to within 10 s; at the end 4 to 8 s too early, hence the
surcharge. On the Pi (4 cores, `veryfast`, 720x576 does not use all of them there) the gain has not been measured yet:
the nineteenth run is read-only, and the Pi runs the converter from af6b13b (always one section).
Memory per section around 400 to 500 MB; the Pi 5 with 8 GB handles 2.

**Abort and resume:**
- Ctrl-C or SIGTERM stops ffmpeg. The folder `<job>.video` is kept, and the converter releases
  the job with `PUT /api/v2/jobs/{id}/progress` and `status: waiting` (message "converter
  disconnected, waiting to resume"); the server assigns it again immediately. If the server is not
  reachable (or the converter crashes), the job waits as before until the deadline expires
  (`--deadline`, default 600 s; on the Pi this cost a good 10 minutes after aborting `job-2`). If the same converter (same work folder) picks it up, the log says
  `resuming`; finished sections are neither reloaded nor re-encoded.
- `DELETE /api/v2/jobs/{id}` (409 on the next report) and errors delete the folder.
- Night window: the server assigns `convert_video` only within `conversionNightWindow`. A running
  job finishes encoding past the window; if you don't want that, stop the converter in the morning
  (systemd timer) and it continues the next night.

**Probe:** `"parameter": {"only_seconds": 120}` encodes only the first 2 minutes (chapters and
subtitles accordingly). For tests and for checking CRF and preset.

**Measured on this Mac (November 9, 2026, M-series processor, Homebrew ffmpeg 9, debug build, local server):**
Gattaca (1997), `~/Testdaten/gattaca.img`, main title 1:42:10 (3.4 GB, 21 sections, 28 chapters), PAL 16:9, 3 AC-3 (eng 2.0, eng 5.1,
deu 5.1), 14 subtitles, preset `medium`, CRF 18.

| Probe | Time | CPU | Memory | Result |
|---|---|---|---|---|
| `only_seconds: 120` | 13.8 s | 54 s | 212 MB | 31.5 MB; H.264 High 720x576 SAR 64:45 (16:9), progressive, 25 fps; 3 AC-3; 13 subtitle tracks |
| `only_seconds: 600` (2 sections) | 61 s | 268 s | 211 MB | 173 MB (2.3 Mbit/s with audio), 14998 of 15000 frames, 14 subtitle tracks, 3 chapters |

Cross-checks: the subtitles sit at the source's times (24.600 s in the result, 24.789 s in the
source with a zero point of 0.189 s). The 32 ms offset per section boundary measured back then has been fixed since
session 16 (seams, below).

**Seams** (server session 16, owner finding on `dat-995`: 0.24 s time gap per seam, +3.7 s in
total; AC-3 "incomplete frame" and duplicate timestamp, the app stalled at the seam). Cause:
each section was cut at a byte, the audio ended with a partial frame after the last
video frame, and concat used the file length (longest stream) as the spacing. Now:
- each section is loaded with 4 MiB before and after; the boundary is the first video PTS from
  byte `from` (at a VOBU, the I-frame), and both neighbors use the same value;
- ffmpeg with `-copyts` and `-ss`/`-to` on the output: video exactly up to the last frame before the boundary,
  copied audio at whole frames (packets), the next section starts exactly there;
- concat gets `duration` = distance between the boundaries, subtitles are on the same axis;
- cells with their own time zero point (server session 17): if the PTS jumps within the loaded range (video
  or audio more than 2.5 s behind or 3 s ahead of the highest frame so far), the converter shifts PTS,
  DTS and SCR of all packs from the jump on, so that the first frame of the new cell (smallest PTS of its
  first 30 frames) lies one frame duration after the last one of the old cell; message and log "section k:
  n time jumps continued". Each section smooths its range (with overlap) on its own;
  the timeline only has to be correct within one section, concat joins the sections according to their
  lengths. If a contradiction remains afterwards (boundaries do not match the IFO), cut at the byte
  as before (message);
- ffmpeg reads DVD AC-3 every 21 frames or so with the PTS of the successor (64 ms, then 0, already in the
  source); `setts` moves such packets one frame duration earlier. Without `setts`/`NEXT_PTS` (older
  ffmpeg), the converter encodes the section without this correction.
Measured on Gattaca, 620 s in three sections: 15502 frames without a gap, all three audio tracks without
gap or duplicate, `ffmpeg -v warning ... -f null -` without messages; before, the test gave 189 instead of 200
frames, partial frames and duplicate timestamps. Checking a result:
`python3 -I check/tools/seams.py RESULT.mkv` (video and audio spacing, decoder messages). Extrapolated, the whole movie encodes in
about 10 minutes (10 x real time) and comes to around 1.8 GB (estimate from the 600 s probe).

**Pi (November 9, 2026, Raspberry Pi 5, `veryfast`, CRF 18, protocol/reconciliation.md fourteenth run):**
Running Man (1987), 95.6 min, 20 sections, 3 AC-3, 2 VobSub. Per section (around 287 s of movie) 100
to 110 s, so about **2.7 x real time**, around 39 min of encoding time; CPU at most 58 °C, not
throttled. Result 3.12 GB (ISO 7.28 GB), 4.35 Mbit/s. `remaining_time` was 56 s (6 %) too early. After
an abort, the job waits out the deadline (600 s) before the server reassigns it; the
continuation encoded only the missing sections (32:08). The duration of the result is 3.7 s
longer than the IFO says (item 60, offset at section boundaries).

**Self-check** (server session 18, from the finding on `dat-995`): after joining, the
converter checks its result before reporting `done` (progress "checking result"):
- packets of all video and audio streams with `ffmpeg -c copy -f framecrc` (ffmpeg only, no ffprobe;
  reads the file once, on the Pi about as long as copying the file);
- video duration against the source (`duration` from the IFO or `only_seconds`): at most one
  frame duration of deviation per seam and one for the ends; frame count against duration divided by frame duration with
  the same limit in frames. If the IFO deviates by more than 1 % from the stream (sum of the sections, whose
  boundaries come from the source's timestamps; server session 19), the stream wins, also for chapters and
  subtitles, and the log says "IFO duration 12.000 s deviates by 16.7 % from the stream (10.000 s);
  self-check against the stream". The frame duration is the mean spacing of the video packets (without gaps,
snapped to 23.976/24/25/29.97/30/50/59.94/60 frames/s), not the median: Matroska rounds to
milliseconds, at 23.976 the median would be 42 instead of 41.708 ms and the expected frame count 0.7 % too small
(manual test session 19: "240 frames instead of 238"; for a whole NTSC movie over 1000 frames). Probe: `python3 -I check/tools/dvd.py --falsche-ifo-dauer TARGET`
  (standard test DVD, PGC and cells 20 % too long; tests `wrongIFODuration`, `dvdWrongIFODuration`);
- timestamps per stream like `seams.py`: duplicate (or backwards) ones everywhere, gaps and packets too close together
  (more than 2 ms off the usual spacing) within 3 s around each seam. Anything noticeable outside the seams
  comes with the source (cell boundaries, the 16 ms of the manual test below) and only goes to the log
  ("source: ...");
- `ffmpeg -v error` decodes video and all audio tracks 4 s around each seam; every line is a finding.
Without findings, the log says "self-check: n frames, d s, k seams without findings (duration of the check)".
Measured (Mac, debug build): Gattaca 620 s in three sections 15502 frames, 620.080 s, 2 seams without
findings; the whole movie (21 sections, CRF 30) 153250 frames, 6130.000 s against 6130 s from the IFO, 20
seams without findings. With findings: job
`error` with `message_code` `result_inconsistent` and `message_values.details` (which seam, which
track, what, measured and expected); the result is kept as `.part` (next to the disc image or in the
work folder), there is no file in the catalog and no sidecar. The work folder with the sections
is deleted as with any error. `seams.py` remains the tool for finished files.

**Manual test time jump** (server session 17, Mac, debug build): `python3 -I check/tools/dvd.py
--eigener-nullpunkt TARGET` builds the standard test DVD (250 frames, two cells) from two program streams,
cell 2 starts again at PTS 48600. Disc image with `hdiutil makehybrid -udf`, server without TLS, job
with `crf: 30`, `cinevia-converter serve --once`: log "section 1: 1 time jump continued",
result 250 frames, 10.00 s; `seams.py` only reports "audio too close at 5.979 -> 5.995" (16 ms): cell 1
has 188 AC-3 frames (6.016 s) for 6.0 s of video, which is in the source. Without continuing the count, the
converter would have cut at the byte at such a jump (or lost the second cell with `-copyts`).

**Hard telecine** (server session 19): `python3 -I check/tools/dvd.py --hart-telecine TARGET` builds
an NTSC DVD with 10 s of film (240 frames at 23.976/s) as 300 frames 29.97i with burned-in 3:2 (ffmpeg
`telecine`, interlaced MPEG-2, without `repeat_first_field`), two chapters. The server reads 29.97,
interlaced and no `movie_frame_rate`, so it sends `image: interlaced`; `idet` finds 120 of 300 frames
with a repeated field. Result (test `convertHardTelecine`, two sections): 240 frames, 23.976/s,
10.018 s, no more repeated fields. At the seam, the film frame sits on a field of the
source (a film frame lasts 2 or 3 fields there, only `decimate` puts it on the grid): a
frame spacing of 50 instead of 42 ms. For sections with telecine (`part-k.json`
`image: telecine`), the self-check allows up to one field (16.7 ms) in the video at seams and writes it to the log ("telecine:
seam 1 ... up to one field allowed"); the audio keeps its timestamps, video and audio stay in sync.
End-to-end manual test (Mac, debug build): both test DVDs as UDF disc images (`hdiutil makehybrid -udf`) in
a second source, server without TLS, jobs with `crf: 30`, `cinevia-converter serve --once` with
mount. Telecine: server sends `image: interlaced`, `duration: 10`; log "hard telecine (idet: 120 of 300
frames …)", "self-check: 240 frames, 10.009 s"; result 240 frames, 24000/1001, 10.011 s, `idet`
without repeated fields. Wrong IFO: `duration: 12`, log "IFO duration 12.000 s deviates by 16.6 % from the
stream (10.010 s)", 250 frames, 10.000 s. Stage C against it: 51 passed, 0 deviations, 6
skipped (S41 and S53 with these disc images).

### 9.1 Episode DVDs

A DVD with several episodes has one DVD title per episode (VMG `TT_SRPT`, each title with its own PGC in the
VTS). The server turns this into one title per episode (docs/server.md, Jobs) and, for
`convert_video`, sends the parameters of exactly this DVD title; the converter needs nothing
special for this, it reads `GET /api/v2/files/{id}/title-stream` as for a movie; each episode has its own variant,
whose `playlist` names the DVD title.
For a season: `POST /api/v2/jobs/batch` with `series_id` and `season`; the queue keeps the
episodes together in play order.

**Manual test** (November 9, 2026, Mac, debug build): `python3 -I check/tools/episodes_dvd.py TARGET` builds
"Testserie S01E01-E02" with two DVD titles (16 and 17 min, 3 chapters each, 1 AC-3, around 145 MB, about
60 s), `hdiutil makehybrid -udf -o testserie.iso TARGET` creates the disc image. The server split it into
`tit-1` and `tit-2` (series `ser-n-testserie`, season 1, episodes 1 and 2); the batch with
`series_id` created two jobs, each with its own `dvd_title`, `duration`, `chapters` and `sections`.
`cinevia-converter serve --once` encoded a 400 s probe each in about 15 s; the `converted`
variants are attached to the right episode (`derived_from` `dat-1` and `dat-2`), chapters 0,
360, 400 s; `GET /api/v2/titles?conversion=done` lists both. In the result, episode 2 starts exactly at frame
960 s of the VOB (PSNR 48 dB against around 20 dB for the neighboring frames).

## 10. Thumbnails: `thumbnail`

For DVD titles without a poster from Wikidata/TMDB (on the Pi, many episode DVDs and rarities), the
converter extracts an image from the movie; the server delivers it as a poster fallback (docs/server.md,
"Thumbnails"). Create one individually, or for all DVD titles without a poster when enqueuing:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"kind": "thumbnail", "title_id": "tit-…"}' https://127.0.0.1:48443/api/v2/jobs
    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"thumbnails": true, "cap": 1, "probe": true}' https://127.0.0.1:48443/api/v2/jobs/enqueue

**Flow:** `parameter` names `second` (10 % of the runtime), `from`/`to` (4 MiB of the title stream there,
proportionally within the section, aligned to 2048 bytes) and `width` (600), and since server session 23 also `positions` with the
same details for 10, 15, 20 and 25 %. For each position, the converter loads the range (`curl -r`) and calls
ffmpeg twice. The first run looks for black bars over 100 frames:

    ffmpeg -v info -i range.vob -map 0:v:0 -an -sn -dn \
        -vf "cropdetect=limit=24:round=2:reset=0:skip=0,metadata=mode=print:file=-" -frames:v 100 -f null -

`reset=0` unites the picture area over all frames, so a dark scene does not make the bars appear
larger; the last `lavfi.cropdetect.w/h/x/y` on stdout are the crop, the size of the
input is in the stream line on stderr. It is only used if it removes more than 8 pixels and
leaves at least half the width and 30 % of the height (2.76:1 in 16:9 leaves 64 %); completely black
ranges yield none. The second run crops, selects and measures:

    ffmpeg -i range.vob -map 0:v:0 -an -sn -dn \
        -vf "crop=W:H:X:Y,thumbnail=50,signalstats,metadata=mode=print:key=lavfi.signalstats.YAVG:file=-,\
             scale=w=trunc(iw*sar/2)*2:h=ih,scale=w=600:h=-2:out_range=full,setsar=1,format=yuvj420p" \
        -frames:v 1 -c:v mjpeg -q:v 3 image.jpg

`thumbnail` picks the most typical of 50 frames (2 s PAL) and thus avoids single fades; `iw*sar` converts
the anamorphic DVD pixels (16:9 PAL: 720x576 with SAR 64:45 becomes 1024x576, then 600x338; after
cropping to 720x432, 600x253). `YAVG` is the mean brightness of the selected frame (Y, 16 to 235).
If it is below **40** (around 11 % above black; black frame 16, fade-outs around 20, night scenes mostly
above), the converter takes the next position, log "job-n: thumbnail at 10 % too dark
(brightness 16), next position". If all four are dark, the brightest one is used. An ffmpeg without a measured value
ends the search after the first position (as before session 23).

The JPEG goes with `Content-Type: image/jpeg` to `PUT /api/v2/jobs/{id}/result?second=<position taken>`;
the server stores the second with the image and thereby completes the job (no separate `done`). Converter
log: "job-n: position 20 %, bars removed (720x576 -> 720x432), brightness 98", then "job-n: done,
thumbnail 600x253 for tit-m". Assigned without the night window, before `convert_video` jobs; only to converters that
list `thumbnail` in `supports.kinds` (from server session 22 on). A converter from session 22 does not know `positions`
and uses `from`/`to` as before; a server from session 22 ignores `?second=`.

**Measured** (Mac, debug build, local server):

| Probe | Positions | Crop | Brightness | Image | Duration |
|---|---|---|---|---|---|
| Gattaca (2.39:1 in 16:9), session 22 without crop | 10 % (613 s) | - | - | 600x338 with bars | under 1 s |
| Gattaca, session 23 | 10 % (613 s) | 720x576 -> 702x428 | 64 | 600x258, without bars | under 1 s |
| `dvd.py --balken-schwarzvorspann` (40 s, 8.4 s black, 2.39:1) | 10 %, 15 % black (16), 20 % | 720x576 -> 720x432 | 98 | 600x253 | 1.1 s |

With Gattaca, the crop also removes the black border on the left and right (18 pixels in total) that many DVDs
have (702 instead of 720 pixels of picture width). Not measured on the Pi (read-only); there an image costs two
ffmpeg runs over 4 MiB each instead of one, with a black lead-in up to eight.

Open: night scenes above the threshold with bright lights stay as they are (no attempt to guess whether
the image is "pretty"); burned-in subtitles in the bar prevent cropping there (DVD subtitles
are separate tracks, so this only affects rarities).

Tests: `ThumbnailTests` (server: parameters with `positions`, JPEG header, creation, pickup only with `kinds`,
PNG and oversized image rejected, `?second=` outside the runtime rejected and otherwise stored,
poster fallback in detail and list, enqueuing with `thumbnails`), `VideoConversionTests.thumbnail`
(converter against the mock server with real ffmpeg: 600x338 from the 16:9 test stream without bars, nothing
left in the work folder), `thumbnailWithoutBarsAndBlackFrame` (DVD from `dvd.py --balken-schwarzvorspann`:
10 and 15 % too dark, 20 % taken, 720x432, 600x253, `?second=8.000`) and `thumbnailCrop`
(plausibility of the crop, size from stderr, old parameters without `positions`).

## 11. Recognizing image subtitles as text: `recognize_subtitles`

Draft from server session 34 (task 28, item 4), **implemented in server session 46** (task 40, item 3).
Tested with a mock tesseract in the converter and on the server with real image tracks, **since server session 50
also against a real tesseract** (5.5.4 in the development VM, `brew install tesseract tesseract-lang`; not installed
in CI, so `realTesseract` does not run there; the repo gets no dependency). Findings below.
tesseract has been installed on the Pi since November 13, 2026 (5.5.0 with `deu`, `eng`); since server session 59 the server creates the
jobs itself at night (docs/server.md, "Subtitles automatically at night").

**Why.** PGS (Blu-ray) and VobSub (DVD) are images. In HLS, Apple devices play only WebVTT and IMSC1 text
(docs/server.md, "Image subtitles in HLS postponed"), and a third-party client without image tracks only sees the
PNG sequence from `GET /api/v2/files/{id}/subtitles/{track}?format=images`. A recognized text track is
playable and searchable for both. OCR misreads (italics, `l`/`I`, umlauts at low resolution); the
original track stays unchanged and remains the reference, and the recognized one is marked "(erkannt)" in HLS.

**Tool.** tesseract (Apache-2.0) as a separate program in the converter's `PATH`, like ffmpeg: no linking,
no library, no dependency of the server or the repo. The language data (`tessdata`, also
Apache-2.0) comes with the installation (`apt install tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng`,
macOS `brew install tesseract tesseract-lang`). The server decodes the image track to PNG and checks and
stores text; only the converter runs OCR.

**Reporting.** The converter looks for tesseract at startup and every `toolPause` seconds, like ffmpeg, and queries
its languages (`tesseract --list-langs`). Only with tesseract and at least one language does it list
`recognize_subtitles` in `supports.kinds`; otherwise it reports `missing: ["tesseract"]` during the normal pickup (with
its other kinds). This is **not** a `converter_without_tool` reason in `/api/v2/health` (that one only appears with
`missing` and empty `kinds`); the overview shows `missing` so the operator can see why the kind is not being
assigned. If both are missing, it reports `missing: ["ffmpeg", "tesseract"]` with empty `kinds`.
Since server session 59 it writes a line to the log at startup, e.g. "tesseract 5.5.0 at /usr/bin/tesseract,
languages deu, eng: recognize_subtitles on" (version from `tesseract --version`), without tesseract "tesseract missing:
recognize_subtitles off (...)", without language data "... without language data: recognize_subtitles off". Under systemd it
shows up with `journalctl -u cinevia-converter`.

**Job.** Created with the `maintain` permission (also via MCP `create_job`) for one image track of a file:

    POST /api/v2/jobs
    {"kind": "recognize_subtitles", "file_id": "dat-1025", "parameter": {"track": 5, "language": "ger"}}

On creation, the server checks:

| Case | Response |
|---|---|
| `track` missing or not a number from 1 | `400` with `integer_from` |
| no track `track` in `tech.subtitles` and no subtitle file with this number | `400` with `track_unknown` |
| text track (SRT, ASS, WebVTT), including a subtitle file next to it (from 10001, e.g. the `.ocr.vtt`; since server session 50) | `400` with `track_no_image` |
| `language` not a language code | `400` with `language_code` |
| variant is a disc image (ISO, IMG, Blu-ray folder) | `400` with `recognize_subtitles_only_file` |

Without `parameter.language`, it takes the track's language, otherwise `und`; two letters (`de`) become ISO 639-2/B. <!-- language-check: german-data -->
It adds `format` (`pgs`, `vobsub`) and `tesseract_language` (ISO 639-2/T, as tesseract names its language data:
`ger` -> `deu`, `fre` -> `fra`, `cze` -> `ces`, `dut` -> `nld`, `chi` -> `chi_sim`, `gre` -> `ell` and
the remaining B/T pairs; `und`, `mul`, `zxx` -> `eng`; otherwise unchanged). A second open job for the same <!-- language-check: german-data -->
track is the same one (`200`). Assigned without the night window and daily limit, only to converters with
`recognize_subtitles` in `supports.kinds`; a converter without `supports.kinds` does not get this kind. Picked up:

    {"id": "job-88", "kind": "recognize_subtitles", "status": "running", "file_id": "dat-1025",
     "parameter": {"track": 5, "language": "ger", "format": "vobsub", "tesseract_language": "deu"},
     "progress": 0, "deadline": 300}

**Flow in the converter** (`Sources/cinevia-converter/Service/TextRecognition.swift`). No file from the source
needed, no mount, just HTTP:

1. `GET /api/v2/files/{id}/subtitles/{track}?format=images` (schedule). On `503 subtitle_being_read` (track
   from a transport stream that the server is still reading), retry with growing intervals up to 30 s, for at most
   one hour.
2. For each entry, the image with `rendering=ocr` (`GET .../images/{number}?rendering=ocr`, does not count toward the
   request limit): the server already delivers it the way tesseract reads best, dark text on
   opaque white at double size. Then `tesseract image.png stdout -l <tesseract_language> --psm 11 tsv`
   (since server session 50; before that `--psm 6` as text): words with line and confidence, from which the lines are built in
   tesseract's order; a line with a mean word confidence below 40 is dropped (no text,
   e.g. a frame). If the language data for `tesseract_language` is missing, it uses `eng`.
3. Progress by images (`PUT /api/v2/jobs/{id}/progress`: "image 12 of 910"), abort as with the
   other kinds. An image on which tesseract fails is dropped (log line with the count).
4. WebVTT: for each entry with text, one cue with `start`/`end` from the schedule (seconds from the start of the file), lines as
   recognized without blank lines, `&` and `<` escaped; center of the image in the upper third: `line:10%`. An entry
   without an end gets two seconds. Empty results are dropped; if no text at all was recognized, the job ends
   with `error` (with tesseract's last error, if there was one).

**Result.** `PUT /api/v2/jobs/{id}/result` with `Content-Type: text/vtt` (UTF-8, at most 4 MiB). The
server checks the `WEBVTT` header, the timestamps (ascending, end after start, at most one minute past the
runtime) and at least one cue (otherwise `400` with `subtitle_invalid`), stores the file as
`<file>.<language>.ocr.vtt` next to the variant's file (`Film (2001).de.ocr.vtt`; without a language
`Film (2001).ocr.vtt`; if the name already exists, `ocr-2` to `ocr-9`, never over an existing file),
completes the job (`Subtitles recognized: Film (2001).de.ocr.vtt`) and responds with the `Job`
(`201`, `Location: /api/v2/files/{id}/subtitles`). Text sent to a job of another kind: `400` with
`subtitles_recognize_only`; file not writable: `400` with `subtitle_store`.

After that, the server finds the file like any subtitle file next to the movie (server session 41, S72): as a track
from 10001 in `GET /api/v2/files/{id}/subtitles` with `file`, in negotiation and in the HLS remux as `TYPE=SUBTITLES`
with a name ending in " (detected)", e.g. "de (detected)" (instead of " (file)"; both are labels the server writes), never `DEFAULT=YES`. It belongs to the file like an
SRT file next to it; anyone who moves the file by hand takes it along like other subtitle files.

**Deviations from the draft** (server session 46, rationale in docs/offen.md):

- The server does not add `parameter.images` (count in the schedule): to do so, it would have to read the whole track
  on creation. The progress shows the count.
- No separate fields `origin: ocr`, `derived_from`, `draft` in `tech.subtitles` and no entry in
  `<file>.cinevia.json`: the file is a subtitle file like any other next to it; it is recognizable by its
  name (`ocr`, `ocr-2` …) and by the "(erkannt)" in the HLS name. This leaves the schema unchanged. Since
  server session 64, the track in `GET /api/v2/files/{id}/subtitles` and in negotiation additionally carries `detected: true`
  (additive): after the first night of automatic recognition on the Pi, a client could only tell the draft by its file name.
- Not for disc images: next to an ISO, the file would sit next to the disc image, not next to the title inside it, and
  the search for subtitle files does not know `.conversions/`. Disc images get `400`.
- The server scales and inverts the image for text recognition (`rendering=ocr`, double size),
  not the converter: it has no image library and is not supposed to get one.
- `forced` does not go into the WebVTT (there is no field for it there).

**Findings with real tesseract** (server session 50, task 44, item 3). The image probe of the test media only carries
rectangles; for quality, `check/tools/text_probe.py` generates an MKV with two PGS tracks (ger
with 12, eng with 5 cues: umlauts, including capitals at the start of the second line, ss, „…“, €, dialogue dashes, italics, one <!-- language-check: german-data -->
line at the top, I and l, digits) and with `dvd` the same cues as VobSub in 720x576 (ffmpeg `dvdsub`, four
colors); `evaluate` compares the recognized WebVTT with the expected text. Results against a local server with the
converter (character errors by Levenshtein):

| Probe | `--psm 6` (until session 49) | `--psm 11` with TSV (since session 50) |
|---|---|---|
| PGS ger, 1920x1080 | 7 of 12 cues identical, 3.0 % | 11 of 12 identical, 0.7 % (only `…` as `...`) |
| PGS eng | 5 of 5, 0 % | 5 of 5, 0 % |
| VobSub ger, 720x576 | – | 9 of 12, 1.2 % (`…`, period as comma in italics, `Ila` as `lla`) |
| VobSub eng | – | 3 of 5, 2.9 % (italic `I'll` as `lil`, straight instead of typographic quotation marks) |
| Rectangle of the image probe (no text) | cue "nl" (confidence 10) | no cue, job `error` "no text recognized" |

Lines, line breaks, times and position (`line:10%`) matched the expected text in all tracks. `--psm 6`
(one block of uniform lines) cut off the dots of capital umlauts at the start of the second line with tight line spacing
("Ärzte" -> "Arzte", "Österreich" -> "Osterreich") and put "_ " in front of dialogue and italic lines; <!-- language-check: german-data -->
the same line on its own was read correctly. `--psm 11` reads each line separately; blank lines in between are dropped in
`sanitize` anyway. `--psm 4` read like 6, `--psm 7` and `13` (single line) split two-line cues. Without
`rendering=ocr` (white text with outline on transparent), the errors were 27 to 58 %; single instead of
double size was slightly worse, 3x and 4x brought nothing and misread digits ("1989" -> "1959").
Real subtitles had a mean word confidence of 83 to 96 per line, the misread area 4 to 10:
hence the limit of 40. What remains (`…`, `I`/`l` in sans-serif fonts, italics at DVD resolution) is up to
tesseract and the font, not post-processing in the converter (a replacement `...` -> `…` or `l` -> `I` would hit
correct places just as well). Speed in the VM (Apple silicon): 12 images in 1 to 2 s including loading.

S76 with the real tool: if the overview lists a converter with `recognize_subtitles`, S76 gives it the
job (up to 90 s for pickup, up to three minutes until completion) and checks the result (`done`,
`subtitles_recognized`, the new track from 10001 as WebVTT with cues, `track_no_image` for it). This revealed
that `recognize_subtitles` returned `track_unknown` instead of `track_no_image` for the recognized file itself (fixed).
Passed locally for PGS and VobSub. Every such run places another `.ocr-<n>.vtt` next to the file; S76
therefore remains for local servers only.

**Spot check with a real disc** (server session 51, task 45, item 3). *The comparison against a text track
of the same language was not possible:* no sample in `~/Testdaten` or `check/test-media` has both. The three
Blu-ray rips (Blade Runner 2049, Dune, Mad Max Fury Road) carry only PGS, the DVD disc images (Gattaca, The Loved Ones)
only VobSub (and `recognize_subtitles` does not accept disc images anyway, `_only_file`), and the test media are generated. Fetching
a text track from the internet was out of the question. Instead, measured on real Blu-ray subtitles without an expected text:
15 minutes from Blade Runner 2049 (`ffmpeg -ss 1200 -t 900 -c copy`, video and the PGS tracks eng and deu) against
a local server with the converter and tesseract 5.5.4. Counted: cues against the track's display sets (ffprobe),
times, words in the dictionary (`/usr/share/dict/words`, English only), lines with a lowercase start, cues without
punctuation at the end.

- **Finding: characters at the image border were lost.** PGS objects from Blu-rays are cropped to the text,
  so the image with `rendering=ocr` had no margin. tesseract lost the first letter there ("ank you.",
  "oney, you can go", "here do you wanna go first?", "et down here", German "ankKe", "och näher") and the period at the <!-- language-check: german-data -->
  end. With 4 white pixels of margin it already read correctly, without margin it did not; the generated text probe had never
  shown this, because `text_probe.py` places the text into the object with spacing.
- **Fixed (additive):** new parameter `margin` (0 to 64, only with `rendering=ocr`, openapi.yaml), the converter
  fetches the images with `margin=24` (choice below). A server without `margin` ignores it; the size without `margin` remains `2 * width` x
  `2 * height` as in the protocol. S76 checks the size with `margin=16` and `400` without `rendering=ocr`.

| 15 minutes of Blade Runner 2049 | eng without margin | eng with `margin=16` | deu without margin | deu with `margin=16` |
|---|---|---|---|---|
| Display sets with image / cues | 132 / 131 | 132 / 131 | 139 / 138 | 139 / 139 |
| Cues with times like the display sets | – | 131 | – | 139 |
| Cues without punctuation at the end | 18 | 0 | 22 | 2 |
| Lines with a lowercase start (including real continuations) | 57 | 36 | 64 | 54 |
| Words in the dictionary | 89.7 % | 90.9 % | – | – |

Recomputed image by image (the same PNGs, tesseract with and without 16 pixels of margin), the margin changed 39 of 132
English and 34 of 139 German results, all but one for the better ("drin" became "dfrin"). What keeps the
dictionary rate below 100 % is mostly names and technical terms (Sapper, Morton, ossuary, GPH), plus a few
misreadings. The empty cue of the English track is an image without legible text. So times and number of cues are correct;
the error rate against an expected text remains open until there is a sample with a text track.

*Choice of the value.* The same images with 0 to 32 pixels of margin (tesseract `--psm 11`, without the converter's
confidence limit), plus the 17 cues of the text probe (ger and eng) against their expected text:

| Margin | 0 | 4 | 8 | 12 | 16 | 24 | 32 |
|---|---|---|---|---|---|---|---|
| Blu-ray (271 images): lines with a lowercase start | 121 | 94 | 94 | 89 | 90 | 88 | 88 |
| Blu-ray: cues without closing punctuation | 40 | 20 | 3 | 3 | 2 | 2 | 2 |
| Text probe: cues equal to the expected text (`…` as `...`) | 17/17 | – | 17/17 | 17/17 | 16/17 | 17/17 | 17/17 |

With 16, tesseract once read "Apfel" instead of "Äpfel" in the text probe (not with 12 and 24): an accident of position, not a <!-- language-check: german-data -->
trend. The converter uses 24; S76 checks `margin` with 16 (size only). Across the whole chain (server, converter,
TSV with confidence limit), the ger text probe with `margin=24` reads as in session 50: 11 of 12 cues error-free,
character errors 0.7 %. The English track did not complete in this pass (the job hung on a closed
connection, a server bug, fixed in session 51).

**Re-measured in server session 52** (as of 1352f7c, debug build, tesseract 5.5.4, across the whole chain: own
server with the text probe as source, `cinevia-converter serve` without mount, jobs via `POST /api/v2/jobs`, both
assigned with acknowledgment of receipt): **eng 5 of 5 cues equal to the expected text, 0 of 172 characters wrong (0.0 %)**; ger 11
of 12, 3 of 429 characters (0.7 %), the one cue only `…` as `...` as before. Lines, times and position in both
tracks all correct. Both jobs together took 6 s from creation to `done` (5 and 12 images). With this, the
text probe with `margin=24` has been measured in both languages; the choice stands.

**What this would mean for the Pi.** tesseract needs roughly 0.2 to 0.5 s per image on a Pi 4; a DVD track
with 900 images therefore 3 to 8 minutes, a Blu-ray PGS track with 1500 images 5 to 12 minutes (estimated,
not measured). That is small compared with `convert_video`; no daily limit is needed.

**Open:** enqueuing for all image tracks (`POST /api/v2/jobs/enqueue` with `subtitles: true`?), whether recognized
tracks are offered only on request (setting, owner), a spot check against a real disc with a text
and image track of the same language (not possible in session 51, no such sample; instead real PGS without
expected text, see above) and the measurement on the Pi.

## 12. Stills as backdrops: `backdrop_image`

Since server session 73 (task 67): if a title has no backdrop from the lookup, the converter extracts a
still from the title's own variant (docs/server.md, "Stills as backdrops"). The server creates the jobs itself at night;
by hand:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"kind": "backdrop_image", "title_id": "tit-…"}' https://127.0.0.1:48443/api/v2/jobs

**Flow** (`Backdrop.swift`):

1. For MKV, load the header (`parameter.header`, the file up to the first cluster) once.
2. For each position (15 to 75 %), load the range (`curl -r` on `parameter.source`); for MKV, combine header and range into one file.
   From this, ffmpeg picks the most typical of 12 frames (`thumbnail`), converts to square pixels,
   scales to at most `width` (1920) and outputs PPM: 8 bit, with `hdr` 16 bit with the BT.2020 matrix, without converting
   the curve.
3. The converter computes everything else itself so that it does not depend on the ffmpeg build (zscale is missing, for example, in
   Homebrew's ffmpeg): for HDR, the PQ or HLG curve to nits, BT.2020 to BT.709, a Hable curve on the luminance
   (exposure 3, peak 1000 nits; 18 nits become mid-gray around 110, 100 nits around 195 of 255), the colors carried along
   proportionally and desaturated toward the luminance above white (no washed-out and no shifting
   colors), then the sRGB curve.
4. **Letterbox across all candidates together:** a row (column) from the edge is a bar if its mean
   brightness is below 20 in every candidate; plus 2 pixels of margin, even dimensions; not if less than 30 %
   of the height or half the width would remain. An image that is flat as a whole (sharpness below 0.75: decoded gray,
   black frame) does not get a vote. This way a single dark image does not cause a wrong crop (the
   owner's deputy's observation of December 10 with `cropdetect`).
5. For each candidate, brightness (mean, 0 to 255) and sharpness (mean absolute value of the Laplace operator, every
   second pixel) within the crop. Discarded: dark (below 28, like the thumbnail threshold in full range), bright (above 225),
   blurry (below 1.5 or below 35 % of the sharpest). Of the rest, the sharpest wins; if none remains, the
   job ends with "no usable still (15 % dark, ...)".
6. ffmpeg crops and writes the JPEG (`-q:v 2`); it goes as `image/jpeg` with `?second=` to
   `PUT /api/v2/jobs/{id}/result` and completes the job. Log: "job-6: position 25 %, bars removed (1920x1080 ->
   1920x796), brightness 41, sharpness 4.6, 7 candidates, discarded: 45 % dark, 75 % blurry".

Since task 68, the server only shows a still once someone with `manage` has approved it (docs/server.md,
"Still approval"); nothing changes for the converter. After a rejected image, a job with
more positions follows (up to 13), without the rejected ones.

The converter reports `backdrop_image` in `supports.kinds` as soon as it has ffmpeg. The HDR test medium
(`hevc10-2160p23976-hdr10.mkv`, color bars at the PQ maximum) rightly results in "no usable still" (everything
above 225); `BackdropConverterTests` checks the tone curve with its own PQ values. Open: look at real HDR material on the
Pi (owner's deputy).

## 13. Companion audio: `convert_audio` with `parameter.companion_audio`

Since server session 76 (task 70): DTS, DTS-HD and TrueHD tracks once as an E-AC-3 audio file (`.mka`) next to the
original (docs/server.md, "Companion audio"). The server fills in the job (tracks with PID or index, parts per PlayItem
with byte range, IN/OUT and entry points, duration); the converter (`CompanionAudio.swift`) computes:

1. Source: for disc images, the playlist's `/title-stream` via range (curl), for files the file (mount or
   downloaded). Probe the header once (channel layout per PID or index).
2. One encoder per track (`ffmpeg -f f32le … -c:a eac3 -b:a 640k -f eac3`), fed through a FIFO; preceded by 1280 silent
   samples. Per part two ffmpeg processes in a row: the first decodes and brings each track to one fixed format (48 kHz,
   float, 7.1/6.1 via `pan` to 5.1 with side and rear channels at -3 dB each), the second does the timing with `-copyts`:
   `atrim` from IN to OUT, `aresample=async` (gaps filled with silence), length rounded from the accumulated 90 kHz
   boundaries (no drift). Two, because ffmpeg rebuilds its filters when the format changes inside a track (24-bit logo
   before a 16-bit movie) and would pad and trim from the start again. Parts under 3 s may lack tracks (silence instead).
   At the end, pad to full frames.
3. Muxing: omit the first E-AC-3 frame (`-skip_initial_bytes`) so that time 0 is the first sample and no
   `CodecDelay` is needed; language, title and order from the source.
4. Self-check (`CompanionAudioCheck.swift`): beginning, 25/50/75 %, end (20 s each) and every clip change (10 s before
   and after); silent spots are moved on by 30 s up to six times, and a track with fewer than 5 spots with signal gets
   up to 12 further ones. For each spot and track, decode source and result,
   offset via cross-correlation of the channel sum (coarse, then fine), error distance per channel below 2 kHz (LFE
   below 120 Hz), level, peak, frame count. Report `<audio-file>.check.json`; a finding: `error` with
   `companion_audio_check`, nothing delivered. If clipping is the only finding, the affected tracks are encoded once more,
   quieter by the peak above 0 dBFS plus 0.5 dB (at least 1, at most 6 dB; `gain` in the report), at most twice.

ffmpeg (Debian package on the Pi) is only invoked; the E-AC-3 encoder and DTS decoder are those of libavcodec. Whether
delivering E-AC-3 files to customers raises a separate licensing question is for the owner to decide (offen.md list 77).
