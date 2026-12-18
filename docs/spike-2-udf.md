# Spike 2: Reading UDF 2.50 and ISO 9660 (initial state, as of 2026-11-08)

Question from docs/analyse.md section 12: Can our own disc core read real Blu-ray disc images well enough
that the server and the app can play directly from the .img (so that keeping a second copy as MKV can be dropped)?
This state covers local reading and parsing of the playlists (MPLS/CLPI); range reads over HTTPS and
further disc images are still missing.

## Building blocks (CineviaCore/Sources/CineviaCore)

- `RangeReader`: protocol for range reads. Currently `LocalFile` (pread), `MemoryReader`,
  `Excerpt`, `Cache` (blocks for slow sources); HTTP will follow.
- `UDF`: anchor (sector 256, 512, N-256, N-1; sector size 2048/4096/512), Volume Descriptor Sequence
  with reserve sequence and Volume Descriptor Pointer, Partition and Logical Volume Descriptor,
  partition maps of type 1, Metadata (with the mirror as fallback) and Sparable (without sparing table),
  File Set Descriptor, File Entry and Extended File Entry, Indirect Entry, short_ad/long_ad/ext_ad,
  chains of Allocation Extent Descriptors, unrecorded extents (read as zeros),
  embedded data, directories as one contiguous stream (File Identifiers spanning extent boundaries),
  OSTA CS0 (8 and 16 bit). The checksum and CRC of every tag are always verified; tag location and
  partition bounds in strict mode.
- `ISO9660`: Primary and Joliet Volume Descriptor, directory records (not across sector boundaries),
  files made of multiple extents (level 3, > 4 GB).
- `DiscImage.openFile`: UDF first, otherwise ISO 9660. `FileInDiscImage` turns any file in the image back into
  a `RangeReader`, i.e. it provides range reads of an M2TS directly from the .img.

- `Bluray/`: MPLS (PlayItems with IN/OUT, angles, STN table with tracks and languages, PlayListMarks
  as chapters) and CLPI (program streams, SequenceInfo, EP_map with coarse and fine entries),
  `BlurayDisc` (load playlists, pick the main feature, clip info and stream of a clip), `DiscImageFiles`
  (the files of a disc image as a `FileProvider`, so that `BlurayDisc` reads directly from the .img).

Not supported: Virtual Partition (VAT), sparing table, streams/extended attributes, Rock Ridge.

## MPLS/CLPI from the app (as of 2026-11-08)

Taken over from `filmhort-app` (`FilmhortEngine/Bluray/BlurayStructures.swift` and `BlurayDisc.swift`), <!-- language-check: german-data -->
with nothing changed in the app repo. Goal: the app later takes these types from `CineviaCore` instead of its
own copy, so server and app pick the same main feature.

- Same public shape: `BlurayPlaylist`, `BlurayPlayItem`, `BlurayMark`, `BlurayStream`,
  `BlurayClipInfo`, `BlurayError`, `BlurayDisc`, `FileProvider`, `FileProviderError`, `Chapter`,
  `Nanoseconds`, with the same fields and names.
- No Foundation. Deviations this forces: `parse` accepts any byte collection (`Data` as well as
  `[UInt8]`, so call sites in the app stay the same); `FileProvider.contents(of:)` returns `[UInt8]?`,
  `source(_:)` and `BlurayDisc.streamSource(_:)` return a `RangeReader` instead of `ByteSource`. The
  app's providers (local, HTTP) need a thin adapter for this.
  `BlurayStream.samplingRate`/`channelCount` are public because the app's demuxer uses them.
- Not taken over: `BlurayPlaylistDemuxer` and `MediaOpener` (playback, stays in the app).
- Main feature: until 2026-11-09 as in the app (longest running time), since then in stages (see section
  Main playlist below). The app still picks by the old rule.
- Tests: the app's synthetic tests (MPLS with STN and angles, CLPI with an EP_map crossing the
  17-bit boundary, main playlist on a tie, broken playlist, missing BDMV) and the real disc image.

