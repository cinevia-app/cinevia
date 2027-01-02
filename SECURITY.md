# Security policy

## Supported versions

Only the latest release gets security fixes. Run `cinevia-server --version` or look at
`software.version` in `GET /api/v2/server`.

## Reporting a vulnerability

Please do **not** open a public issue. Report privately via the repository's private
vulnerability reporting or by e-mail to support@juergenkoller.software. Include the version, the
platform, steps to reproduce and the impact you see. We acknowledge within 7 days, agree on a fix
and a disclosure date with you, and credit you in the CHANGELOG unless you prefer otherwise.

## Security model

The server is meant for a home or office network. What it protects and how:

- **Transport:** TLS by default with a self-signed certificate. There is no CA to vouch for it, so
  clients pin the server's public key (SHA-256 of the SPKI, `key_fingerprint`) on first
  contact (trust on first use) and must refuse a different key afterwards. Compare the fingerprint
  shown by the client with the one in the server log when pairing. A certificate from a public CA
  can be configured instead. The self-signed certificate is valid for 825 days. From 30 days before
  expiry the server logs a warning and re-signs it with the same key, at start and twice a day while
  running; new connections get the new certificate without a restart. The key fingerprint that
  clients pinned stays the same, only the certificate fingerprint changes. For a configured
  certificate the server only warns (30 days ahead) and logs an error once it has expired. Running
  with `--without-tls` sends tokens in clear text; use it only for
  tests on a trusted machine.
- **Authentication:** bearer tokens (`mh1_...`); only their SHA-256 is stored. Pairing needs a
  six-digit code that only appears in the server log (5 minutes, 5 attempts, at most 8 pending, at most 3 of
  them from one address: a fourth request from that address discards its oldest, so a single device cannot block
  pairing for everyone).
  Per source address the server counts wrong codes and unknown pairing IDs across all pairings
  (10 within 15 minutes) and pairing requests (20 within 15 minutes); above that the address gets
  `429` with `Retry-After` for 15 minutes and the log a warning. Turn pairing off with
  `"pairingOpen": false` once all devices are paired.
- **Token lifetime and rotation:** tokens from pairing have no expiry unless `"tokenRuntimeDays"`
  is set. `POST /api/v2/me/renew` issues a new token with the same name, permissions and device; the
  old one stops working 10 minutes later and cannot be rotated a second time (`409 token_renewed`).
  Revoking the new token also revokes its predecessors. Revoke tokens with `DELETE /tokens/{id}` or by removing
  the device.
- **Audit log:** pairings, wrong codes and lockouts, tokens created, rotated and revoked, removed
  devices, identity changes, duplicate decisions and exports go to `audit.jsonl` in the data
  directory (mode 0600, append-only; kept for `auditDays` days, default 90, and up to `auditMegabyte`,
  default 50 MB, oldest segment dropped first, so a burst of failed attempts no longer pushes out the
  history) and can be read with `GET /api/v2/audit` (permission `manage`).
- **Performance check and playback log:** a check needs `play`, one runs at a time and only while nothing is playing, it
  ends by itself after 45 seconds without a sign of life, and it only reads: random bytes from memory and pieces of
  film files of the sources, never a path from the request. The results and the playback log (which title when, how long,
  stalls and their cause) stay in the data directory, 30 days and 1000 entries at most. A device sees its own ones,
  all of them only with `manage`. Nothing of it leaves the server; through the port for access from outside it is not available.
- **Authorisation:** permissions per token (`read`, `play`, `control`, `maintain`, `convert`,
  `manage`, `measure`); no permission implies another (protocol/permissions.md). `measure` allows only
  `GET /metrics`, so the token in a Prometheus configuration cannot read the catalogue.
  A token with `convert` (the converter) may fetch waiting jobs, report progress, and deliver results:
  a conversion result or a preview JPEG (at most 2 MiB and 1920 pixels, checked before it is stored),
  and only for a job that is running and assigned to this very token. Results land only in the source
  of the original, next to it or in `.conversions/`, under a name the server checks (relative, no `..`,
  no existing file). To read originals it also needs `read` and `play`; it cannot change the
  catalogue, settings or tokens. Media URLs for players without headers carry an HMAC-signed access parameter bound
  to one file and the issuing token, valid 6 hours and void as soon as the token is revoked.
