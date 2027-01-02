# Changelog

All notable changes to the Cinevia server, converter and protocol. Format:
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/). The protocol has its own version (`protocol/openapi.yaml`).

## [Unreleased]

## [2.4.0] – 2027-01-02, performance check, time rules for children

### Added

- **Performance check.** Measures disks, server, network and the device, alone and together with a film, names the one thing that slows playback down and
  says what helps. Started in the app (from 1.2.0): Settings, Performance. Only at home, and not while somebody is watching.
- **Playback log.** The app hands in a short summary of every playback: stalls with their cause and the seconds before. Kept for 30 days, on your server
  only; can be switched off in the app. The assistant reads checks and stalls with `read_performance`.
- **Time rules in the kids area**, off by default and per child: an amount per day (episodes and films, or minutes) and the hours in which watching is
  allowed, separate for school days and the weekend. An episode runs to its end, a film to the end of the chapter, at most 15 minutes longer. With the
  parent PIN: more time, no limit or watching together, for today only.

### Fixed

- Playback position and time rules: a device whose clock is ahead no longer keeps the others from saving, and its minutes count.
- A disk that is not mounted, or a folder the server cannot read, no longer empties the library: titles stay with progress and watchlist.
- `update.sh` from 1.x to 2.x: if the update fails, the old installation comes back completely, also with `--rollback`. It waits for a new version that
  needs longer to start.
- Daily backup: the last backup that can be restored is no longer deleted when a trial restore fails.
- A damaged `sources.json` is replaced from the catalog; the damaged file is kept.
- Impossible numbers from devices, converters, sidecars and damaged media files no longer end the server.
- Jobs: filter by kind, target frame rate and audio tracks work as described in the protocol.
- NTSC DVDs with a high bitrate are recognised as film (23.976) again.
- `sudo cinevia-server diagnose` no longer reports missing write access after the recommended `setfacl`; the install hints also work on a fresh Debian.
- Lookup: posters and descriptions that could not be fetched are fetched later; articles in titles sort correctly in more cases.

### Security

- Profiles with an age rating: jobs, check reports, companion audio, messages of other devices and the resources of the assistant no longer name or serve
  titles the profile may not see.
- Keys for the lookup are not passed on when another host answers with a redirect.

## [2.3.0] – 2026-12-30, kids area, answers from the assistant

### Added

- **Kids area.** Off until parents set a PIN. Each child gets its own view with films for its age, or only what the parents release; single films and
  series can be released or hidden. A device in a child's profile has no administration and leaves it only with the parent PIN. Set up in the app (from 1.1.0);
  a forgotten PIN is replaced in the web interface or with `cinevia-server kids pin`.
- **Ask your assistant**: the MCP tool `help` answers questions from about 240 topics in English and German, without internet.
- **Prepared changes**: with `prepare_action` the assistant prepares adding a folder, creating a profile or inviting somebody, and gives you a link. Only your
  click in the browser carries it out.
- MCP: `continue_watching`, `read_log` (redacted, permission `manage`), and `search_titles` by audio language.

### Security

- The web interface can no longer be shown in a frame of another site.

## [2.2.0] – 2026-12-29, watch away from home, everything through MCP

### Added

- **Watch away from home by invitation.** A second port for the internet, off by default, offers watching and nothing else: no
  setup, no administration, no pairing. A device gets in with an invitation (link, code or QR code), once and for one device;
  "End access" also stops a running movie. Films go straight from your server to the device, without a service in between.
- **Set up in the browser**: "Pairing", "Access from the internet" leads through switching it on, the router and a test. Guide with
  common routers: `docs/remote-access.md`.
- "Test access" asks a small service outside your home whether your line can be reached. Only when you press it; default
  `reach.juergenkoller.software`, off with `"awayCheck": ""`.
- **Inviting from the Apple TV or iPhone**: allow a device "May invite" under "My devices". Off by default, one day per invitation, never
  more than the device may see itself. "Also away" lets your own devices fetch their access for outside at home.
  With "New devices wait for my approval" nobody gets in before you have approved the device.
