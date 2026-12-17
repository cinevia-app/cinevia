# Security policy

## Supported versions

Until 1.0, only the latest release gets security fixes. Run `cinevia-server --version` or look at
`software.version` in `GET /api/v1/server`.

## Reporting a vulnerability

Please do **not** open a public issue. Report privately via the repository's private
vulnerability reporting or by e-mail to support@juergenkoller.software. Include the version, the
platform, steps to reproduce and the impact you see. We acknowledge within 7 days, agree on a fix
and a disclosure date with you, and credit you in the CHANGELOG unless you prefer otherwise.

## Security model

The server is meant for a home or office network. What it protects and how:

- **Transport:** TLS by default with a self-signed certificate. There is no CA to vouch for it, so
  clients pin the server's public key (SHA-256 of the SPKI, `schluessel_fingerabdruck`) on first
  contact (trust on first use) and must refuse a different key afterwards. Compare the fingerprint
  shown by the client with the one in the server log when pairing. A certificate from a public CA
  can be configured instead. The self-signed certificate is valid for 825 days. From 30 days before
  expiry the server logs a warning and re-signs it with the same key, at start and twice a day while
  running; new connections get the new certificate without a restart. The key fingerprint that
  clients pinned stays the same, only the certificate fingerprint changes. For a configured
  certificate the server only warns (30 days ahead) and logs an error once it has expired. Running
  with `--ohne-tls` sends tokens in clear text; use it only for
  tests on a trusted machine.
- **Authentication:** bearer tokens (`mh1_...`); only their SHA-256 is stored. Pairing needs a
  six-digit code that only appears in the server log (5 minutes, 5 attempts, at most 8 pending, at most 3 of
  them from one address: a fourth request from that address discards its oldest, so a single device cannot block
  pairing for everyone).
  Per source address the server counts wrong codes and unknown pairing IDs across all pairings
  (10 within 15 minutes) and pairing requests (20 within 15 minutes); above that the address gets
  `429` with `Retry-After` for 15 minutes and the log a warning. Turn pairing off with
  `"pairingOffen": false` once all devices are paired.
- **Token lifetime and rotation:** tokens from pairing have no expiry unless `"tokenLaufzeitTage"`
  is set. `POST /api/v1/ich/erneuern` issues a new token with the same name, rights and device; the
  old one stops working 10 minutes later and cannot be rotated a second time (`409 token_erneuert`).
  Revoking the new token also revokes its predecessors. Revoke tokens with `DELETE /tokens/{id}` or by removing
  the device.
- **Audit log:** pairings, wrong codes and lockouts, tokens created, rotated and revoked, removed
  devices, identity changes, duplicate decisions and exports go to `audit.jsonl` in the data
  directory (mode 0600, append-only; kept for `auditTage` days, default 90, and up to `auditMegabyte`,
  default 50 MB, oldest segment dropped first, so a burst of failed attempts no longer pushes out the
  history) and can be read with `GET /api/v1/audit` (right `verwalten`).
- **Authorisation:** rights per token (`lesen`, `abspielen`, `steuern`, `pflegen`, `umwandeln`,
  `verwalten`, `messen`); no right implies another (protokoll/rechte.md). `messen` allows only
  `GET /metrics`, so the token in a Prometheus configuration cannot read the catalogue.
  A token with `umwandeln` (the converter) may fetch waiting jobs, report progress, and deliver results:
  a conversion result or a preview JPEG (at most 2 MiB and 1920 pixels, checked before it is stored),
  and only for a job that is running and assigned to this very token. Results land only in the source
  of the original, next to it or in `.umwandlungen/`, under a name the server checks (relative, no `..`,
  no existing file). To read originals it also needs `lesen` and `abspielen`; it cannot change the
  catalogue, settings or tokens. Media URLs for players without headers carry an HMAC-signed access parameter bound
  to one file and the issuing token, valid 6 hours and void as soon as the token is revoked.