- **Files:** the server reads only below the configured sources and writes only its data
  directory and, unless `"sidecars": false`, `<file>.cinevia.json` next to media files. Paths
  from requests never reach the file system unchecked (IDs, not paths; inner paths of disc images
  are resolved inside the image). Symbolic links to folders and files inside a source are followed. A target
  inside one of the sources always counts. A target outside all sources (a second disk) counts only if
  `"linksAfterOutside"` is on (the default), never if it is the data directory, a system folder (`/etc`, `/proc`,
  `/usr`, ...) or a folder containing one of them, and only if the link is owned by root, by the server's user or
  by the owner of the source folder; loops are not followed. Files are handed out only from a source or from the
  target of a link that the last scan followed; this is checked when a file is looked up and again on the opened
  file descriptor, so a link swapped in after the scan cannot hand out the server's key or token database. Set
  `"linksAfterOutside": false` to follow links only into sources, as before 0.3.0. Temporary files
  next to media (`<name>.new`, `<name>.part`) are created exclusively and never through a link. Folders added
  at runtime (`POST /sources`) may not be `/`, a system folder, or contain or lie in the data directory.
  Cleaning up orphaned sidecars moves them to `.orphaned/` inside the
  source and refuses if that folder (or a folder below it) is a symbolic link; converter results refuse a
  linked `.conversions/` the same way. Restoring a backup accepts
  only the file names a backup writes and no symbolic links in it, so a foreign backup cannot place
  files elsewhere in the data directory or pull files from outside. Importing a catalogue export only
  matches its paths against files the scan found; it never opens a path from the export.
- **Untrusted media:** media files, disc images and their subtitle streams are treated as hostile
  input. The readers in the server (UDF, ISO 9660, IFO, MPLS/CLPI, Matroska, MP4, MPEG-TS/PS, and the
  image-subtitle decoders for VobSub/SPU and PGS with their own inflate and PNG encoder) bound every
  length, loop and buffer: a subtitle track holds at most 96 MB in memory, a subtitle image at most
  2^23 pixels, a demuxed packet at most 1 MB (a PGS display set 8 MB), and an extraction run at most the
  size of the subtitle store (512 MB) on disk. Above that the request fails with `500` and a log line
  instead of growing. The readers are fuzzed in CI (`fuzz:long`, `FuzzTests` and `FuzzReaderTests`; requests, ranges and backup states in
  `FuzzRequestsTests`).
- **Responses:** every response carries `X-Content-Type-Options: nosniff`; `PATCH /settings`
  rejects unknown fields instead of ignoring them.
- **Access from the internet (away port):** off until somebody with `manage` switches it on at home (web interface, `PATCH /away`, in the audit log) or sets `"awayPort"`, and only with
  TLS. Switching off closes the port and every connection through it at once. The setting (`away.json`) is not part of a backup, and if it is damaged the port stays closed. A separate port with a fixed list of
  routes: catalog, playback, own playback positions and lists. Setup, pairing, tokens, sources, settings, update, MCP, web client and
  the v1 API do not exist there (`404`), tested against every operation of the specification. A token counts there only if it was released
  for it, and then with `read` and `play` at most. Without a token, only redeeming an invitation answers.
  - *Invitations* set up exactly one device. The secret (link 256 bits; code 60 bits, valid as long as the link; short code 40 bits for 10 minutes) is never sent; both sides prove
    that they know it, bound to the server's TLS key, so someone in the middle with another key fails. 10 wrong attempts per network
    (IPv6: /64) lock it for 15 minutes, 100 in total void the short codes. Whoever has the link and is first gets in.
  - *Remaining risk of the code:* someone who controls the network path at that moment can record one proof and try all secrets offline. PBKDF2 with 600,000
    rounds makes 40 bits far too slow for the 10 minutes and 60 bits for the 30 days a link can last at most; the link is still the stronger way.
  - *Approval* (`approval`, off by default) covers the case that a link reaches the wrong person: a new device gets `403` for everything until somebody
    with `manage` lets it in.
  - *Inviting from a device* needs the permission `invite`, which only `manage` grants and only a device paired at home can use. It can create
    invitations for one day, at most 5 open, and see and withdraw its own; the guest never sees more than the inviting device's age rating
    allows. Whoever holds the remote control of such a device can invite.
  - *Own devices* (`away_allowed`, off by default, per device) fetch a second token over the pinned connection at home. It has `read` and `play`, and it ends
    with the release, the device, or when the device's token from home is revoked.
  - *Strangers* hold at most 64 connections for 20 seconds each and cannot use up the connections at home. Revoking an access also ends
    a running movie.
  - *Check from outside* (`"awayCheck"`, by default `reach.juergenkoller.software`, `""` switches it off): only on request, the service learns address, port and public key. It connects only to the address that asks
    and keeps no record. Its answer is not trusted: it can at worst claim a wrong result, never open anything.