- **Everything important through MCP**: `list_devices`, `start_playback` and `control_playback` start and control films, `help` has the
  instructions from installing to backing up discs, `list_jobs` shows why a job failed.

### Changed

- Without `Accept-Language`, status, help and prompts of the MCP server are in English instead of German.

### Fixed

- Revoking a token also revokes the ones before and after it in its renewals and stops their running movies at once.
- Backups made by servers before 2.0 can be restored again.
- Servers with data from 0.2.0 start again.

### Migration

Nothing to do. Inviting from devices and watching away from home need app 1.0.1 or later. Before going back to 2.1.0, take "May invite"
away from your devices and end the access of devices that still wait for approval.

## [2.1.0] – 2026-12-28, damaged files, HD DVD, search in two languages

Recommended for every installation: this version also closes a way to stop the server with a single request.

### Added

- **Damaged files are found.** The server reads every movie once in the background and lists the places a disc could not be
  read (Blu-ray, DVD and MKV), with their playback time: `File.integrity`, `GET /titles?damaged=true`, progress in
  `GET /jobs/overview`. It pauses while someone is watching. Off with `integrityCheck: false`.
- **HD DVD** is recognized, in disc images and in file names (`Movie (2006) HD DVD.mkv`), as its own format in
  `GET /titles?format=`. Images that are still encrypted are no longer offered; another file of the title plays.
- **Search by the title in the other language**: movies and series are also found by their German and English names
  (Wikidata, movies also TMDB).

### Changed

- The disc image and the MKV made from it become one title without confirmation. DVD, Blu-ray, 4K and HD DVD of a movie stay
  separate titles.
- HLS starts in the preferred language, and surround audio comes before stereo in the same language.
- The converter uploads its result when the source is mounted without write access.

### Fixed

- **Picture and sound stay in step on UHD disc images over HLS.** Up to half a second of audio was missing at the end of
  nearly every segment.
- **A single request with a huge number could end the server**, on any path and without a token. Such numbers are now
  limited or refused.
- Companion audio made before 2.0 is offered again; databases already migrated are repaired on the first start.
- Companion audio works for more discs: format changes inside a track, sources mastered up to full scale, silent passages and
  very short last parts.
- A converter on macOS notices a failed download and repeats it.

### Migration

Nothing to do. On the first start the metadata of existing titles is fetched once more (at most 200 titles per run), and the
background check reads every file once.

## [2.0.1] – 2026-12-18, sidecars of 1.x readable again

### Fixed

- **Sidecars written by 1.x are read again.** 2.0.0 rejected every `<file>.mediathek.json` because of its old format
  name and logged "Sidecar ... is not readable" (or ignored it silently). No data was lost: the catalog was correct
  and sidecars that cannot be read are never overwritten. With 2.0.1 moved or reappearing files find their titles
  again, double and orphan detection use the sidecars, and changed sidecars are written as `<file>.cinevia.json`.

### Changed

- The catalog export (`GET /export`, `export.json` in backups) is now `format: cinevia-export`. Exports and backups
  written by earlier versions are still imported and restored; `/api/v1` keeps showing the old name.
- Stream URLs (`z1_...`) are signed under the new product name; URLs issued by 2.0.0 stay valid until they expire
  (at most six hours).
- The remaining traces of the former product name outside the compatibility layer were removed; it now appears only
  where older installations, apps and approval lists are recognized.

### Migration

Nothing to do. Update as usual; the protocol stays at 2.0.0.

## [2.0.0] – 2026-12-18, English throughout

Cinevia now speaks English everywhere: code, command line, MCP tools, protocol, logs and docs. Apps and
installations from 1.0 keep working unchanged.

### Changed

- **Protocol 2.0.0** under `/api/v2` with English paths, fields, values and message codes (`/titles`,
  `/files/{file_id}/stream`, `/playback/negotiate`, `/jobs`, `/health`, ...). OpenAPI 3.1 in `protocol/openapi.yaml`;
  `protocol_versions` lists `1.0.0-rc.1` and `2.0.0`.