- **Files:** the server reads only below the configured sources and writes only its data
  directory and, unless `"sidecars": false`, `<file>.mediathek.json` next to media files. Paths
  from requests never reach the file system unchecked (IDs, not paths; inner paths of disc images
  are resolved inside the image). Symbolic links to folders and files inside a source are followed. A target
  inside one of the sources always counts. A target outside all sources (a second disk) counts only if
  `"linksNachAussen"` is on (the default), never if it is the data directory, a system folder (`/etc`, `/proc`,
  `/usr`, ...) or a folder containing one of them, and only if the link is owned by root, by the server's user or
  by the owner of the source folder; loops are not followed. Files are handed out only from a source or from the
  target of a link that the last scan followed; this is checked when a file is looked up and again on the opened
  file descriptor, so a link swapped in after the scan cannot hand out the server's key or token database. Set
  `"linksNachAussen": false` to follow links only into sources, as before 0.3.0. Temporary files
  next to media (`<name>.neu`, `<name>.teil`) are created exclusively and never through a link. Folders added
  at runtime (`POST /quellen`) may not be `/`, a system folder, or contain or lie in the data directory.
  Cleaning up orphaned sidecars moves them to `.verwaist/` inside the
  source and refuses if that folder (or a folder below it) is a symbolic link; converter results refuse a
  linked `.umwandlungen/` the same way. Restoring a backup accepts
  only the file names a backup writes and no symbolic links in it, so a foreign backup cannot place
  files elsewhere in the data directory or pull files from outside. Importing a catalogue export only
  matches its paths against files the scan found; it never opens a path from the export.
- **Untrusted media:** media files, disc images and their subtitle streams are treated as hostile
  input. The readers in the server (UDF, ISO 9660, IFO, MPLS/CLPI, Matroska, MP4, MPEG-TS/PS, and the
  image-subtitle decoders for VobSub/SPU and PGS with their own inflate and PNG encoder) bound every
  length, loop and buffer: a subtitle track holds at most 96 MB in memory, a subtitle image at most
  2^23 pixels, a demuxed packet at most 1 MB (a PGS display set 8 MB), and an extraction run at most the
  size of the subtitle store (512 MB) on disk. Above that the request fails with `500` and a log line
  instead of growing. The readers are fuzzed in CI (`fuzz:lang`, `FuzzTests` and `FuzzLeserTests`; requests, ranges and backup states in
  `FuzzAnfragenTests`).
- **Responses:** every response carries `X-Content-Type-Options: nosniff`; `PATCH /einstellungen`
  rejects unknown fields instead of ignoring them.
- **Outgoing connections:** only for matching with Wikidata (and TMDB with your own key);
  `"abgleich": false` switches them off. Once a day the server reads the release list of its update
  channel (`aktualisierungKanal`; `""` switches it off). No telemetry.
- **Self-update:** the server only reports a newer release; installing it needs a token with
  `verwalten`. Every archive in the release list carries an Ed25519 signature over version, platform,
  SHA-256 and size; the server checks it against two public keys compiled into the binary (the second
  one allows a key change) before it downloads anything, stops the download at the signed size, then checks
  size and SHA-256. Versions are plain ASCII SemVer; note and date from the list are shortened and cleaned
  before they are shown. An extracted archive must not contain links or special files.
  With the systemd installation the server itself still cannot write its programs: a root helper
  (`cinevia-aktualisieren.path`) copies order and archive into a root-only directory, verifies them
  again with the installed binary (copying without following links, so the service user cannot swap in
  a link to a root-only file), and runs the update script from the verified archive, which rolls
  back if the new release does not answer. The release list itself is not signed, so a channel can
  withhold releases but cannot make a server install anything that was not signed. The secret keys are
  kept offline, outside the repository.
- **Channel behind its own certificate:** by default the channel must pass the system's root certificates.
  For a channel with a self-signed certificate or a private CA the operator can trust it by key fingerprint
  (SPKI SHA-256, `aktualisierungKanalFingerabdruck`), by a CA file (`aktualisierungKanalCA`), or by confirming the
  fingerprint shown in the web client (right `verwalten`; the server re-reads the certificate and saves only the
  value that was shown). That trust applies to the channel's host and port only, never to clients, to archives on
  other hosts or to metadata matching, and it does not replace the Ed25519 signature check. A changed key is
  reported as `kanal_zertifikat_gewechselt` with both fingerprints and nothing is fetched; the fingerprint should be
  read on the channel's own machine, not over the network.