- **Outgoing connections:** only for matching with Wikidata (and TMDB with your own key);
  `"lookup": false` switches them off. The check from outside only runs on request. Once a day the server reads the release list of its update
  channel (`updateChannel`; `""` switches it off). No telemetry.
- **Self-update:** the server only reports a newer release; installing it needs a token with
  `manage`. Every archive in the release list carries an Ed25519 signature over version, platform,
  SHA-256 and size; the server checks it against two public keys compiled into the binary (the second
  one allows a key change) before it downloads anything, stops the download at the signed size, then checks
  size and SHA-256. Versions are plain ASCII SemVer; note and date from the list are shortened and cleaned
  before they are shown. An extracted archive must not contain links or special files.
  With the systemd installation the server itself still cannot write its programs: a root helper
  (`cinevia-update.path`) copies job and archive into a root-only directory, verifies them
  again with the installed binary (copying without following links, so the service user cannot swap in
  a link to a root-only file), and runs the update script from the verified archive, which rolls
  back if the new release does not answer. The release list itself is not signed, so a channel can
  withhold releases but cannot make a server install anything that was not signed. The secret keys are
  kept offline, outside the repository.
- **Channel behind its own certificate:** by default the channel must pass the system's root certificates.
  For a channel with a self-signed certificate or a private CA the operator can trust it by key fingerprint
  (SPKI SHA-256, `updateChannelFingerprint`), by a CA file (`updateChannelCA`), or by confirming the
  fingerprint shown in the web client (permission `manage`; the server re-reads the certificate and saves only the
  value that was shown). That trust applies to the channel's host and port only, never to clients, to archives on
  other hosts or to metadata matching, and it does not replace the Ed25519 signature check. A changed key is
  reported as `channel_certificate_switched` with both fingerprints and nothing is fetched; the fingerprint should be
  read on the channel's own machine, not over the network.
- **Without a token:** `GET /server` (name, fingerprints, protocol, load), `GET /health` (status,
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
  address its own slots. Checked by `FuzzRequestsTests` (mutated raw requests against a throwaway server, part of
  `fuzz:long`) and `check/tools/bad_requests.py`.
- **Backups:** a state written by `cinevia-server backup` (or the daily backup) contains the
  server's TLS key and the token database (hashes only, but enough to impersonate the server towards
  paired clients). Keep it like a key: the server writes it with mode 0600/0700; copy it only to places
  you trust. The catalogue export (`export`, `GET /export`) carries no key and tokens only on request
  (`--with-tokens`, `?tokens=true`, permission `manage`); treat such a file like a password.
- **Threats by path (review of 0.3.0, details in `docs/offen.md`):**
  - *Self-update.* Reading the state and installing need `manage`; without a token only the version
    number of an available release is visible. A malicious release list (anyone who controls the channel or
    the network path to it) can withhold releases, offer an old one again (only versions newer than the
    running one count), point the download to any `http(s)` address (the server fetches it only after a
    request with `manage`, stops at the signed size and discards it if the checksum differs) and show a
    short note. It cannot make the server install anything that was not signed with one of the two keys.
    Space is checked before the download (four times the archive plus 64 MB), downloads time out after 30
    minutes, the list may be 1 MiB.
  - *Findings* (`GET /sources/{id}/findings`). Need `manage` because they name paths in all sources.
    Read only: nothing is moved, deleted or written. Sidecars are read with a limit of 1 MiB each; their
    content comes from the media folder and is shown as text only.
  - *Setup* (`POST /setup`). Without a token, but only while no token with `manage` exists and only
    from the local network (also behind a proxy, `Forwarded`/`X-Forwarded-For` must be local too), counted
    against the lockout per address. Whoever on the local network calls it first gets the administrator
    token: set the server up right after installing it.
  - *Sources at runtime.* Adding and removing need `manage`; folders from the configuration stay fixed.
    Whoever can write into a source (a network share, family members) cannot use links to read the server's
    data directory or system folders, cannot redirect the server's temporary files, and cannot place converter
    results elsewhere. Links to other folders are followed only when the link belongs to root, the server's user
    or the owner of the source folder: if everybody writes to the share as that owner (for example Samba with
    `force user`), they can make the server list and hand out any other folder the server's user can read, to
    clients holding a token. Where that matters, set `"linksAfterOutside": false`; then a link counts only if its
    target lies inside a source.
- **Not in scope:** forwarding the normal port (`port`) to the internet. For access from outside, forward only the away port above, or use a
  VPN (e.g. WireGuard).