`cinevia-server disc-image the-loved-ones.img` (release, Mac):

    Blu-ray: 11 playlists
      00002.mpls 1:24:05.874 17 chapters, 1 PlayItems (00006)
      00005.mpls 0:19:21.160 1 chapters, 20 PlayItems (00007+00007+...)
      ... (nine short ones: logos, menu, trailers)
    Main feature: 00002.mpls, 1:24:05.874, 17 chapters
      Clip 00006.m2ts 20211873792 bytes, 1:24:05.874, angle 1; video audio:deu audio:eng audio:eng pg:deu pg:deu ig:deu
    Chapters: 0:00:00.000 0:07:28.281 0:10:58.741 ... 1:24:05.123

Playlists and main feature take less than 1 ms once the tree has been read. Cross-checks, independent of the
Swift code, on the image mounted with hdiutil:
- A small Python reader of the MPLS fields returns the same IN/OUT times (27,000,000 to
  254,064,337 at 45 kHz, i.e. 5045.874 s) and the same 17 chapters to the millisecond.
- ffprobe reports 5045.888 s for `00006.m2ts` (the transport stream runs a few frames past OUT).
- The CLPI of 00006 has start and end equal to the playlist's IN/OUT; `SPN_count x 192` is exactly the
  file size; samples across the whole EP_map each hit a packet in the M2TS (19 extents) with
  sync byte 0x47 behind the 4-byte header.

On the question of the duplicate MKV copy: the core finds the main feature in the .img, its duration, chapters,
tracks with languages and the byte ranges of the stream, without mounting and without a third-party library. Whether
the app plays from it as smoothly as from an MKV (seeking via the EP_map, transitions between
PlayItems) can only be shown by trying the app against the server.

## Main playlist (as of 2026-11-09)

On many discs the longest playlist is not the movie. Against the 116 Blu-ray disc images on the Pi
(MPLS files fetched read-only, new choice computed locally) the old rule picked the wrong one for 83:

- **Loops** (78 discs): a short clip repeated hundreds of times, longer than the movie. `00071.mpls` with
  00071 + 200 x 00072 (3:37; Arbitrage, Killing Them Softly, The Hateful Eight, Valerian),
  `00020.mpls` with 300 x one clip (Star Wars, Deadpool, Alien: Covenant, Game of Thrones),
  `00000.mpls`/`00133.mpls` with 240 x (Lucy, The Purge, Bourne), `00004.mpls` with 800 x (Insidious);
  Game of Thrones s02e10 `00955.mpls` with 743 PlayItems from many clips, each piece three times
  (still 16 h of unique content).
- **Collection** ("play all"): Gravity `00201.mpls`, nine documentaries (1:46) versus the movie
  (1:30); series discs with all episodes.
- **Movie with appendix:** The Dark Knight Rises `00091.mpls` = movie + 53 short clips (+13 min).
- **Bonus version:** Inception `00101.mpls` (Extraction Mode, movie with inserted clips, 3:10,
  one audio track) versus `00100.mpls` (2:28, four audio tracks).

Rule in `BlurayDisc.mainPlaylist`, in stages:

1. `uniqueDuration`: per clip, the union of the ranges [IN, OUT). Playlists whose running time consists of
   more than 10 % repetition come last.
2. Collections (3 or more PlayItems, each also present as its own playlist, none seamlessly connected) and
   playlists that start with another playlist in full and append more than 1 min but less than a
   quarter come next. "Seamless" means `connection_condition` 5 or 6: Disney also stores
   each reel as its own playlist (Rogue One: 20 reels) but connects them seamlessly in the movie;
   bonus collections have 1. An appendix of a single frame (Monsieur Claude: movie + 1 black
   frame, only this playlist has chapters) does not count.
   Likewise (since 2026-11-12) chopped-up playlists: 100 or more PlayItems, none seamless, on average under one
   minute per PlayItem, i.e. obfuscation built from many different short clips without repetition.
3. Among the rest with at least 60 % of the longest unique running time: the one with the most
   audio and subtitle tracks.
4. Then longest unique running time (in seconds), more chapters, fewer PlayItems, name.

With this, all 116 main playlists match the running time of the movie or of an episode. Not detected would be
decoy playlists without repetition that merely reorder the same clips (Disney with 99 playlists of equal
length); there are none in this collection. The list of discs whose choice changed is in
docs/offen.md 35. `cinevia-server disc-image` shows the running time without repetitions for loops.

