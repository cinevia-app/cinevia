# Changelog

All notable changes to the Cinevia server, converter and protocol. Format:
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/). The protocol has its own version (`protokoll/openapi.yaml`).

## [Unreleased]

## [1.0.0] – 2026-12-17, first public release

The first public state of Cinevia. Development happened in a private repository before; this release
starts a fresh history.

### Included

- **Server** (`cinevia-server`): catalogue in SQLite, sources on local disks and network shares, delivery
  per HTTP Range, HLS by remuxing, Bonjour discovery (`_cinevia._tcp`, also `_filmhort._tcp` for older
  apps), pairing, tokens with rights, devices and remote control, events (SSE), daily backup, updates
  with checksum and rollback.
- **Disc reading** without mounting: UDF 2.50, ISO 9660, Blu-ray playlists (MPLS/CLPI), DVD IFO,
  Matroska, MPEG-TS/PS; image subtitles (PGS/VobSub) as pictures for clients without a renderer.
- **Matching** with evidence and status, Wikidata and TMDB (your own key), series and episodes,
  duplicate detection, watch list, profiles.
- **Converter** (`cinevia-umwandler`, optional): audio conversion, DVD to H.264, preview images,
  motion smoothing on macOS.
- **MCP** at `/mcp`: every function of the web interface, plus `diagnose` and `bericht_erstellen` for
  help with operation and bug reports.
- **Getting started over MCP**: tool `zustand`, prompts `cinevia_einfuehrung` and `cinevia_fehlersuche`, help
  resources `cinevia://hilfe/{thema}`; `server.json` for the official MCP Registry.
- **Protocol** `1.0.0` release candidate with OpenAPI 3.1, message codes, rights matrix and the
  conformance test `protokoll-pruefen` (stages A–C).
- **Installation** for Raspberry Pi OS, Debian and Ubuntu (arm64, amd64): `install.sh`, `.deb`,
  Docker image on GHCR.

### Known limits

- Tested on our own hardware (Raspberry Pi with RAID, Apple TV 4K, Mac); other setups are new ground.
  Reports are very welcome.

[Unreleased]: https://github.com/cinevia-app/cinevia/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/cinevia-app/cinevia/releases/tag/v1.0.0