- **Without a token:** `GET /server` (name, fingerprints, protocol, load), `GET /gesundheit` (status,
  version, uptime, whether the first scan is done) and the pairing routes. Neither names titles, files,
  devices or paths. Both count against the request limit per connection.
- **Request limit:** catalogue routes allow 20 requests per second per token and per connection
  (burst 60); above that `429` with `Retry-After`. Media, images, events and converter routes are
  exempt, so playback is never throttled.
- **Malformed and hostile requests:** request heads are limited to 80 KB (swift-nio default), JSON bodies to 64 KB
  (preview images 2 MiB, recognised subtitles 4 MiB); above that `400` or `413`, and an oversized body is read and
  discarded, never collected. Conflicting lengths, broken chunking, HTTP/0.9, TLS on a plain port and random bytes get
  `400` without a log line. Wrong tokens get `401` without a log line and without a lockout (a token is 32 random
  bytes; a lockout per address would hit every device behind it). At most 32 connections per address and 512 in
  total; a request that never completes holds its connection until the 300-second idle timeout, which only costs that
  address its own slots. Checked by `FuzzAnfragenTests` (mutated raw requests against a throwaway server, part of
  `fuzz:lang`) and `pruefen/werkzeuge/boese_anfragen.py`.
- **Backups:** a state written by `cinevia-server sichern` (or the daily backup) contains the
  server's TLS key and the token database (hashes only, but enough to impersonate the server towards
  paired clients). Keep it like a key: the server writes it with mode 0600/0700; copy it only to places
  you trust. The catalogue export (`exportieren`, `GET /export`) carries no key and tokens only on request
  (`--mit-tokens`, `?tokens=true`, right `verwalten`); treat such a file like a password.
- **Threats by path (review of 0.3.0, details in `docs/offen.md`):**
  - *Self-update.* Reading the state and installing need `verwalten`; without a token only the version
    number of an available release is visible. A malicious release list (anyone who controls the channel or
    the network path to it) can withhold releases, offer an old one again (only versions newer than the
    running one count), point the download to any `http(s)` address (the server fetches it only after a
    request with `verwalten`, stops at the signed size and discards it if the checksum differs) and show a
    short note. It cannot make the server install anything that was not signed with one of the two keys.
    Space is checked before the download (four times the archive plus 64 MB), downloads time out after 30
    minutes, the list may be 1 MiB.
  - *Findings* (`GET /quellen/{id}/befunde`). Need `verwalten` because they name paths in all sources.
    Read only: nothing is moved, deleted or written. Sidecars are read with a limit of 1 MiB each; their
    content comes from the media folder and is shown as text only.
  - *Setup* (`POST /einrichtung`). Without a token, but only while no token with `verwalten` exists and only
    from the local network (also behind a proxy, `Forwarded`/`X-Forwarded-For` must be local too), counted
    against the lockout per address. Whoever on the local network calls it first gets the administrator
    token: set the server up right after installing it.
  - *Sources at runtime.* Adding and removing need `verwalten`; folders from the configuration stay fixed.
    Whoever can write into a source (a network share, family members) cannot use links to read the server's
    data directory or system folders, cannot redirect the server's temporary files, and cannot place converter
    results elsewhere. Links to other folders are followed only when the link belongs to root, the server's user
    or the owner of the source folder: if everybody writes to the share as that owner (for example Samba with
    `force user`), they can make the server list and hand out any other folder the server's user can read, to
    clients holding a token. Where that matters, set `"linksNachAussen": false`; then a link counts only if its
    target lies inside a source.
- **Not in scope:** exposing the server directly to the internet. Put a VPN (e.g. WireGuard) or a
  reverse proxy with its own authentication in front if you need remote access.