- **MCP tools, prompts and resources** in English: `search_titles`, `check_title`, `start_playback`, `create_job`,
  `diagnose`, `create_report`, `status`, ... (complete list in `protocol/mcp.md`); prompts `cinevia_introduction` and
  `cinevia_troubleshooting`, resources `cinevia://help/{topic}`.
- **Command line** in English: `cinevia-server pairing`, `pairing confirm <code>`, `web-link`, `diagnose --json`,
  `token create --name NAME --permissions read,manage`; common options `--data`, `--configuration`.
- **Installation**: `install.sh --non-interactive --source DIR --pairing-wait SEC --dry-run --port`, Docker with
  `compose.example.yml` (`FILMS`); the converter is `cinevia-converter`.
- **Updates**: the approval list is `approvals.json` (signed text `cinevia-approval 1`).

### Compatibility

- `/api/v1` stays available unchanged (protocol `1.0.0-rc.1`), so the **Cinevia app 1.0 (build 18)** keeps
  working with a 2.0 server; newer apps use `/api/v2` and still work with a 1.0 server.
- Bonjour announces `_cinevia._tcp` and, as before, the legacy name for older apps.
- Old MCP tool names and old command-line commands and options remain as hidden aliases.
- Servers 1.x keep reading their own approval list; every release publishes both lists.

### Migration

Nothing to do: install the update with `install.sh`, the `.deb` or the Docker image as usual. On the first start the
server renames stored data in place and without loss (configuration, sidecars, inventory, backup folders now
`backup-<time>`, job IDs now `job-<n>`, DVD title names now `title-<n>`). Older names are still read, and existing
files keep their paths. Self-update from 1.x is offered as soon as the signed approval lists are attached to this
release.

## [1.0.0] – 2026-12-17, first public release

The first public state of Cinevia. Development happened in a private repository before; this release
starts a fresh history.

### Included

- **Server** (`cinevia-server`): catalog in SQLite, sources on local disks and network shares, delivery
  per HTTP Range, HLS by remuxing, Bonjour discovery (`_cinevia._tcp`, also the legacy `_filmhort._tcp` for <!-- language-check: german-data -->
  older apps), pairing, tokens with permissions, devices and remote control, events (SSE), daily backup,
  updates with checksum and rollback.
- **Disc reading** without mounting: UDF 2.50, ISO 9660, Blu-ray playlists (MPLS/CLPI), DVD IFO,
  Matroska, MPEG-TS/PS; image subtitles (PGS/VobSub) as pictures for clients without a renderer.
- **Matching** with evidence and status, Wikidata and TMDB (your own key), series and episodes,
  duplicate detection, watchlist, profiles.
- **Converter** (`cinevia-converter`, optional): audio conversion, DVD to H.264, preview images,
  motion smoothing on macOS.
- **MCP** at `/mcp`: every function of the web interface, plus `diagnose` and `create_report` for
  help with operation and bug reports.
- **Getting started over MCP** (names as of 2.0.0): tool `status`, prompts `cinevia_introduction` and `cinevia_troubleshooting`,
  help resources `cinevia://help/{topic}`; `server.json` for the official MCP Registry.
- **Protocol** `1.0.0` release candidate (`1.0.0-rc.1`, `/api/v1`) with OpenAPI 3.1, message codes, permission
  matrix and the conformance test (levels A–C).
- **Installation** for Raspberry Pi OS, Debian and Ubuntu (arm64, amd64): `install.sh`, `.deb`,
  Docker image on GHCR. Installations of earlier versions move over on update; old command-line options
  keep working.

### Known limits

- Tested on our own hardware (Raspberry Pi with RAID, Apple TV 4K, Mac); other setups are new ground.
  Reports are very welcome.

[Unreleased]: https://github.com/cinevia-app/cinevia/compare/v2.0.1...HEAD
[2.0.1]: https://github.com/cinevia-app/cinevia/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/cinevia-app/cinevia/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/cinevia-app/cinevia/releases/tag/v1.0.0