Re-check 2026-11-12 (server session 56, `cinevia-server disc-image` on the Pi with dist/ fa26e3c, read-only): Return
of the Jedi (00020 5:12:30 from 00020 + 301 x 00021, 00720 2:14:48 from 451 x one clip; movie 00800 = 00850 =
00300 + 00301, 2:14:47), Bourne Identity (00133 3:58:12 from 242 x one clip; movie 00000), Valerian (00071),
Mission: Impossible 5 (00020, 01000, 01001), The Force Awakens (00000 from 304 pieces, 00020; movie 00800 alongside
00801/00802 with a different intro), Dune: the movie in every case. The 18750.7 s (and 14292.3, 13079.1 s) that the
reconciliation still listed as the disc's running time were records from the first import before this rule
(docs/server.md, reconciliation, state 10). The structures are kept as a test in `BlurayTests.obfuscatedDiscsFromPi`.

## Real disc images (~/Testdaten, checksums OK according to kopie.log)

`cinevia-server disc-image <file> --strict`, release build, Mac:

| Disc image | File system | Contents | Time for the whole tree |
|---|---|---|---|
| gattaca.img (4.2 GB, DVD) | UDF 1.02, partition from sector 257, 2,057,407 blocks; plus ISO 9660 as bridge | VIDEO_TS, 10 files, VOBs just under 1 GiB each | 1 ms |
| the-loved-ones.img (21.5 GB, Blu-ray) | UDF 2.50, partition from sector 257, 10,483,231 blocks, Metadata Partition (metadata file in 1 extent) | 76 files, 16 directories, 20.8 GB | 4 ms |

Blu-ray in detail:
- `BDMV/index.bdmv` (216 bytes, starts with `INDX`), `BDMV/MovieObject.bdmv`, 11 playlists under
  `BDMV/PLAYLIST/*.mpls` (all start with `MPLS`), 15 streams under `BDMV/STREAM/*.m2ts`,
  plus CLIPINF, BDJO, JAR, META, AUXDATA, BACKUP and CERTIFICATE.
- Main feature `BDMV/STREAM/00006.m2ts`: 20,211,873,792 bytes in **19 extents** (allocation descriptors
  of at most 0x3FFFF800 bytes each), stored back to back on the disc without gaps, i.e. one extent starting at
  byte 609,957,888 in the image.
- The image is decrypted: 2,000 random samples hit the sync byte 0x47 of each 192-byte packet at the
  computed positions.

## Comparison with the macOS UDF driver

The test `RealDiscImagesTests` mounts the image with `hdiutil attach -readonly -nobrowse` and compares:

- Blu-ray: all files under 16 MiB byte-identical in full; for the main feature 256 KiB each at the start,
  the end, around each of the 18 extent boundaries (multiples of 0x3FFFF800) and at 16 random positions: identical.
- DVD: the UDF and ISO views show the same files with the same sizes and extents; small
  files and pieces of the largest VOB match the driver.
- All disc images read without errors in strict mode (tag locations, partition bounds).

## Synthetic disc images (run anywhere, without real discs)

`hdiutil makehybrid` only writes UDF 1.02/1.50 (without Metadata Partition), and mkisofs is not
installed. That is why `CineviaCore/Tests/CineviaCoreTests/TestDiscImage.swift` builds a UDF 2.50 image by hand,
deliberately containing what libudfread cannot handle or what is rare on real discs:
a metadata file in two pieces, a directory with 120 entries across four scattered blocks, three of them
via Allocation Extent Descriptor, File Identifiers across block boundaries, a file over 5 GB with a
gap, an embedded file, a UTF-16 name, a broken metadata file with a mirror. The image is sparse
(only written sectors are held in memory), so it needs no disk space.
In addition, hdiutil images (UDF 1.02, 1.50, ISO+Joliet, UDF+ISO bridge) and an ISO with a file made of three extents.

In the two real disc images all directories sit in one extent; fragmented directories
have so far only been tested synthetically.

## Open for spike 2

- Range reads over HTTPS (`RangeReader` for HTTP, with `Cache` in front of it) and measuring the
  round trips when opening.
- Two more disc images as planned: UHD (UDF 2.60/2.50, HEVC) and a Disney disc with many playlists.
- Switch the app to `CineviaCore` for MPLS/CLPI (a matter for the app session) and play from the .img
  against the server; then answer the question about the duplicate MKV copy.
- Titles from the disc image in the server's catalog (main feature as title, bonus material as extras).
