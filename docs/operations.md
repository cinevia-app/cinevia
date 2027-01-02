# Operations: Installing, Running, Updating (as of November 11, 2026)

Only a Pi and a drive, no command line: chapter "Ten minutes on the Pi". SD card or Pi broken:
chapter "When the Pi breaks: back in ten minutes".

The server is a single static program (Linux aarch64 and x86_64, musl, no
dependencies). It needs a folder for its data (catalog in SQLite, tokens, certificate)
and read access to the films. The converter is a second, optional program that picks up jobs
from the server (on Linux with ffmpeg: convert audio, DVDs to H.264, thumbnails) and runs on
the same or a different computer. Interfaces and options: `docs/server.md`, converter: `docs/converter.md`.

**Upgrading from before 2.0.0:** data folders and configurations from versions before 2.0.0 are migrated
automatically when the server starts; old files are still read. Nothing needs to be done by hand.

Three ways:

| Way | for | Section |
|---|---|---|
| systemd service with `scripts/install-server.sh` | Raspberry Pi OS, Debian, Ubuntu, any distribution with systemd >= 248 | 1 to 4 |
| Docker / Docker Compose | NAS, computers with Docker, without systemd | 5 |
| By hand | for trying it out | 6 |

## Ten minutes on the Pi

For everyone who only has a Raspberry Pi and a drive with films and has never worked on a
command line. Three commands to type, the rest happens in the browser.

**What you need:** a Raspberry Pi 4 or 5 (4 GB or more), its power supply, a microSD card of at least
16 GB, the USB drive with your films, a network cable to the router (Wi-Fi works too, a cable is
more stable) and, for the preparation, another computer (Windows, Mac or Linux) or a phone
for the browser. Plus the archive `cinevia-0.3.0-linux-aarch64.tar.gz`.

**1. Prepare the card (5 minutes).** On the other computer, install and start the *Raspberry Pi Imager* from
raspberrypi.com. Choose your Pi as the device, *Raspberry Pi OS Lite (64-bit)* as the operating system
(under "Raspberry Pi OS (other)"), and the card as the target. When asked about custom settings, choose
"Edit":

- Hostname: `cinevia`
- Username and password: choose freely and write them down
- Wi-Fi only if a cable is not possible
- "Services" tab: enable SSH, with password

Let it write, put the card into the Pi, plug in the network cable and the drive, power on. After about two
minutes the Pi is on the network.

**2. Log in.** On the other computer, open a terminal (Windows: "PowerShell" in the Start menu,
Mac: "Terminal"), copy the archive to the Pi, then log in. Replace `pi` with your username;
answer the question about the key with `yes`, then enter the password (it does not
appear while typing):

```bash
scp cinevia-0.3.0-linux-aarch64.tar.gz pi@cinevia.local:
ssh pi@cinevia.local
```

If you have a keyboard and screen on the Pi, you can also log in there directly and copy the archive from
a USB stick.

**3. Install (2 minutes).** On the Pi, line by line:

```bash
tar xzf cinevia-0.3.0-linux-aarch64.tar.gz
cd cinevia-0.3.0-linux-aarch64
sudo ./install-server.sh
```

The script sets up the server and the converter as services that start every time the Pi boots and
restart after a crash. It mounts attached drives permanently under `/srv/cinevia/<name>`
(if the drive is missing one day, the Pi still boots). At the end it shows the address for the browser.
So that the converter can convert audio for the TV and DVDs, also run:

```bash
sudo apt update && sudo apt install -y ffmpeg
```

Without ffmpeg, everything the TV can play directly still plays; the converter waits and picks up
ffmpeg without a restart as soon as it is there.

**4. Set up in the browser (3 minutes).** On the other computer or the phone, on the same network:

    https://cinevia.local:8443/web/

If the browser cannot find `cinevia.local` (older Windows computers, some Android phones), open the same page with
the numeric address that `install-server.sh` shows below it at the end.

The first time, the browser warns that the connection is not private: the server created its certificate
itself, the connection is encrypted anyway. Choose "Advanced" or "Details" and "Proceed
to cinevia.local". The page then guides you through four steps:

1. **Your access:** keep or change the name, "Create access". This browser may now do everything.
   This works only from your own network and only once.
2. **Folders with films:** the drive is listed with its folders, the top one is checked.
   "Add", and the server ingests. Below, it shows what it is doing right now ("Scan running: reading the
   technical data of the films (12 of 40)"), and at the end "Scan done: 40 titles in the list" (with a few thousand
   films this takes a few minutes; step 4 works before that). If it finds no films, it says so there.
3. **Convert:** the defaults are fine; change them later under "Settings".
4. **Pair devices:** in the app on the TV or phone, choose the server. The
   six-digit code the device asks for appears on this page ("Living room (TV)
   wants to pair. Code 381 204"); enter it on the device. Afterwards it says "Living room (TV) is
   paired". A computer or phone without the app opens the address shown under step 4, requests
   pairing there and enters the code the same way.

"Done, show the films" shows the list. Setup stays reachable in the navigation,
for example for a second drive. If a film does not play in the browser (most browsers cannot play MKV, DTS or
HEVC themselves), the page says so; it plays in the app.

**Measured** (server session 53, `clients/reference-web/test/setup.test.mjs`, in CI): the same path
from the address in the log to the app's first stream, using only the keyboard and what is read aloud,
against a fresh server with three small films. The machine needs about 5 s for this without ingest (ingest
8 s); a person needs about three minutes for step 4 in the browser (certificate, name, folder, typing the code).
So the ten minutes of this chapter go into the card and the installation, not into the setup.

**Afterwards: everything in the browser.** The page `https://cinevia.local:8443/web/` has six sections at the top; for
everyday use these are enough:

- **Another drive or another folder:** plug in the drive, "Setup", step 2 "Search again", check the folder,
  "Add". The server takes it immediately, without a restart. It does not accept the whole Pi, system folders or the folder with
  the server's data ("... cannot be a source"): choose a folder on the drive.
- **New films:** simply copy them to the drive. One minute after the last change the server ingests; what
  is still being copied is added next time ("still being copied"). Immediately: "Sources", choose the source, "Scan
  now".
- **Backup:** runs by itself every night at 03:30 onto the drive (folder `.cinevia-backup`, hidden):
  catalog, access, pairings, progress, settings and the chosen folders (not the films); the last
  seven versions are kept. The time is changed under "Settings", "Daily backup" (empty = off). With this, everything comes
  back if the Pi's card fails (next chapter).
- **While a film is playing** it has priority: ingest and checksums read more slowly, the backup waits
  (at most three hours) (under "Server" it says "Stream: running"). New films then appear a little later. This
  also applies when **other programs** keep the computer busy (for example a checksum over a backup): under high
  load, background work steps back even further and runs at low priority (docs/server.md
  "Stream precedence against other programs' load too"; in the log "Load high ...").
- **Films moved or deleted:** the title stays in the list but cannot be played, because
  next to the missing file there is still its description (`<film>.cinevia.json`) with everything you set for the title.
  If the file comes back to the same place, the title is back. Under "Sources", choose the source,
  **"Show findings"** shows for each missing file whether an identical one is elsewhere and what could be done; this
  changes nothing. **"Preview"** and then **"Clean up"** moves the descriptions to `.orphaned/` on the drive
  (nothing is deleted) and removes the titles from the list; titles with progress or on the watchlist stay.
  If you moved films to another place on purpose and want to add them again later, do not
  clean up: the descriptions carry the match.
- **New server version:** under "Server", section "Update". The server checks every night; "Check
  now" does it immediately. If a version is listed under "Available", **"Install"** installs it: the server checks
  signature and checksum, swaps the programs, restarts and is back after about a minute; catalog,
  access and settings are kept. If the new version does not start, the previous one keeps running ("Status: failed"
  with the reason). Without internet, or as long as there is no published approval, it says "channel not reachable";
  then it works as before with the new archive and `sudo ./update.sh` (section 3).
- **What is the server doing right now?** At the very top under "Server" there is a line with four parts, each with its status and
  next step (server session 45): **Scan** (running for 2 min and which step, or done at 18:12;
  again when something changes on the drive), **Technical data** (12 of 40 files, throttled because a stream is running),
  **Backup** (last, next; or "off" with a pointer to Settings) and **Check** of the backup
  (restorable, checked at 03:30; next after the next backup). Each part links to its
  page (Sources, Settings, Server). During an ingest the line refreshes every 3 seconds; it is read aloud
  when opened and on every change (step, throttle, check result, new backup), not on every
  number. The numbers come from `GET /api/v2/settings` (field `ingest`, permission `manage`); without this permission the
  line shows only what `/api/v2/health` says.
- **Is everything running?** Under "Server" it says "Health: ok". If it says "Restricted", the line gives the reason:

  | Reason | What helps |
  |---|---|
  | Space low in the data folder | Less than 1 GB is free on the Pi's card; the server ingests nothing until there is space again. Free up space or use a bigger card |
  | Space low for the backups | As above, only the daily backup is skipped |
  | restarted after a crash | Shown for one hour. If it happens more often: check the power supply (the Pi needs the original power supply) |
  | a converter is missing ffmpeg | `sudo apt update && sudo apt install -y ffmpeg` (step 3); playback works without it too |

**If something goes wrong**

| What you see | What helps |
|---|---|
| `cinevia.local` is not found (older Windows computers, some Android phones) | Use the numeric address: on the Pi enter `hostname -I`, then `https://<first number>:8443/web/` |
| "only from your own network" when creating access | Open the page on the same network as the Pi, not over the mobile network |
| "Already set up" | Someone has already created access; pair this device with a code |
| The drive is missing from the list | Plug in the drive, run `sudo ./install-server.sh` again (it only changes what is missing), then "Search again" |
| The notice that the desktop mounts a drive under `/media` | The service often may not read there: unplug the drive, run the script again, plug it back in |
| A film does not play on the TV | `sudo apt update && sudo apt install -y ffmpeg` (step 3); the converter then prepares it |
| Is the server running? | `systemctl status cinevia-server` and `journalctl -u cinevia-server -n 50` |

New versions come via "Server", "Update", "Install" (above); without a channel,
`sudo ./update.sh` from the new archive installs them (section 3). Catalog, access and settings are kept.

### Using it without a mouse

The administration in the browser (`/web/`: setup, server, sources, jobs, findings, update) works entirely with the
keyboard and with VoiceOver (server session 43):

| Key | What happens |
|---|---|
| Tab, Shift-Tab | through everything that can be operated, in page order: first "Skip to content", then profile, Unpair, the sections, then the view. Tab skips disabled buttons (for example "Queue" before the preview). A button that is currently working ("Scan now" during an ingest) keeps the focus and is announced as "dimmed" until it is done |
| Enter | follow a link, press a button, submit a form (Space for buttons and checkboxes) |
| Escape | closes what is open, from the inside out: expanded details, a preview before "Queue" or "Clean up" (discards it), the opened source (the focus is then back on its link). In the search field and in select lists, Escape stays with the browser. Confirmations ("... cancel?") and a profile's PIN are browser prompts: Enter confirms, Escape cancels |
| Safari | Tab reaches links only with "Safari, Settings, Advanced, Press Tab to highlight each item on a webpage" (or Option-Tab) |

**Where the focus goes:** after switching sections, to that section's heading (VoiceOver reads it aloud); when
opening a source, to its name; back from a film, to its entry in the list; after creating access
during setup, to "2. Folders with films"; after a preview with hits, to the button that carries it out.
If something disappears together with the focus, the focus jumps to the view's heading instead of the top of the page.

**What is read aloud** (without the focus having to go there): messages ("Saved", errors immediately), the result
of a preview, new pairings during setup with device and code ("381 204"), the announced restart when it
appears, with 10 seconds left and when the server is back (the visible line counts every second, it is not read
aloud every second), ingest and update on every change of state and otherwise at most every
15 seconds. Buttons that appear in every row carry their context in their name ("Retry: job job-12
(convert_video, tit-7)").

To check in the browser console: `referenzWeb.zugaenglichkeit()` reports the view, where the focus is,
how many elements can be operated and which have no name. Tests: `clients/reference-web/test/tastatur.test.mjs`,
the keyboard round in the Safari flow test (`test/safari.js`) and since server session 50 `test/barrierefrei.test.mjs` (axe-core and
a Tab walk-through per view in a real browser against a throwaway server, in CI).

## When the Pi breaks: back in ten minutes

After years, the card in the Pi is the most likely part to give up, sometimes the Pi itself. The films are on the drive and
are not affected. Everything else the server also backs up onto the drive every night at 03:30 (chapter above,
"Backup"): access, paired devices, progress and watchlist, settings, the chosen folders, the
state of the review list and the server's certificate. With this certificate, TVs and phones recognize the new
Pi as their old one: **they stay paired**, nobody has to type a code.

**What you need:** a new microSD card (or a new Pi with a card), the drive and, as the first time, the
archive `cinevia-0.3.0-linux-aarch64.tar.gz` (or a newer version, never one older than the one that last ran).

**1. Prepare the card.** Exactly as in "Ten minutes on the Pi" step 1, with **the same hostname** as before
(`cinevia`): devices look for the server under this name.

**2. Plug in the drive, log in.** Connect the drive and the network cable to the Pi, power on, then, as in step 2, copy the archive
and log in.

**3. Install and restore (2 minutes).** On the Pi, line by line:

```bash
tar xzf cinevia-0.3.0-linux-aarch64.tar.gz
cd cinevia-0.3.0-linux-aarch64
sudo ./install-server.sh --restore
```

The script mounts the drive again, looks for the newest backup on it, checks every file against its
checksum and installs it before the server starts for the first time. It reports "Version ... checksums
OK" and, as always, the address at the end. (Anyone who only types `sudo ./install-server.sh` gets a notice that there is
a backup on the drive, and can simply run the command again with `--restore`.)

**4. Check in the browser.** `https://cinevia.local:8443/web/` as usual; the browser does not warn again, because the
certificate is the old one. There is no setup, your access is valid. Under "Settings" it says
"Restored from the backup of ..." with the date and time of the version. TVs and phones keep playing
immediately, with progress and watchlist.

Whatever was added between the last backup (03:30) and the failure is missing: progress from last night, a
device you paired only afterwards (pair this one again once). The server finds new films on the drive
by itself when it ingests.

**If something goes wrong**

| What you see | What helps |
|---|---|
| "No backup found" | Is the drive plugged in? The script looks under `/srv/cinevia/<drive name>/.cinevia-backup` (and the backup folder names of older versions). If the backup is somewhere else (USB stick, another folder): `sudo ./install-server.sh --backup /path/to/folder` |
| "comes from a newer version" | The archive is older than the server that created the backup: use the archive of the newer version |
| "Checksum ... does not match" | This version is damaged, nothing was installed. Use the previous one: `ls /srv/cinevia/*/.cinevia-backup/`, then `sudo ./install-server.sh --backup /srv/cinevia/<name>/.cinevia-backup/sicherung-<time>` |
| Devices ask for a new code | Different hostname than before, or the version is from before the pairing. Reset the hostname (`sudo raspi-config`, "System Options", "Hostname") or pair the device again |
| "Backup ... skipped: folder missing" in the log | The drive was not mounted at that time; the server then deliberately does not create the backup on the card. Check the drive (`ls /srv/cinevia/`) |

**The drive can fail too.** A backup on the drive itself does not help against the drive failing. If you
have the films duplicated on a second drive, also copy the `.cinevia-backup` folder there now and then.

**Bringing older installations up to date** (0.2.0, or 0.3.0 before setup in the browser): nothing by hand.
Swap the program (chapter 3), restart; the server upgrades catalog and access at startup. Access, paired
devices, progress, watchlist, settings, sources and keys are kept, and an old backup can be installed with
today's `restore`. If there is an access with `manage` (the token from the instructions, `token
create ... manage`, or a device that paired first under 0.2.0), the server counts as set up.
If the installation had only the converter's token from `install-server.sh` and paired devices, the browser shows
setup once: it grants the first access with `manage`, the devices stay paired. Checked against the
servers of that time: `scripts/check-old-data.sh` (check point S70, CI `test:old-data`).

**Older installations** (before server session 38) back up only if a time is set under "Settings", and
then to `/var/lib/cinevia/sicherungen` on the card (old folder name). Switch to the drive once (`<name>` as under
`/srv/cinevia/`):

```bash
sudo install -d -m 700 -o cinevia -g cinevia /srv/cinevia/<name>/.cinevia-backup
sudo nano /etc/cinevia/configuration.json   # add the line: "backupFolder": "/srv/cinevia/<name>/.cinevia-backup",
sudo systemctl restart cinevia-server
```

Then, under "Settings", "Daily backup", enter a time if none is set yet.

## 1. Installing (systemd)

Requirements: Linux with systemd 248 or later (Raspberry Pi OS and Debian 12 or later, Ubuntu 22.04 or later),
64-bit (aarch64 or x86_64; a Pi 3, 4 or 5 with a 64-bit system), `useradd` and `runuser`
(util-linux, available everywhere). For the converter, additionally `ffmpeg` and `curl`.

The binaries come from `dist/` (built with `scripts/build-linux.sh` on a Mac) or from a
release archive that contains the same files and the scripts. Each binary has a
`.sha256` next to it; the scripts verify it before they touch anything.

```bash
# without arguments: server and converter, attached drives to /srv/cinevia, sources in the browser
sudo scripts/install-server.sh

# server with two fixed sources, default port 8443
sudo scripts/install-server.sh --source /mnt/raid/films --source /mnt/raid/archive

# see beforehand what would happen (also without root)
scripts/install-server.sh --dry-run --source /mnt/raid/films
```

The script

- verifies the checksums of the server and the browser client (`web.sha256`),
- creates the system user `cinevia` (no login, home `/var/lib/cinevia`),
- installs: `/usr/local/bin/cinevia-server`, `/usr/local/share/cinevia/web/` (browser client
  under `/web/`), `/usr/local/share/cinevia/operations.md` (this file),
- writes `/etc/cinevia/configuration.json` with sources, port and `webFolder`, but only if
  the file does not exist yet (mode 0640, root:cinevia),
- creates `/var/lib/cinevia` (0750, cinevia) for catalog, tokens, certificate,
- mounts attached, unmounted drives (8 GB or more, not the system drive, ext4, btrfs, xfs,
  exFAT, FAT, NTFS) under `/srv/cinevia/<name>`, with a line in `/etc/fstab` (UUID, `nofail`;
  FAT, exFAT and NTFS are owned by the user `cinevia`); `--without-disks` skips this,
- installs `/etc/systemd/system/cinevia-server.service` (write access under `/srv`, `/mnt`,
  `/media`, `/run/media`, as far as file permissions allow) and, for `--source` in other places,
  a drop-in `cinevia-server.service.d/sources.conf` (the server puts a
  `<file>.cinevia.json` next to every file, can be switched off with `"sidecars": false`),
- sets up the converter as well if its binary is present (section 4; `--without-converter` leaves it out),
- starts the services and shows the address for setup in the browser.

Options: `--port N`, `--from DIR` (folder with the binaries), `--arch aarch64|x86_64`,
`--without-converter`, `--without-disks`, `--without-start`, `--dry-run`, `--root DIR` (put everything under DIR, without user and systemctl; this is how
`scripts/check-operations.sh` checks the scripts without root; `scripts/check-first-install.sh` additionally
runs through the installation without arguments with one drive and the setup over HTTP).

**Afterwards:** open `https://<computer>.local:8443/web/` in the browser and set up (chapter "Ten
minutes on the Pi", interface: docs/server.md "Setup"). Without a browser, create a token for yourself
(the secret appears only once):

```bash
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia \
    --name me --permissions read,play,control,maintain,manage
```

Or pair a device (section "Pairing a device" below). The first pairing, as long as there is no token with
`manage`, also gets `manage` (the converter's token does not count).

#### Pairing a device

The device sends `POST /api/v2/pairing`, the server keeps a six-digit code ready for five minutes (in memory
only). Where the code appears, with the device's name and a four-character identifier:

1. **Browser:** `/web/#/pairing` (target of the app's "Open server page" button), with an "Approve" button; every
   other page shows a notice at the top. Only with `manage`. A browser without access gets one with
   `sudo cinevia-server web-link`: link `https://<address>:8443/web/#/anmelden/<token>`, valid for 15 minutes; the page
   exchanges it for its own token and revokes the link's token.
2. **Command line on the server:** `sudo cinevia-server pairing show` (`--wait`: wait up to 5 minutes for a device),
   `sudo cinevia-server pairing confirm <code>` approves. Both query the running service with the key
   from `/var/lib/cinevia/place.key` (0600, new at every start, valid only from the same computer without a proxy and only
   for pairings and the one-time link); hence `sudo`. Fallback without a running command: `journalctl -u cinevia-server
   -n 50 | grep -i pairing`.
3. **MCP:** `pending_pairings` (permission `manage`), off by default: `"mcpPairing": true` in the configuration file and
   a restart. Every read is recorded in the audit log.

**Approve** (browser, `pairing confirm`, `POST /api/v2/pairing/{id}/approve`): an app that queries the state of its
pairing (extension `pairing_approval`) then gets the code itself and pairs without typing; older
apps keep asking for the code. If the device shows an identifier, compare it first. `diagnose` lists waiting
pairings without the code.

### Raspberry Pi

Raspberry Pi OS (64-bit, Bookworm or newer) is a Debian; the same applies. Notes from the
measurement run (`docs/spike-6-pi.md`): on the Pi the server needs 13 MB after startup and under 40 MB
with three parallel streams that together fill the gigabit network; HLS (browser, devices without
MKV playback) costs about 100 MB per concurrently playing client, and the memory is returned only
gradually afterwards (docs/server.md "Operation under load"), so on a Pi with 1 GB at most two
to three HLS clients. Mount films on USB or network drives before the service starts
(`/etc/fstab` with `nofail`; the unit waits for `remote-fs.target`). The server does not watch folders on network drives (NFS, SMB)
via inotify; it re-reads them on a schedule (`ingestAllSeconds`).

### Debian and Ubuntu

As above. Firewall: `sudo ufw allow 8443/tcp` and for Bonjour `sudo ufw allow 5353/udp`. The
server announces itself via mDNS (`_cinevia._tcp`) and runs alongside Avahi.
## 2. Operation

```bash
systemctl status cinevia-server
journalctl -u cinevia-server -f              # log; levels with -p warning, -p err
journalctl -u cinevia-server -b -o cat       # without timestamps, since boot
sudo systemctl restart cinevia-server
sudo systemctl edit cinevia-server           # your own drop-in (survives updates)
systemd-analyze security cinevia-server      # inspect the hardening
```

Under systemd the server writes without its own timestamp and with a level prefix (`<4>` = warning); journald
takes over both. The log level is set in `configuration.json` (`"logLevel": "debug"`).

**Configuration** lives in `/etc/cinevia/configuration.json`; all fields are listed in `docs/server.md` (Start).
Unknown fields are an error, so that typos get noticed. After a change:
`sudo systemctl restart cinevia-server`. When a source is added, also extend the line
`ReadWritePaths="-/path"` in `cinevia-server.service.d/sources.conf` and run
`sudo systemctl daemon-reload`.

**Administration in the browser** (server session 25): `https://<server>:8443/web/` is the reference client from
`webFolder`. After pairing (or with a token from `cinevia-server token create`) the top bar offers the
sections Titles, Jobs, Settings, Sources and Server:

| Page | shows and can do | Permission |
|---|---|---|
| Jobs | Overview (status, running since, next one done, next start and what it is waiting for, night window, daily limit, space, for each converter what it can do and what it lacks, e.g. `missing: tesseract`), list by kind and status with `after`; enqueue DVDs first as a preview (`probe`), then with a confirmation; Retry on `error`/`canceled`, Cancel on `waiting`/`running`. `recognize_subtitles` (server session 47) with track and language, progress ("Image 12 of 910"), result as a track from 10001 and, if no converter picks it up or it fails, the next step (`missing: tesseract`: install it, then Retry) | `read`; enqueue, retry, cancel need `maintain` |
| Titles | Variants with technical details; "Recognise image subtitles as text" below the variants: pick an image subtitle track (PGS, VobSub) of a file, empty language = that of the track, create with a confirmation; not for disc images | form only with `manage`; creating needs `maintain` |
| Settings | Night window, order, concurrent, per day, daily backup, with the origin of each field; empty = off; only changed fields are sent via `PATCH`; discard values set through the API (`reset`) | `manage` |
| Sources | Sources with file count and reachability, for each source the orphaned sidecars (titles, what they are attached to); cleanup first as a preview, then with a confirmation; "Scan now" (whole source or one folder, the status of the scan job updates live); files as on the disk with titles and sidecar, filterable (without sidecar, orphaned, video, disc images) | `read`; cleanup and ingest need `maintain`; files need `manage` |
| Server | Name, software, protocol, extensions, health, uptime, load (a hint when load exceeds the core count) | none |

**Image subtitles in the browser** (server session 29): during playback, PGS and VobSub tracks that HLS does not
carry appear as "images from the server" in the subtitle menu; without a choice the client shows the forced track of
the audio language. For disc images and M2TS the server reads the tracks from the whole title the first time (on the
Pi, a few minutes for 30 GB); the line below the video then shows the progress, and the client asks again on its own.
At most two image fetches at a time per playback.

If the token lacks a permission, the page says which one (`403` with `permission_needed`). Texts from the server
arrive per `*_code` in German or English (the browser's language). For administration a dedicated token is enough,
e.g. `--permissions read,maintain,manage`; it is kept in the browser's `localStorage`.

**Load:** `GET /api/v2/server` reports in `load` the loadavg, iowait (percent since the previous query) and
the duration of the last catalog query. A client firing in a loop gets `429` from 20 requests per second on
(log line starting with `Request limit: tok-...`, audit `request_limit`); then check the
token in the app or block it with `cinevia-server token revoke`. Large copies into a source (rsync, tar) are read by
the server only after 60 s of quiet, and it skips files that are still growing.

**Monitoring:** `GET /api/v2/health` needs no token and answers `200` with `status`,
`version`, `runtime_seconds` and `catalog_ready` (first ingest since the start is done; until then the catalog from
the last run applies, so the server is already usable). For uptime checkers (Uptime Kuma, Gatus): an HTTP check on
this address, ignore TLS errors (self-signed). On the machine itself, `cinevia-server health` asks (default
`https://127.0.0.1:8443`, `--port`, `--without-tls`; exit 0 or 1, without certificate verification), e.g. in a script
or as a Docker health check (section 5).

`GET /api/v2/metrics` returns the Prometheus text format and needs a token with the permission `measure` (only
that; this way the scraper cannot read the catalog):

```bash
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name Prometheus --permissions measure \
    | sed -n 2p | sudo tee /etc/prometheus/cinevia.token >/dev/null
sudo chown prometheus /etc/prometheus/cinevia.token && sudo chmod 0400 /etc/prometheus/cinevia.token
```

```yaml
# /etc/prometheus/prometheus.yml (excerpt), Prometheus on the same machine
scrape_configs:
  - job_name: cinevia
    scheme: https
    metrics_path: /api/v2/metrics
    scrape_interval: 30s
    authorization:
      credentials_file: /etc/prometheus/cinevia.token
    tls_config:
      insecure_skip_verify: true   # self-signed; over the network a proper certificate is better
    static_configs:
      - targets: ["127.0.0.1:8443"]
```

If Prometheus runs in a container (as on the Pi, Prometheus 2.41 in the Docker network), `127.0.0.1` is the
container itself: then use the machine's LAN address as the target (the server binds to all
addresses) or `host.docker.internal` with `extra_hosts: ["host.docker.internal:host-gateway"]` in
Prometheus's Compose service, and mount the token file as well. `credentials_file` exists since
Prometheus 2.26.

| Metric | Type | Meaning |
|---|---|---|
| `cinevia_requests_total{route,method,status}` | counter | answered requests; `route` is the path template (`/titles/{title_id}`), plus `/mcp`, `/web`, `upfront` (OPTIONS) and `unknown` |
| `cinevia_sent_bytes_total` | counter | bytes in response bodies (streams per block, including aborted ones) |
| `cinevia_streams_running` | gauge | files currently being delivered (stream, title stream, disc image content) |
| `cinevia_request_limit_refused_total` | counter | `429` from the request limit |
| `cinevia_jobs{kind,status}` | gauge | jobs per kind and status (every known combination, including 0) |
| `cinevia_jobs_reassigned_total{reason}` | counter | Jobs just handed out that are immediately `waiting` again: `not_confirmed` (a converter with `confirm_receipt` did not report back within 5 s), `connection_closed` (connection already closed when handing out); server session 52 |
| `cinevia_catalog_title`, `cinevia_catalog_files{state="present"\|"missing"}` | gauge | catalog; `missing` = only the sidecar is still there |
| `cinevia_catalog_title_not_available{reason}` | gauge | `disc_image_missing`, `being_copied`, `source_unreachable` |
| `cinevia_load_loadavg{minutes}`, `cinevia_load_iowait_percent` | gauge | like `load` in `GET /server` (iowait Linux only) |
| `cinevia_catalog_query_seconds` | gauge | duration of the last catalog query |
| `cinevia_memory_rss_bytes` | gauge | memory of the server |
| `cinevia_memory_rss_peak_bytes` | gauge | Linux: highest RSS since the start (`VmHWM`) |
| `cinevia_memory_anonymous_bytes`, `cinevia_memory_lazyfree_bytes` | gauge | Linux: anonymous pages; of those, released with `MADV_FREE` but still in RSS (the kernel reclaims them when needed) |
| `cinevia_memory_heap_bytes` | gauge | macOS: live bytes in the allocator |
| `cinevia_memory_sqlite_bytes` | gauge | SQLite (only where the library counts it, so not with the macOS SQLite) |
| `cinevia_memory_cache_items{memory}`, `_bytes`, `_limit_items`, `_limit_bytes`, `_idle_seconds` | gauge | per cache (`title`, `subtitle_tracks`, `subtitle_images`, `hls_index`, `hls_segments` (running segment requests), `disc_images`, `title_streams` (title streams; the label value is still German); docs/server.md "Caches"): items, estimated bytes, limits, seconds since the last fetch (absent when empty) |
| `cinevia_memory_store_bytes{store="subtitles"}`, `cinevia_memory_store_limit_bytes` | gauge | subtitle store on disk (limit 512 MB) |
| `cinevia_runtime_seconds`, `cinevia_catalog_ready`, `cinevia_info{version}` | gauge | like `/health` |
| `cinevia_ingest_runs_total`, `cinevia_ingest_seconds_total`, `cinevia_ingest_tech_files_total` | counter | finished ingest runs (start, watcher, schedule, scan), their total duration, files with technical details read |
| `cinevia_ingest_last_run_seconds`, `_last_run_tech_files`, `_last_run_throttled_files` | gauge | last finished run (absent before the first); throttled = during a stream |
| `cinevia_ingest_running_seconds` | gauge | how long the current ingest has been running, 0 without a run |
| `cinevia_background_read_bytes_total{kind}`, `cinevia_background_reads_total{kind}` | counter | background reads per `kind` (`tech`, `header_checksum`, `checksum`, `integrity`); docs/server.md "Gentle ingest" |
| `cinevia_write_bytes_total{target}`, `cinevia_write_flows_total{target}` | counter | what the server writes persistently, per target: `catalog`, `access`, `lookup` (database pages into the WAL), `audit`, `snapshot` (small files in the data directory), `store` (images, subtitles), `log`, `backup`, `source` (the disk with the movies, not the card); section "What the Pi writes" |
| `cinevia_write_process_bytes_total` | counter | Linux only: what the kernel handed to block devices on behalf of the server (`/proc/self/io`, all file systems) |
| `cinevia_write_progress_reported_total`, `_runs_total`, `_pending` | counter, gauge | reported playback positions, write runs (batched) and what is still pending |
| `cinevia_audit_items`, `cinevia_audit_bytes`, `cinevia_audit_sections`, `cinevia_audit_limit_bytes`, `cinevia_audit_limit_days` | gauge | audit log on disk and its limits |
| `cinevia_background_waited_seconds_total` | counter | how long background reading has given way to a stream |
| `cinevia_background_waited_last_seconds_total`, `_waited_warmup_seconds_total` | counter | parts of that: because of foreign load (load pressure) or because an HLS stream was starting up (server session 46) |
| `cinevia_background_reads_last_total` | counter | background reads that ran throttled under foreign load |
| `cinevia_background_threads`, `cinevia_background_priority_lowered{kind="cpu"\|"io"}` | gauge | threads for background reading and whether their priority is lowered (nice 10, I/O best effort 7; 0 if the system does not allow it) |
| `cinevia_load_high` | gauge | 1 while foreign load is throttling the background (load pressure, docs/server.md); plus `_high_seconds_total` and `_high_change_total` (counters) |
| `cinevia_load_foreign_cpu_percent`, `_own_cpu_percent`, `_foreign_iowait_percent`, `_own_io_fraction_percent` | gauge | what load pressure looks at: CPU and iowait of other programs (smoothed) against the server's own share |
| `cinevia_hls_warmup_total`, `_warmup_measured_total`, `_warmup_slow_total` | counter | warm-ups started per stream (file, playlist, angle, viewer), measured ones, and those over 2 s (then also a log line `HLS-Anlauf ... langsam`, log text still German) |
| `cinevia_hls_warmup_ms`, `_ms_sum`, `_ms_at_most`, `_running` | gauge | last warm-up until the first video and audio segment (index included), sum, highest, currently running |
| `cinevia_hls_precedence_waited_seconds_total` | counter | how long segments of running streams have given way to a stream that is starting up (at most 2 s per segment) |

Memory thresholds (Pi with 1 GB, goal permanently below 256 MB): `cinevia_memory_rss_bytes -
cinevia_memory_lazyfree_bytes > 256e6` for 15 minutes (what remains after subtracting reclaimable pages; HLS
segments briefly raise RSS by 60 to 100 MB per client, that is not an alarm),
`cinevia_memory_rss_peak_bytes > 600e6` (a peak that makes a 1 GB Pi tight), and
`cinevia_memory_cache_items{memory!="title"} > 0 and
cinevia_memory_cache_idle_seconds > 600` (a cache that does not empty after being idle; should never fire).
`cinevia_memory_store_bytes` near the limit is normal, the store cleans up after itself.

Example rules: `up{job="cinevia"} == 0` (server gone), `increase(cinevia_request_limit_refused_total[10m]) > 0`
(a client firing in a loop), `cinevia_catalog_title_not_available{reason="source_unreachable"} > 0`
(disk not mounted), `cinevia_jobs{status="error"} > 0`. Both paths count toward the request limit
(20 per second); one scrape every 15 to 60 s is far below that. The counters start at 0 on every start.

### What the Pi writes

An SD card tolerates unlimited reads but only limited writes. The server therefore writes to the card (the
data directory `/var/lib/cinevia` and the log) only when something changes, and batches what would come often
(server session 42). The movies, their sidecars, the converter's results and, after `install-server.sh`, also the
daily backup live on the disk.

| What | Where | When | Limit |
|---|---|---|---|
| Catalog, playback positions, jobs | `catalog.sqlite` (with `-wal`) | Ingest only on changes in the sources (a run that finds nothing writes nothing); playback positions batched every 60 s per viewer (`progressSaveSeconds`), immediately on "watched"; jobs when they change (a converter reports every 5 s while it is computing) | grows with the catalog, about 5 KB per file |
| Tokens, devices | `access.sqlite` | Pairing, revocation, connecting a device; "last used" at most once per hour and token | a few tens of KB |
| Responses from Wikidata and TMDB | `lookup.sqlite`, `images/` | once per new title, posters on first fetch | about 30 KB per title and one or two images |
| Audit log | `audit.jsonl`, `audit-<time>-<lines>.jsonl` | one line per event (pairing, token, match, backup, settings); append-only | `auditDays` (90) and `auditMegabyte` (50): the oldest section is dropped as a whole |
| Update state, settings, crash marker | `update/snapshot.json`, `settings.json`, `away.json`, `running` | once per night (checking the channel), on changes, at start | each below 1 KB |
| Image subtitles from the stream | `subtitles/` | on the first fetch of a track (PGS, VobSub) | 512 MB, oldest removed first |
| Log | journald | a few lines per hour in operation; more only on warnings | `journald.conf` (`SystemMaxUse`) |
| Backup | `/srv/cinevia/<disk>/.cinevia-backup` (without a disk, `backups/` on the card) | once a day, if `backup_daily` is set | `backupKeep` snapshots (7) |

HLS segments and repackaged streams do not go to the card (they are created in memory); the server keeps
no access log.

**Measured** (`scripts/write-load.py`, release build on macOS, catalog with 123 files and 40 titles, each phase 11 minutes with one scheduled ingest, one token querying every 5 s), in KiB per hour, what
the server itself hands to the files:

| | Idle | Playback (one viewer, position reported every 10 s) | the same with `progressSaveSeconds: 0` (as up to 1f8de26) |
|---|---|---|---|
| `catalog.sqlite` (pages into the WAL) | 0 | 589 (147 pages, 49 write runs for 360 reports) | 4320 (1080 pages, 360 write runs) |
| `access.sqlite`, audit, state files, store, log | 0 | 0 | 0 |
| **Card in total** | **0** | **589** (0.6 MB) | **4320** (4.2 MB) |

So an evening with three hours of film writes just under 2 MB instead of 13 MB, and a day without viewers writes
nothing except what changes (one line in the audit log per event, `snapshot.json` once per night, one page in
`access.sqlite` per hour and token in use). A first run with a single file and the pre-ingest state, without writing,
gave 96 KiB per hour when idle (the ingest every 10 minutes) and 0.7 KiB of log.

Before (up to 1f8de26) there was more: every scheduled ingest (every 10 minutes) rewrote every row of the
file table, even without a change, measured at 40 KiB per run for 123 files, and for 683 files (the Pi in the house)
about 230 KiB per run and 1.4 MB per hour; and every token in use (a connected converter queries constantly)
wrote "last used" once a minute (observed on the Pi with `stat`: `access.sqlite-wal` every 60 s,
`catalog.sqlite-wal` every 600 s). SQLite writes every changed page once more into the database at the later
checkpoint; so the card sees at most twice these numbers. SQLite runs the checkpoint by itself after about 1000
written pages; in addition the server checkpoints the WAL of the three databases once per hour (only what has
changed), so that no `-wal` file grows without bound (up to server session 69, `access.sqlite-wal` did:
10.7 MB after two weeks on the Pi; the file keeps its size but is rewritten from the start).

**Checking on your own Pi** (token with `measure`): read `GET /api/v2/metrics` twice some time apart and compare
the counters `cinevia_write_bytes_total{target=...}` (`catalog`, `access`, `lookup`, `audit`, `snapshot`, `store`,
`log` land on the card, `backup` only without a disk, `source` never). `cinevia_write_process_bytes_total`
is the kernel's total for the server across all file systems, including the disk.
`cinevia_write_progress_reported_total` against `_runs_total` shows the batching.

**If you want to spare the card further:** keep the log in memory (`Storage=volatile` in
`/etc/systemd/journald.conf`, then it is gone after a reboot) or limit it (`SystemMaxUse=50M`);
set `progressSaveSeconds` higher (up to 3600; a power outage then costs that much playback position, never a
"watched"); put the data directory on the disk (`--data`, then the start depends on the disk).

**Moving files within the server:** disc images and videos may be moved within a source,
renamed, or placed into another source of the same server (also onto another disk:
copy, then delete at the old location). The ingest recognizes the file by size and header checksum (SHA-256
over the first and last MiB) and carries title, progress, watchlist and converted variants along;
the sidecar comes along to the new location (if one is already there, the old one goes to `.orphaned/`). Log
line ending in `umgezogen (...)` (log text still German), audit `file_moved`. For files from before the
header-checksum era (server session 21), size and file name apply the first time; the header checksums are
computed by the first ingest after the update (2 MiB per file). Hard links stay one title. Moving to
another server: section 10, "Moving one source to a second server".

**Disk not mounted, folder empty or not readable:** if a source that had files is suddenly completely empty, or a disk in it is
no longer mounted, or the server may not read a folder, the titles stay with progress and watchlist and are `available: false`
with `available_reason: source_unreachable`. The log names the folder, `GET /api/v2/sources` lists it under `kept_folders`, and the
web interface shows it at the source. As soon as the files are back and the server has scanned, everything is as before. If you
really deleted everything, confirm it at the source ("The files were really deleted") or with
`POST /api/v2/sources/<id>/cleanup?kept=1` (`&probe=1` only counts); removing the source works as well. Single deleted files in a
source that still has others leave the catalog as always. A missing disk of a pool (mergerfs and similar) cannot be told from
deleted files: the pool only shows fewer of them.

**Moved disc images (orphaned sidecars):** if you rearrange disc images and leave the sidecar behind
(`<file>.cinevia.json`, older ones `<file>.mediathek.json`), you still see the titles, but `available: false` with
`available_reason: disc_image_missing`; progress and watchlist remain. Inspect and clean up:

```bash
T=mh1_...   # token with maintain
curl -sk -H "Authorization: Bearer $T" https://localhost:48443/api/v2/sources/qu-mediathek \
  | jq '.orphaned_sidecars[] | {path, title: [.title[] | .title], attached: [.title[].attached]}'
curl -sk -X POST -H "Authorization: Bearer $T" "https://localhost:48443/api/v2/sources/qu-mediathek/cleanup?probe=1" | jq .message
curl -sk -X POST -H "Authorization: Bearer $T" "https://localhost:48443/api/v2/sources/qu-mediathek/cleanup" | jq '{message, remains}'
```

Cleanup moves the sidecars to `<source>/.orphaned/<path>` (nothing is deleted) and removes the
titles from the catalog; titles with progress or on a watchlist stay, together with their sidecar.
If a disc image comes back later (same path, or same name and same size), the server fetches
the sidecar back from there during ingest. You can empty `.orphaned/` by hand once you are sure
the disc images will not come back.

**Hardening of the unit:** a dedicated user without capabilities, `ProtectSystem=strict` (only
`/var/lib/cinevia` and the sources writable), `ProtectHome=read-only`, `PrivateTmp`,
`PrivateDevices`, `NoNewPrivileges`, `MemoryDenyWriteExecute`, system calls limited to
`@system-service` without `@privileged`, but with `@chown` (own group only: sidecars get the group of the
media file), address families IPv4/IPv6/Unix/Netlink. Ports below 1024 work
only with `AmbientCapabilities=CAP_NET_BIND_SERVICE` and `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`
in the drop-in. If movies live under `/home`, the sidecar files need
`ReadWritePaths=` (the drop-in sets it) - `ProtectHome=read-only` allows reading anyway.

**Backup:** `/var/lib/cinevia` (`catalog.sqlite`, `access.sqlite` with the tokens, `lookup.sqlite`, each
with its `-wal`, plus `tls/certificate.pem` and `tls/key.pem`) and `/etc/cinevia`. With a new certificate the key ID changes; pinned
clients then have to pair again. Easiest while running: `cinevia-server backup` or the
daily backup (`backup_daily`, section 10). For another machine or other paths:
`cinevia-server export` (section 10).

**TLS:** Without configuration the server creates a self-signed certificate; clients pin the
key (`key_fingerprint` in `GET /api/v2/server`). With your own certificate
(e.g. Let's Encrypt): `"certificate"` and `"key"` (PEM) in the configuration, readable by
the user `cinevia`.

### Forced subtitles (recognized overlays)

At night the converter recognizes image subtitles as text (`*.ocr.vtt` next to the movie). Some Blu-rays have, as the
first German or English image track, only the overlays (signs, foreign-language passages; one to sixty images in the
whole film). Since server session 71 the server detects this when storing the result: fewer than **4 items per two
minutes of runtime** means forced; the file is then named `Film (2013).de.forced.ocr.vtt`, the track appears in the
clients as "German (forced)", and the next night the second German image track gets its turn (usually the full one).
In the journal:

```
Subtitles recognized for job-812 (dat-1503) from Pi: 1210 bytes to /mnt/.../Film (2013).de.forced.ocr.vtt (forced: 7 items in 97 min)
```

Without a known runtime the server marks nothing. It creates at most one additional track per language and film;
if the second one is forced too, that is where it stays.

Files recognized before this rule are renamed by a separate command (no silent renaming at start).
Without `--run` it only shows the list and runs alongside the service; to execute it, stop the service briefly (not
between 01:00 and 04:30, when recognition and backup run):

```bash
sudo -u cinevia /usr/local/bin/cinevia-server subtitles follow-up --data /var/lib/cinevia        # list; --all also shows the unchanged ones
# rename   job-201  64 entries in 90 min, 1.43 per 2 min  /mnt/.../Only God Forgives (2013).de.ocr.vtt -> Only God Forgives (2013).de.forced.ocr.vtt
# rename: 7, unchanged: 312, file missing: 0, not readable: 0 (jobs without result: 319)
sudo systemctl stop cinevia-server
sudo -u cinevia /usr/local/bin/cinevia-server subtitles follow-up --data /var/lib/cinevia --run
sudo systemctl start cinevia-server
```

The command only takes finished `recognize_subtitles` jobs without `result` (that is, those from before the rule),
counts the items in the file, never renames over an existing file (owner and permissions stay, it is the same file)
and records `result` and the new name on the job; a second run finds nothing more. To go back, use `mv` to the
old name (with the service stopped); the jobs then keep `forced: true`, and the second track still comes.

## 3. Updating

```bash
sudo scripts/update.sh                       # from dist/ or the unpacked release
sudo scripts/update.sh --from /tmp/new       # another folder
sudo scripts/update.sh --url https://.../0.3.0 --only server --sha256 <hex from CHANGELOG/release>
sudo scripts/update.sh --rollback            # put the previous version back
```

Per program: checksum (from the `.sha256` next to it or, safer for a download, explicitly
with `--sha256`), trial start with `--version`, the running version becomes `<program>.previous` (its unit `<unit>.previous`), the new one
is moved atomically into place, the unit is renewed, the service restarted. For the server the
script waits until `GET /api/v2/server` reports the new version. A server that is still starting (a database conversion,
the first ingest) gets time as long as its process lives, at most 15 minutes; if it ends, keeps restarting or does not
answer correctly within 30 s after its start, the script puts the old one back and aborts. The browser client is renewed as well if `web/` and `web.sha256` are included.
Configuration, catalog and tokens remain; schema changes to the catalog are made by the server itself at start
(new tables, a one-time re-read, noted in the log and in the CHANGELOG).

### Hands-off updating

Once a day between 3 and 5 a.m. (local time) the server checks its update channel: an
approval list under `updateChannel` (configuration.json; default `approvals.json` on the latest
release on GitHub, `https://github.com/cinevia-app/cinevia/releases/latest/download/approvals.json`,
`""` switches it off). If a newer version with an archive
for this machine is listed there, it reports it: `update_available` in `GET /server` and `GET /health`,
event `update.changed`, in the browser under "Server", section "Update", and via MCP
`check_update`. **It is installed only on request** (permission `manage`): button in the browser,
`POST /api/v2/update/install` or MCP `install_update`. To check right away instead of
at night: `POST /api/v2/update/check`.

Sequence: first the Ed25519 signature of the approval against the two keys built into the binary (a
foreign approval is not loaded at all); then the archive is downloaded to `<data>/update` (needed:
four times its size plus 64 MB free, otherwise `space_low`), size and SHA-256 are checked; then it is installed.
The state (`GET /update`: `state` running/done/failed, `step`, `percent`, `reason`)
and the audit (`update`, `update_done`, `update_failed`) show what
happened. How it is installed is given by `mode`:

- `automatic` (with install-server.sh): The server itself may not change its programs
  (`ProtectSystem=strict`). It stores the archive and `job.json`; `cinevia-update.path` starts
  the helper `cinevia-update.service` as root. The helper copies both into a root-only folder,
  checks there, with the **installed** binary, the signature, checksum and that the version is newer once more
  (`cinevia-server update check`), unpacks and calls the `update.sh` from the archive
  (`--from`): swap with `.previous`, units, web client, restart, fallback if the new version does not start.
  Afterwards it writes `result.json`; the server reports `done` or `failed`.
  Log: `journalctl -u cinevia-update`.
- `self` (server runs without a system service, its binary is writable for it, e.g. in its own
  folder): swap by the server with a probe of the new version before and after, covering the server, the converter
  next to it and the web folder; the previous version remains as `.old`. Under systemd the server then exits with
  status 75 and is restarted; otherwise `restart_needed` is shown.
- `manual`: download and check as above, then `hint` names the command
  (`sudo tar -xzf <archive> -C /tmp && sudo /tmp/cinevia-<version>-linux-<arch>/update.sh --from ...`).

Installations from before the helper get it with the next `update.sh` run by hand.

**From 1.x to 2.0 (German names to English names).** A 1.x installation still has the German names; the step to 2.0
works through the normal self-update (or by hand with `update.sh`, or the `.deb`), nothing has to be done beforehand:

1. The 1.x helper (`cinevia-aktualisieren.path`, job `<data>/aktualisierung/auftrag.json`) checks the archive with the <!-- language-check: german-data -->
   installed binary, unpacks it and runs `aktualisieren.sh --von <archive>` from it. In 2.0 that file is only a <!-- language-check: german-data -->
   shim for `update.sh`; the old option names still work (`scripts/legacy-v1/options.sh`).
2. `update.sh` first migrates everything outside the data folder (`scripts/legacy-v1/migrate.sh`): it disables the old
   `.path` (not the running helper service) and removes `cinevia-aktualisieren.path/.service`; <!-- language-check: german-data -->
   `cinevia-umwandler.service` becomes `cinevia-converter.service` (enabled again if it was enabled); the user <!-- language-check: german-data -->
   `cinevia-umwandler` becomes `cinevia-converter` (same UID); `/var/lib/cinevia-umwandler` moves to <!-- language-check: german-data -->
   `/var/lib/cinevia-converter` (the old path stays as a link); in `/etc/cinevia` `konfiguration.json` becomes <!-- language-check: german-data -->
   `configuration.json`, `umwandler.env` becomes `converter.env` (`OPTIONEN=` becomes `OPTIONS=`, old option names <!-- language-check: german-data -->
   are translated) and `umwandler.token` becomes `converter.token`; the drop-ins `quellen.conf` and `sicherung.conf` <!-- language-check: german-data -->
   become `sources.conf` and `backup.conf`; the binary `cinevia-umwandler` becomes `cinevia-converter` (a link <!-- language-check: german-data -->
   keeps the old name), `<program>.alt` becomes `<program>.previous`; `share/cinevia/werkzeug` and `betrieb.md` <!-- language-check: german-data -->
   are removed. A file is only renamed if the new name does not exist yet.
3. Then it installs the binaries and units as usual, and the new helper `cinevia-update.path/.service` (watches
   `/var/lib/cinevia/update/job.json`, runs `/usr/local/share/cinevia/tools/update.sh`).
4. The 2.0 server renames the files in its data folder at startup (`aktualisierung/` becomes `update/`, `auftrag.json` <!-- language-check: german-data -->
   becomes `job.json`, `katalog.sqlite` becomes `catalog.sqlite` and so on) and reports the update as done. <!-- language-check: german-data -->

The `.deb` runs `update.sh` the same way, and `install-server.sh` over an old installation migrates as well. The 1.x
helper writes its result into the old job folder, which the 2.0 server has already renamed by then: its journal may
show a failure although the 2.0 server is running (`GET /api/v2/server` names the version). Before step 2 `update.sh` stops the
server and copies programs, units, configuration, databases, settings and keys to `/var/lib/cinevia-before-2.0` (root only;
it aborts before any change if there is no space for it). If the update fails, or later with `update.sh --rollback`, the 1.x
installation comes back from there with its old names and its data as they were before the update. What the 2.x server wrote
in between (progress, pairings, settings) then lies in `/var/lib/cinevia/from-2.x-<time>/`. The next successful update
removes the copy. A server before 2.0 that is still running keeps its files: a 2.x program refuses to work in its data folder. The old German option names of `install.sh`,
`install-server.sh` and `update.sh` stay as hidden aliases until after 2.0.0.

**Nobody is interrupted in the middle of a film.** If a stream is running during installation, the server
downloads and checks already, but then waits for it to end ("waiting for a stream to end", at most 10 minutes; 20 s
after the last fetch the stream counts as ended). If one is still running afterwards, it does not install and says
so (`reason: stream_running`); press again later, or in the browser "Install despite stream"
(`{"despite_stream": true}`). Before every restart the server announces it to all connected clients ("server
restarts in 30 s", 10 s without a stream; event `server.restart_announced`). This applies to the modes
`automatic` and `self` under systemd; where no restart follows (`restart_needed`, `manual`), it does not
wait. A `systemctl restart cinevia-server` or a manual `update.sh` announces nothing: whoever runs
it should first check with `curl -s https://<pi>:8443/api/v2/server` whether `load.stream_running` is `false`.

**In the log** (`journalctl -u cinevia-server | grep Update:`): if the
server cannot read the approval list, a warning appears there with the address and the reason (network, certificate,
HTTP status, invalid list or signature), once per night. One exception (server session 70): if the server has never
read an approval list and the channel answers with 404, there simply is no approval yet. It reports this once after
the start as a notice (`Update: no approval published yet ...`,
level `notice`) and stays silent afterwards, so that `journalctl -p warning` only shows what someone should look at.
A 404 after there has already been a list (the list has disappeared) remains a warning. The state under "Server", in
`GET /update` and `GET /settings` is the same in both cases: `reason: channel_unreachable`, `detail` with "HTTP 404".

**Channel behind your own certificate** (server session 53): if the approval list is on a machine with a
self-signed certificate or a private CA (such as an in-house GitLab), it does not validate against the system's
roots. The server then reports `reason: channel_unreachable` with `detail_code: channel_certificate_unknown`,
the fingerprint the channel presents, and the next step. Trust is granted **only for the channel**
(exactly the host and port from `updateChannel`), never for clients, archives on other machines or the
lookup; the Ed25519 signature of the approvals remains mandatory. Three ways, the first that applies wins:

1. `updateChannelFingerprint` in `configuration.json`: SPKI SHA-256 as Base64 (44 characters, the same form
   as Cinevia's key ID). Survives a certificate renewal with the same key.
2. `updateChannelCA`: absolute path to a PEM file with the CA (or the self-signed certificate, if
   it carries `CA:TRUE`, as from `openssl req -x509`). Full verification including names; only for the channel.
3. In the browser: Server, Update, "Channel certificate" shows host, fingerprint in groups of four,
   issuer and expiry; "Confirm fingerprint" stores exactly the value shown in
   `<data>/update/channel-trust.json` (the server re-reads the certificate in the process and only stores on
   a match; audit `channel_trust`). If 1. or 2. is set in the configuration, the browser changes nothing. This
   file is part of the backup since server session 54 and comes back on restore (before that: confirm once
   more).
   API: `GET /api/v2/update/channel/certificate`, `PUT` or `DELETE /api/v2/update/channel/trust`
   (`{"fingerprint": "..."}`), permission `manage`.
4. **Default channel** (since server session 77): the approval list on GitHub, trust via the system's roots;
   no built-in key any more. Your own channel (such as an in-house GitLab with a self-signed certificate) gets
   its fingerprint via 1. or 3. Read it on the channel host:
   `openssl x509 -in <certificate.pem> -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.

Read the fingerprint **on the channel's host**, not over the network (otherwise you are measuring whoever
is sitting in between), and compare it with the one in the browser:

```bash
openssl x509 -in <certificate.pem> -pubkey -noout | openssl pkey -pubin -outform der \
  | openssl dgst -sha256 -binary | openssl base64
```

(With GitLab Omnibus the certificate is under `/etc/gitlab/ssl/`.) Further codes, each with the next step in
`detail`: `channel_certificate_switched` (confirmed key, the channel presents a different one: only confirm again
after checking with the operator), `channel_ca_mismatch`, `channel_ca_file_missing`, `channel_tls_failed`;
when confirming: `409 channel_fingerprint_mismatch`, `channel_trust_configuration`, `channel_without_tls`.

**Approval list** (format 1; what is signed per archive is the message
`cinevia-approval 1\n<version>\n<platform>\n<sha256>\n<size>\n`, which binds version and archive):

```json
{"format": 1, "approvals": [{"version": "0.3.1", "date": "2026-11-20", "hint": "HLS piecewise",
  "archive": [{"platform": "linux-aarch64", "url": "https://.../cinevia-0.3.1-linux-aarch64.tar.gz",
               "sha256": "<64 hex>", "size": 51234567, "signature": "<base64, 64 bytes>"}]}]}
```

Servers 1.x read only their own list: the file name of 1.x, German keys and the old signed text (the old product
name, then the word for approval and 1). Every release therefore publishes that list as well, written by `update list --legacy-v1`
from the same archives and the same key. A 2.0 server reads both lists and accepts both signed texts.

Approving (owner, with the secret key, which is not in the repo; the two keys matching the
public ones in the binary currently live under `~/.filmhort-freigabe/` in the VM in which the server sessions
run, not on the owner's machine; where they belong permanently is the owner's decision): build archives with
`scripts/build-linux.sh`, then

```bash
K=~/.filmhort-freigabe/schluessel-1
A="dist/cinevia-0.3.1-linux-aarch64.tar.gz dist/cinevia-0.3.1-linux-x86_64.tar.gz"
cinevia-server update list --key $K --version 0.3.1 --url-base https://<store>/0.3.1 --hint "..." \
  --old approvals.json $A > approvals.new.json
# the same for servers 1.x (old list as --old, if there is one)
cinevia-server update list --legacy-v1 --key $K --version 0.3.1 --url-base https://<store>/0.3.1 --hint "..." \
  $A > dist/legacy-v1-approvals.json
```

Attach the archives, `approvals.json` and the 1.x list to the release (the 1.x list under its old file name, see
`LegacyV1.approvalFile`). Key rotation: ship a version with the
second key in first place and a new second one (still signed with the first),
then sign with the second. A new pair: `cinevia-server update key --output <file>`
(public key on stdout, for `ApprovalList.key`).

### Publishing a release

Public releases are built by `.github/workflows/release.yml` on the tag `v<v>`: Linux archives, `.deb`, `install.sh`,
`SHA256SUMS` as attachments of the GitHub release, plus the Docker images on GHCR. The owner
signs `approvals.json` and the list for servers 1.x with `cinevia-server update list [--legacy-v1] --key <file>
--version <v> --url-base https://github.com/cinevia-app/cinevia/releases/download/v<v> <archives>` (see above) and
attaches both to the release; until then, servers do not offer the version as a self-update. Only keys from
`ApprovalList.key` are accepted. A channel of your own: `updateChannel` (and with your own certificate
`updateChannelFingerprint`) in `configuration.json`.

## 4. Converter as a second service

On the same machine as the server:

```bash
sudo apt update && sudo apt install -y ffmpeg curl
sudo scripts/install-server.sh --converter --without-server   # or together with the server
```

The script creates the user `cinevia-converter`, `/usr/local/bin/cinevia-converter`, `/var/lib/cinevia-converter`
(work folder), `/etc/cinevia/converter.env` (server address and options) and `/etc/cinevia/converter.token` (token with `read,play,convert`, which it creates itself
with a local server), plus `cinevia-converter.service`. systemd passes the token through as a
credential (`LoadCredential`); it appears neither in the process list nor in the work folder.

On another machine (such as a more powerful x86 machine next to the Pi):

```bash
# on the server: create a token
sudo -u cinevia cinevia-server token create --data /var/lib/cinevia \
    --name "Converter nas" --permissions read,play,convert
# on the converter machine
sudo scripts/install-server.sh --converter --without-server --server https://pi.local:8443 \
    --key <key_fingerprint from GET /api/v2/server> [--source-mount /mnt/movies]
echo 'mh1_...' | sudo tee /etc/cinevia/converter.token >/dev/null && sudo chmod 600 /etc/cinevia/converter.token
sudo systemctl enable --now cinevia-converter
```

With `--source-mount` the converter reads the originals through its own mount and writes the
result next to them (`<name>.eac3.mkv`); for that the user `cinevia-converter` needs write permission in the
folder (group); the drop-in `mounts.conf` grants it in the unit (`install-server.sh` and `update.sh` create a missing one
from the paths in `converter.env`). If the folder is not writable, the converter reads the original through the mount and
uploads the result to the server; the log says so. Without `--source-mount` it downloads the original from the server and
uploads the result again. A result written next to the original gets at least the original's read permissions, so that the
server's user can read it. The unit runs with `Nice=10`, `CPUWeight=20` and
`IOSchedulingClass=idle`, so that playback takes precedence.

**Pi restart in the middle of a conversion.** Nothing to do by hand: the server keeps running jobs with
their deadline across its restart and records a result that it had already renamed before the outage
but not yet recorded (no second title, sidecar with the variant). The converter finds in
`running.json` in its work folder what it was working on, deletes its half-finished `<name>.part` next to the
original, releases the job and picks it up again right away (`convert_video` resumes with the finished sections).
If the result had already been accepted, it only reports `done`; duplicate result files do not arise.
In the journal: "was running when the last converter ended, released on the server" (converter) or
"Result ... registered as dat-... after the restart" (server) (docs/converter.md 7).

**Continuous operation.** The unit has `Restart=always` and `RestartSec=10`: if the converter exits (crash,
wrong token after a revocation), systemd restarts it after 10 s. A restart or brief outage
of the server does not end it: it keeps computing, keeps reporting afterwards and picks up new work with a growing
pause (10 s to 5 min) (docs/converter.md 7). With less than 20 GB free in the work folder or on the mount it
picks up nothing (`space_low` in the journal); change this with `--space-at-least <GB>` in `OPTIONS` of
`/etc/cinevia/converter.env`. Leftovers of finished jobs in the work folder are cleaned up hourly. Log:

```bash
journalctl -u cinevia-converter -f                          # under systemd
cinevia-converter serve ... --log /var/log/converter.log    # by hand: with timestamps, rotated from 10 MB
```

**Failed jobs**: inspect and create again (token with `maintain`):

```bash
S=https://pi.local:8443/api/v2; T="Authorization: Bearer mh1_..."
curl -s -H "$T" "$S/jobs?status=error" | jq -r '.items[] | "\(.id) \(.message_code // "-") \(.message)"'
curl -s -X POST -H "$T" "$S/jobs/job-123/retry" | jq '.id, .status'
```

`retry` creates the same request (kind, file, target, parameters) as a new job; the old one
stays with its message. Only after `error` or `canceled`, otherwise `409
job_not_retryable`; if the same job is already open, it comes back with `200`. The audit
records `job_retried`.

**Enqueue all DVDs at once** (docs/server.md, job `convert_video`). With a token with
`maintain`, count first, then enqueue; a second call takes what `remaining`:

```bash
S=https://pi.local:8443/api/v2; T="Authorization: Bearer mh1_..."
curl -s -X POST -H "$T" "$S/jobs/enqueue?probe=1" -d '{"cap": 250}' | jq '.message, .night_window'
curl -s -X POST -H "$T" -H 'content-type: application/json' "$S/jobs/enqueue" -d '{"cap": 250}' | jq .message
```

Movies come first (started ones, then newer ones), then series season by season. With
`conversionNightWindow` in `configuration.json` the converter only computes at night; the jobs wait
until then. Without a restart and from the app this works through the API (permission `manage`, docs/server.md):

```bash
V="Authorization: Bearer mh1_...manage..."
curl -s -X PATCH -H "$V" -H 'content-type: application/json' "$S/settings" \
     -d '{"conversion_night_window": "23:00-06:30", "conversion_concurrent": 1, "conversion_per_day": 4}' | jq .
curl -s -H "$T" "$S/jobs/overview" | jq '.message, .next_start, .eta, .space_estimated'
```

The values end up in `settings.json` in the data directory and take precedence over `configuration.json` (which
is read-only for the system service under `/etc`); with `{"reset": true}` the file applies again. The
overview states how many are waiting, when the next one starts, the measured speed (on the Pi
about 2.4 times real time, median of the finished ones), the expected end including the night window, and the estimated space. A single job can be canceled with `DELETE /jobs/{id}`. From a
language model: MCP tool `enqueue_dvds` (count first with `probe: true`).

**Thumbnails** for DVD titles without a poster (episode DVDs, rarities): `{"thumbnails": true}` when
enqueuing additionally creates one `thumbnail` job per title (without night window, under one
second per image; the converter crops black bars, and on a black frame it takes a later
position, docs/converter.md 10). **Sections in parallel:** the converter computes the sections of a
`convert_video` two at a time if the machine has 4 cores (default: half the core count); `--parallel 1` in
`OPTIONS` of `/etc/cinevia/converter.env` saves memory (on the Mac 770 MB instead of 1.07 GB per job).
`convert_video` needs ffmpeg with libx264 (Debian and Raspberry Pi OS: the package `ffmpeg`).

## 5. Docker

Three Dockerfiles, all with data in the volume `/data` and a non-root user:

| File | builds from | Context | Runtime |
|---|---|---|---|
| `Dockerfile` | the sources in the Swift image (`swift:6.4.2-noble`), targets `server` and `converter` | the repo clone | Ubuntu 24.04 with libsqlite3 (server), plus ffmpeg and curl (converter) |
| `Dockerfile.dist` | the static binaries in `dist/`, several architectures with `buildx` | the clone **with a built `dist/`** | `distroless/static` (CA certificates, no shell) |
| `Dockerfile.archive` | a release archive `cinevia-<version>-linux-<arch>.tar.gz` (build argument) | the folder containing the archive | like `Dockerfile.dist` |

**`dist/` is not in Git.** A fresh clone does not have it, and `docker build -f Dockerfile.dist .`
then aborts with `/dist: not found`. Run `scripts/build-linux.sh` first (macOS with the
swift.org toolchain and the Static Linux SDK). Without that: `Dockerfile.archive` with the archive from CI
(artifact of the job `linux-dist`) or from a release:

```bash
# one architecture, archive in the current folder
docker build -f ~/cinevia/Dockerfile.archive --build-arg ARCHIVE=cinevia-0.3.0-linux-aarch64.tar.gz \
    -t cinevia-server:0.3.0 .
# both architectures: folder with both archives, name from VERSION and platform
docker buildx build -f Dockerfile.archive --build-arg VERSION=0.3.0 \
    --platform linux/arm64,linux/amd64 -t cinevia-server:0.3.0 dist/
```

`Dockerfile.archive` checks the checksums inside the archive (server and `web/`) and aborts with a clear
message if the archive is missing or belongs to the wrong architecture. Check the archive itself beforehand against
`SHA256SUMS` or the checksum from the release (`shasum -a 256 -c SHA256SUMS`).

```bash
docker build -t cinevia-server .
docker run -d --name cinevia -p 8443:8443 -v cinevia-data:/data -v /srv/movies:/films:ro \
    cinevia-server start --data /data --source /films --without-bonjour
docker logs -f cinevia                                     # fingerprint, pairing code
docker exec cinevia cinevia-server token create --data /data --name me --permissions read,play,maintain,manage
```

With Compose (server and converter, `docker-compose.yml`):

```bash
FILMS=/srv/movies docker compose up -d server
docker compose exec server cinevia-server token create --data /data \
    --name Converter --permissions read,play,convert | sed -n 2p > converter.token
CONVERTER_KEY=<key_fingerprint> FILMS=/srv/movies docker compose --profile converter up -d
```

Notes:

- **Health check:** The images check every 30 s with `cinevia-server health` (no curl needed in the
  image). This assumes port 8443 with TLS; if you set `--port` or `--without-tls` in the container, adjust
  the health check (`docker run --health-cmd '/opt/cinevia/cinevia-server health --without-tls'`
  or `healthcheck.test` in `docker-compose.yml`). `docker ps` then shows `healthy`.
- **Bonjour** needs multicast; with port forwarding it does not get out of the container. Either
  `network_mode: host` (Linux only) or `--without-bonjour` and connect the clients by address.
- **Configuration:** `configuration.json` in the volume (`/data/configuration.json`) or as a
  bind mount with `--configuration`. Paths in it are paths inside the container (`/films`).
- **Sidecar files:** With `:ro` the server cannot write any `<file>.cinevia.json`; then
  set `"sidecars": false` (the catalog works without them) or mount without `:ro`.
- **inotify** works over bind mounts only for changes on the host itself, not for
  network drives; the schedule (`ingestAllSeconds`) always applies.
- **Updating:** build or pull a new image, `docker compose up -d`; the volume remains.
- **Coming from before 2.0:** the data path in the container is now `/data` (was `/daten`) and the films are <!-- language-check: german-data -->
  mounted at `/films` (was `/filme`); the variable `FILME` is now `FILMS`, `DATEN_VOLUME` is now `DATA_VOLUME` and <!-- language-check: german-data -->
  the default volume is `cinevia_data` (was `cinevia_daten`). To keep an existing volume, change only the container <!-- language-check: german-data -->
  path in your compose file (for instance `cinevia_daten:/data`) or set `DATA_VOLUME=cinevia_daten` with the <!-- language-check: german-data -->
  compose files of this repository; the server renames the files in the volume at its first start.
- Checked on November 9, 2026 only without Docker (Docker is missing on the build Mac): content, paths and
  YAML structure, the steps of `Dockerfile.archive` as a shell run against the real archive;
  `docker build` and a run are still pending (`docs/offen.md` 54, 55).
## 6. By hand

```bash
./cinevia-server-linux-aarch64 start --source /mnt/movies --data ~/cinevia-data
```

Without `--data` the server uses `/var/lib/cinevia` if it is writable, otherwise `~/.cinevia`. It is a
foreground program; `Ctrl-C` shuts it down cleanly. All options: `cinevia-server --help`.

### Moving a hand-started server to the services

If the server has so far been started by hand (`start --data FOLDER`, for example to try it out under `/tmp`),
`install-server.sh --data-from FOLDER` moves its state into the service, without a manual script (since server session 61):

```bash
# 1. stop the old server and the old converter (Ctrl-C or kill; the file FOLDER/running disappears)
# 2. in the unpacked archive, with sources and port exactly as for the hand start:
sudo ./install-server.sh --source /mnt/raid/movies --source /mnt/raid/archive --port 48443 --without-disks \
    --data-from /tmp/cinevia-data --converter-token-from /tmp/converter-token.txt \
    --source-mount /mnt/raid/movies --backup-to /mnt/raid/cinevia-backup --snapshots 14
```

What comes along (to `/var/lib/cinevia`, owner `cinevia`): `catalog.sqlite`, `access.sqlite`, `lookup.sqlite` (each
with its `-wal`), `settings.json` (settings from the browser), `sources.json`, `tls/` (certificate and key),
`update/channel-trust.json`, `images/`, `subtitles/` (recognized subtitles) and `audit.jsonl`. This keeps
**title IDs, matches, progress, tokens and pairings**, and because the certificate key is the same, paired
devices and the converter recognize the server again (same key ID), as long as the host name and port stay the
same.

What stays behind: `running`, `away.json` (access from the internet stays off until it is switched on here), `server.lock`, `web/` (the web client comes from the archive), `backups/` and the
`configuration.json` of the hand start. It is kept for reference as `/etc/cinevia/configuration.manual-start.json`; the
new `/etc/cinevia/configuration.json` built from `--source`, `--port`, `--backup-to` and `--snapshots` applies.
Carry over your own values (such as `lookup`, `subtitleAutomatic`) from there by hand, but not `webFolder` and no paths
under the old folder.

Rules of the script:

- **The old server must be stopped.** If `FOLDER/running` names a running process, the script aborts before it
  creates anything. If the marker is still there after a crash, it warns and takes the state as it is.
- **Only into an empty data directory.** If there is already a catalog under `/var/lib/cinevia`, it aborts and changes
  nothing; a second run therefore never overwrites the state of the service.
- **The old folder stays unchanged.** After checking (titles, pairings, progress in the browser or in the app) it
  can go; until then it is the way back (stop the service, start the old server by hand again).
- **Sources under the same path.** The catalog knows its files under the path of the source. If a `--source` does not
  appear in the carried-over catalog, the script warns: under a different path the titles would be created anew.
- `--converter-token-from FILE` stores the last line of the file as `/etc/cinevia/converter.token` (mode 600; the
  token never appears in the output). Without the option the script creates a new token at startup; the old one then
  remains as an unused access token (`cinevia-server token list`, `token revoke`).
- `--dry-run` shows every step, `--root DIR` performs the move under a trial folder.

After the start: `journalctl -u cinevia-server -n 30` shows "Catalog: n files (0 new, ...)" with the count from the
hand start; if it says "n new" for the full number, a source path does not match. `scripts/check-operations.sh` checks
the procedure without root: files, permissions, second run, old server still running, and with the real server that a
token from the hand start is valid on the moved server and that the key ID is the same.

**What a hand start does not show** (run 59 on the Pi, server session 65): the hand start ran as the user who owns
the movies; the service runs as `cinevia`. Check three things afterwards:

1. **Read permission** (section "Source permissions" below): the service cannot read files with `0600`. The journal
   names them after the first full ingest ("Source archive: 143 files not readable for the server"), `GET /sources`
   counts them (`unreadable`), the browser shows them under Sources.
2. **Write permission for sidecars**: "Sidecar next to … not written: Permission denied" means the service may not
   create anything in the folders of the source. After the fix, the server catches up on the failed ones at the next
   full ingest (since server session 65; "Sidecars caught up: …").
3. **Backup**: `backupDaily` is only present in a newly created configuration file. If the file was written by hand,
   add `"backupDaily": "03:30"`; `GET /settings` shows `backup_daily`.

### Source permissions

The service runs as `cinevia` (converter: `cinevia-converter`). It needs **read** on every file and **read,
write and execute** on the folders (sidecars, recognized subtitles, converter results). If the movies belong to
another user, the simplest way is through that user's group:

```bash
sudo usermod -aG media cinevia && sudo usermod -aG media cinevia-converter   # group of the movies
sudo find /mnt/raid/movies -type d ! -perm -g+rwx -exec chmod g+rwx {} +               # folders: group may write
sudo find /mnt/raid/movies -type f -perm -u+r ! -perm -g+r -exec chmod g+r {} +        # files: group may read
sudo systemctl restart cinevia-server cinevia-converter                             # groups only apply after the restart
sudo -u cinevia find -L /mnt/raid/movies -type f ! -readable | wc -l                  # expected: 0
```

**Folders need r and x for the service** (read and enter), otherwise it neither sees the files in them nor can it
watch the folder. A folder with `drwx------` belonging to another user (on the Pi, November 25, 2026: placeholders
that archiving creates with `0700` and only opens up after filling them) appears in the journal as

```
Observer: 16 folders cannot be watched (Permission denied), scheduled scan only: /mnt/raid2/film-backup/archive/the-game, ... (folders need r and x for the service, docs/operations.md "Source permissions")
```

and as `unreadable_folder` on the source in `GET /sources` (since server session 71; before that only the count, without
paths, and a warning on every change). The log names the paths once per start (the first five), after that new ones
with a warning; if there are fewer, only a note "still n folders cannot be watched (m readable again)" appears.
As long as a folder is not readable, its content only arrives with the scheduled ingest. Check:

```bash
sudo -u cinevia find -L /mnt/raid/movies -type d ! -readable                          # expected: empty (or only what is being created right now)
sudo find /mnt/raid/movies -type d ! -perm -g+rx -exec chmod g+rx {} +                 # if the group fits (see above)
```

Start tools that create new disc images with `0600` (makemkv and others) with `umask 027` or `022`, otherwise every
new file lacks read permission. The server checks read permission after every full ingest (only `access`, it reads
nothing for this) and reports the change in the journal; stream and HLS of such a file respond with `500 file_unreadable`.

Sidecars (`*.cinevia.json`, old `*.mediathek.json`) and recognized subtitles (`*.ocr.vtt`) get the group and the read
permissions of the media file next to them since server session 66 (the service runs with `UMask=0027`; before that
they were created as `cinevia:cinevia 0640`, which the owner of the movies and their backup could not read). Older
files created that way stay until the server rewrites them, or: `sudo find /mnt/raid/movies \( -name '*.cinevia.json' -o
-name '*.mediathek.json' \) -user cinevia ! -perm -o+r -exec chmod o+r {} +` (the group then stays `cinevia`; they get
the group of the media file at the next write). The service sets the group with `fchown`; for this the unit allows
`SystemCallFilter=@chown` after `~@privileged` (until server session 68 the line was missing: the read permissions were
right, the group stayed `cinevia`, run 62). Check whether the owner of the movies can read everything (on the Pi
`media`, runs 61 and 62: 0):

```bash
sudo -u media find /mnt/raid/movies -xdev \( -name '*.cinevia.json' -o -name '*.mediathek.json' -o -name '*.ocr.vtt' \) ! -readable | wc -l
```

### IDs of the service users

`install-server.sh` creates `cinevia` and `cinevia-converter` with an ID (UID and GID equal) that is neither in
`/etc/passwd` and `/etc/group` nor used by a running process or by a file under `/srv`, `/mnt`, `/opt` and the
Docker volumes. Reason (run 60 on the Pi): containers without their own user namespace (GitLab in Docker) run with
IDs that the host's `/etc/passwd` does not know, and `useradd --system` handed out exactly those (redis 997,
postgres 996). Then the container's data on the host belongs to the service: the converter could read GitLab's
database, the server could write redis's data (`/mnt` is writable for it), and both can kill the other's processes.
If the user already exists, `install-server.sh` warns when foreign processes run under its ID. Check:

```bash
for n in cinevia cinevia-converter; do echo "$n $(id -u $n):"; ps -e -o uid=,pid=,cgroup=,comm= | awk -v u=$(id -u $n) '$1 == u && $3 !~ /cinevia/'; done
```

If anything is listed, change the IDs by hand. This is how it went on the Pi (November 16, 2026, run 61: afterwards no
file with the old numbers, GitLab untouched, checks A and C without deviation). **Only rewrite your own folders**, never
the container's data (on the Pi `/mnt/raid/gitlab-new`); it keeps belonging to the old number.

1. **Note the old numbers**; UID and group can differ (on the Pi `cinevia` 997 with group 985,
   `cinevia-converter` 996 with group 984):

   ```bash
   id cinevia; id cinevia-converter
   ```

2. **Check that the new numbers are free** (example 983 and 982): no user, no group, no process, no file:

   ```bash
   getent passwd 983 982; getent group 983 982                      # expected: empty
   ps -e -o uid=,gid= | awk '$1 == 983 || $1 == 982 || $2 == 983 || $2 == 982'   # expected: empty
   sudo find /srv /mnt /opt -xdev -maxdepth 4 \( -uid 983 -o -uid 982 -o -gid 983 -o -gid 982 \) | head   # expected: empty
   ```

3. **Switch over**, with the services stopped (insert the old numbers from step 1 in the `find` lines):

   ```bash
   sudo systemctl stop cinevia-server cinevia-converter
   sudo groupmod -g 983 cinevia && sudo usermod -u 983 -g 983 cinevia
   sudo groupmod -g 982 cinevia-converter && sudo usermod -u 982 -g 982 cinevia-converter
   sudo chown -R cinevia:cinevia /var/lib/cinevia
   sudo chown -R cinevia-converter:cinevia-converter /var/lib/cinevia-converter
   sudo chgrp cinevia /etc/cinevia /etc/cinevia/configuration.json
   # sidecars, .orphaned/, recognized subtitles, backups in the sources (on the Pi: both film-backup trees)
   sudo find /mnt/raid/movies -xdev \( -uid 997 -o -gid 985 \) -exec chown -h cinevia:cinevia {} +
   sudo find /mnt/raid/movies -xdev \( -uid 996 -o -gid 984 \) -exec chown -h cinevia-converter:cinevia-converter {} +
   sudo systemctl start cinevia-server cinevia-converter
   ```

   `usermod` keeps the supplementary groups (on the Pi `media`, for read permission on the movies). A backup in the
   backup folder also belongs to the new number after the `find`.

4. **Verify:**

   ```bash
   id cinevia; id cinevia-converter                               # new numbers, group media still there
   ps -e -o uid=,comm= | awk '$1 == 997 || $1 == 996 || $1 == 983 || $1 == 982'   # old numbers only used by the container
   sudo find /var/lib/cinevia /var/lib/cinevia-converter /etc/cinevia /mnt/raid/movies -xdev \
       \( -uid 997 -o -uid 996 -o -gid 985 -o -gid 984 \) | wc -l    # expected: 0
   journalctl -u cinevia-server -n 30                              # no "error 13"/"Permission denied"
   ```

   The lines "Failed to set thread priority … errno=13" come from the runtime (`Nice=10`) and are not part of this.

`install-server.sh --dry-run` shows before a new installation which numbers it would take (`groupadd --system --gid …`);
`scripts/check-operations.sh` checks the choice against a reproduced situation like the one on the Pi (result 983/982).

## 7. Uninstalling

```bash
sudo scripts/install-server.sh --uninstall                # programs and units gone
sudo scripts/install-server.sh --uninstall --delete-data  # plus /etc/cinevia, /var/lib/cinevia*, users
```

Without `--delete-data`, configuration, catalog, tokens and certificate stay for a later
reinstallation (the clients stay paired). Uninstalling never touches the movies or the sidecar files
next to them.

## 8. Checking without a Linux machine

`scripts/check-operations.sh` runs on macOS and in CI: shellcheck, dry run, installation
under a root folder with mode and content checks, a second run keeps the configuration, start of the
server with the generated configuration file, update with a wrong checksum (rejected),
rollback, uninstall with and without data, moving a hand start (`--data-from`, section 6). On Linux with systemd it
also runs `systemd-analyze verify`.

`scripts/upgrade-lab.sh HOST` checks the update itself, on a Docker host reached with ssh: containers with a real systemd in
which 1.0.0 is installed, updated to the working copy, and taken back after a new version that does not start.

## 9. CI

The checks run in GitHub Actions (`.github/workflows/ci.yml`): build and tests on Linux and macOS, web client,
protocol consistency and the language check. The release archives are built by `.github/workflows/release.yml` with the
swift.org toolchain and the Static Linux SDK (`scripts/build-linux.sh`).

## 10. Backup and migration (export, import)

Two approaches that complement each other (in addition: copy the folder by hand while the service is stopped):

| Approach | backs up | suitable for |
|---|---|---|
| `cinevia-server backup` or daily (below) | everything, including technical data, metadata, certificate, plus an export | same machine, same paths; undoing mistakes |
| `cinevia-server export` | what a fresh ingest does not restore | other machine, other paths, new version |

The export is a JSON file with everything people have done to the catalog:

- **Matches and confirmations**: the identity of every title (TMDB/Wikidata, title, year, series, status, lock, evidence);
- **separated pairs** ("different movies");
- **Progress** (continue watching, watched);
- **Offset** (audio and subtitles per variant);
- **Check reports**;
- **Variants from the converter** (converted, smoothed, audio) with their original: otherwise a fresh
  ingest would turn a file in `.conversions/` into a title of its own without any relation;
- **Jobs** with state and result; a running one comes back as waiting and is assigned again;
- **optionally** devices and tokens (only as SHA-256, the server does not know the secrets) together with the server ID.

Technical data, chapters, metadata and images are not in it. They are recreated by the ingest and the lookup.

Each title is recognized again by the files of its original variants:

- first by path relative to the source and playlist;
- otherwise by file name, size and playlist, in case a folder was renamed.

The file is indented and sorted. Two backups can be compared with `diff`.

The variants from the converter are listed per title under `derivations`, not at the top level of the file. `export`,
the log ("Export: ...") and the audit give their count ("512 titles, 2 variants from the converter, 4
jobs"). Inspect with jq:

```bash
jq '[.title[] | .derivations // [] | .[]] | length' backup.json          # number of variants
jq -c '.title[] | select(.derivations) | {nr, derivations: [.derivations[].place.path]}' backup.json
```

The command-line backup runs alongside the server, but only with the same version as
the running service. A newer version would migrate the catalog to its own schema when opening it;
in that case back up through the API instead.

```bash
# backup (runs alongside the server, read-only)
sudo -u cinevia cinevia-server export --data /var/lib/cinevia --file /var/lib/cinevia/export.json
# with devices and tokens: treat the file like a password (it is created with 0600)
sudo -u cinevia cinevia-server export --data /var/lib/cinevia --with-tokens --file - > backup.json
# or through the API (permission manage), e.g. from a cron job on another machine
curl -fsS -H "Authorization: Bearer $TOKEN" "https://cinevia.local:8443/api/v2/export?tokens=true" -o backup.json
```

**Moving to a new machine:**

1. On the old machine: `export --with-tokens` as above.
2. On the new machine: install (section 1) and enter the sources in the configuration file. The paths may differ.
3. Do not start the service yet, or stop it again: `sudo systemctl stop cinevia-server`.
4. First a dry run, then the import:

   ```bash
   sudo -u cinevia cinevia-server import --data /var/lib/cinevia \
       --configuration /etc/cinevia/configuration.json --file backup.json --with-tokens --probe
   sudo -u cinevia cinevia-server import --data /var/lib/cinevia \
       --configuration /etc/cinevia/configuration.json --file backup.json --with-tokens
   sudo systemctl start cinevia-server
   ```

`import` first ingests the sources, as at startup. Then it takes over the items and reports:

- how many titles it recognized (of those, how many by file name and size);
- which titles it did not find (file missing or changed);
- how many identities, progress entries, offsets, check reports and pairs it took over.

`--probe` also ingests, but writes nothing from the export.

If the files of an old title are now spread over several titles, they are merged like "duplicates" (movies only).

A second import of the same file changes nothing.

Tokens and devices only go into a server without tokens. They keep their numbers, and the server ID moves along. The clients then sign in without a new pairing.

The certificate is new unless `certificate.pem` and `key.pem` move along. With a new certificate, pinned clients have to pair again. To avoid that, copy both files along (permissions 0600, owner `cinevia`).

Without `--with-tokens`, progress and offset are taken over without a device reference.

Importing only works from the command line with the service stopped; there is deliberately no import endpoint (an import merges titles, and running clients would get confused).

### Backing up and restoring the data directory (backup, restore)

`backup` creates a snapshot `backup-<UTC time>/` (snapshots of servers before 2.0 are named `sicherung-<UTC time>/` and are still listed, restored and cleaned up) in the target folder per run. It runs alongside the server:

- `catalog.sqlite`, `access.sqlite`, `lookup.sqlite` with `VACUUM INTO`, i.e. consistent within a read transaction,
  even while the server is writing; without `-wal`/`-shm`, compacted;
- `settings.json` (values from `PATCH /settings`), `sources.json` (sources from `POST /sources`, i.e. the
  setup in the browser; it was missing until server session 38), `configuration.json` (`--configuration`, if
  it is not in the data directory; under systemd `/etc/cinevia/configuration.json`) and `tls/`
  (certificate and key: with them the key ID stays the same and paired devices
  do not need a new pairing; therefore treat the folder like a key), plus
  `update/channel-trust.json` if a channel fingerprint was confirmed in the browser (since server session
  54; nothing else from `update/`);
- `export.json`: catalog export version 4 without tokens as an attachment, readable and importable into any server;
- `snapshot.json`: time, version, schema, number of titles and, per file, size and SHA-256.

Tokens are never stored in plain text: `access.sqlite` only knows their SHA-256 (the test checks that the
secret appears in no file of the backup). Not included are `audit.jsonl` (log) and `images/`
(poster cache, reloads). The snapshot is created as `backup-....part` and only gets its
name once everything is written; all files with 0600, folders with 0700.

```bash
# once, alongside the running service; --keep 7 deletes older snapshots
sudo -u cinevia cinevia-server backup --data /var/lib/cinevia --configuration /etc/cinevia/configuration.json \
    --after /var/lib/cinevia/backups --keep 7
# restore: stop the service, check first, then restore
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server restore --data /var/lib/cinevia --from /var/lib/cinevia/backups --without-configuration --probe
sudo -u cinevia cinevia-server restore --data /var/lib/cinevia --from /var/lib/cinevia/backups --without-configuration
sudo systemctl start cinevia-server
```

`restore --from` (equivalent: `--backup`) takes one snapshot or the folder with the snapshots (then
the newest). It first checks every checksum; if one does not match, it restores nothing. It rejects a snapshot from a
newer version (higher schema); the server upgrades older ones at startup. If the data directory is missing
(new card), it creates it. Afterwards `<data>/restored.json` records which snapshot it came from; the
server reports this at startup in the log and in `GET /settings` as `backup_restored` (`snapshot`, `at`,
`version`), the web client under "Settings". `install-server.sh --restore` calls it before the first start
(chapter "When the Pi breaks"). The previous files (including `-wal`
and `-shm`) are moved to `<data>/before-restore-<time>/`; nothing is deleted. As long as a server
is running with this data directory, it refuses (lock `server.lock`, which the server takes at startup;
for the same reason a second server on the same data directory no longer starts). `--without-configuration`
leaves `configuration.json` in place; under systemd that is the normal case, because the configuration lives in
`/etc/cinevia` and the snapshot only contains it for reference.

As with `export` (above): run `backup` from the command line only with the same version as the
running service.

**Daily:** `backup_daily` (time of day, local time of the server) in the configuration file
(`"backupDaily": "03:30"`) or at runtime:

```bash
curl -fsS -X PATCH -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
     -d '{"backup_daily": "03:30"}' https://cinevia.local:8443/api/v2/settings | jq .
```

The default is off. The server then backs up daily to `backupFolder` (configuration file, default
`<data>/backups`; for a newly mounted disk `install-server.sh` sets `/srv/cinevia/<Name>/.cinevia-backup`
and `backupDaily` `03:30`) and keeps `backupKeep` snapshots (default 7, 1 to 365).

**Choosing folder and number of snapshots** (since server session 59). Three ways:

- *At installation:* `sudo ./install-server.sh --backup-to /mnt/raid/film-backup/cinevia-backup --snapshots 14`
  (only for a new configuration file). The script creates the folder (0700, owner `cinevia`).
- *In the browser:* during setup under "3. Conversion", "Daily backup": a folder on one of the detected disks
  (`<disk>/.cinevia-backup`, the one with the most free space first) and the time, then "Turn on backup".
  Later under "Settings": "Backup folder" (suggestions from the disks) and "Versions to keep".
- *Through the API:* `PATCH /settings` with `backup_folder` and `backup_keep`:

```bash
curl -fsS -X PATCH -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
     -d '{"backup_folder": "/mnt/raid/film-backup/cinevia-backup", "backup_keep": 14}' \
     https://cinevia.local:8443/api/v2/settings | jq '{backup_folder, backup_keep, origin}'
```

Through the API (and therefore in the browser) the server only accepts a folder on a drive under `/srv`, `/mnt`, `/media`,
`/run/media` (macOS `/Volumes`), in the data directory or the one from the configuration file, also after resolving links:
a token with `manage` should not be able to make the server write anywhere on the system. The parent folder must
exist (otherwise message `backup_folder_missing`, usually the disk is not mounted); the server creates the last
component. With a test file it checks right away whether it may write there (`backup_folder_read_only`: systemd,
see below; `backup_folder_write`: file permissions). Snapshots to keep through the API: 3 to 90, fewer only in
the configuration file. `null` means the value from the configuration file again. The new folder applies from the next
backup without a restart; the snapshots in the old folder stay where they are (move or delete them by hand).

**Under systemd** the service may only write in its data directory and under `/srv`, `/mnt`, `/media`, `/run/media`
(`ProtectSystem=strict`, `ReadWritePaths=` in the unit). A backup folder there, such as
`/mnt/raid/film-backup/cinevia-backup`, needs nothing further. For a different location (such as `/data/backup`
or under `/home`), `install-server.sh` and `update.sh` write the drop-in
`/etc/systemd/system/cinevia-server.service.d/backup.conf` with `ReadWritePaths="-<folder>"` from `backupFolder`
in the configuration file (if the folder is back in an allowed location, they remove it). By hand:

```bash
sudo install -d -m 700 -o cinevia -g cinevia /data/backup
sudo systemctl edit cinevia-server     # [Service] and ReadWritePaths="-/data/backup"
sudo systemctl restart cinevia-server
```

The folder must exist when the service starts; the service sees a folder created later as read-only until the next
restart. Such a location cannot be chosen through the API anyway (see above). If the server was off at the scheduled time, it catches up on the backup up to 6 hours later, otherwise on the next
day; it only catches up if the setting was already in effect at the scheduled time and the last backup is missing or
older than 24 hours. Anyone who sets `backup_daily` to a time that has already passed today therefore gets
the first backup tomorrow at that time, not immediately (immediately: `cinevia-server backup`).
`next_backup` in `GET`/`PATCH /settings` gives the start. Whether a backup was already made today is read from the names in the folder; a restart therefore does not back up twice.
Log and audit (`backup`) give folder, files, size and duration; `GET /settings` shows the last one
under `last_backup`. A backup on the same disk protects against mistakes (wrongly
merged, import, update), not against failure of the disk: for that, copy the folder somewhere else.
If a backup folder outside the data directory is missing at the scheduled time, the server does not create it but
skips the backup (log, audit `backup`): usually the disk is not mounted then, and a new
folder would end up on the card under the empty mount point. The default folder in the data directory is still
created automatically.

**Checking the backup without manual work** (since server session 44): a backup is only as good as its
restore. Right after every daily backup (and after `cinevia-server backup`) the server restores the
new snapshot on a trial basis, with the same code as `restore`, into a throwaway directory
`.check-<snapshot>` in the backup folder, and deletes it again afterwards. It checks:

- every file with size and SHA-256 as in `snapshot.json`, before and after copying;
- every database can be opened and passes `PRAGMA quick_check`;
- tokens, pairings, titles, playback positions, list items (watchlist), settings and sources come back in
  the same number as counted at backup time (`snapshot.json` `content`; older snapshots without this
  count only check checksums and readability).

On the Pi this costs seconds (the databases are a few MB) and runs on the low-priority thread. That is why
it runs **daily** and not weekly: otherwise a broken backup could go unnoticed for up to six days, and of seven
snapshots all would then be spoiled. The result is reported as `backup_checked` (`snapshot`, `at`, `result` `ok` or
`error`, `finding`, on error `finding_code`) in `GET /server`, `GET /health` and `GET /settings`, in the
web client under "Server" ("Backup checked"), in the log ("Backup checked: ..." with the numbers) and in the audit
(`backup_checked`). If the check fails, `GET /health` reports `limited` with the reason
`backup_not_restorable`; the server keeps running normally. Then: look at the backup folder (disk
full? file damaged?) and create a new snapshot right away with `cinevia-server backup`, which is checked
again. The finding is stored in `<data>/backup-checked.json` and remains valid after a restart; it does not belong in
the backup itself.

```bash
curl -fsS https://cinevia.local:8443/api/v2/health | jq .backup_checked
# {"snapshot": "2026-11-12T02:30:04Z", "at": "2026-11-12T02:30:09Z", "result": "ok",
#  "finding": "Restored and checked: 9 files, checksums match, databases readable, content complete"}
```

### Moving one source to a second server (partial export)

If disc images move to another machine with its own server (on the Pi: from `mediathek` to the second site),
the partial export for exactly this source carries along what the new server would otherwise have to determine again:

- the identity (match, confirmation, lock) and separated pairs;
- per variant the **technical data** including the chapter count and the header checksum: the new server does not read
  the header of the disc images again (on a network drive such as WebDAV that is the slow part). It reads the chapters
  themselves from the file when they are requested, as always;
- the **converted variants** with their original, and the jobs;
- **lookup and metadata** (candidates, poster and backdrop URL, genres, description) per title
  and series: the new server does not query Wikidata and TMDB again. It loads the images on first request
  from the stored URL;
- progress, watchlists and profiles only on request (`--with-progress`).

Files that are already missing on the old server (moved, sidecar still there, `disc_image_missing`) are
included. The export only contains titles with an original variant in the source.

```bash
# on the old server (permission manage), source as in GET /sources
curl -fsS -H "Authorization: Bearer $TOKEN" "https://pi:48443/api/v2/export?source=qu-mediathek" -o source-export.json
# or alongside the service
sudo -u cinevia cinevia-server export --data /var/lib/cinevia --source qu-mediathek --file source-export.json

# on the new server: the disc images are under /srv/movies/from-pi (a source or a folder in one),
# the converter results under /srv/movies/.conversions/from-pi
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server import --data /var/lib/cinevia --file source-export.json \
    --source-from qu-mediathek=/srv/movies/from-pi --probe
sudo -u cinevia cinevia-server import --data /var/lib/cinevia --file source-export.json \
    --source-from qu-mediathek=/srv/movies/from-pi [--with-progress]
sudo systemctl start cinevia-server
```

`--source-from qu-old=/path/new` (can be given several times) says where the files of the old source are now;
the paths below it stay as they were. Without it, the import looks for a source with the same name, otherwise
as before by relative path and then by file name and size. The converter results
belong in `.conversions/` of the root of the new source, in the same subfolder
(`.conversions/from-pi/...`): that is also where the converter stores them itself. The old command names
`exportieren` and `importieren` (v1) are still accepted.

What the import reports is in the last lines ("... lookups, ... metadata, ... series (without a new
request to Wikidata and TMDB)", "Technical data from the export for n files"). The dry run reads the technical data
itself (it writes nothing from the export) and therefore takes longer than the import on a network drive.
On the old server the titles remain (`disc_image_missing`) until they are cleaned up there (section 2).

### Disk full: moving to a second RAID

The disk with the library is full, and a second one is attached to the machine. There are two ways, both work, also mixed; in
both, titles, IDs, progress and watchlist are kept, and the server itself never deletes or moves anything
(details: docs/server.md, "Links in sources" and "Moving to another disk").

**Option A: move the folder and leave a link at the old location.** Nothing changes for the server: same paths,
same rows in the catalog, no re-reading.

```bash
sudo -u <owner-of-the-source> bash -c '
  cp -a /mnt/raid/movies/series-s01 /mnt/raid2/movies/ &&           # with sidecars (*.cinevia.json)
  diff -rq /mnt/raid/movies/series-s01 /mnt/raid2/movies/series-s01 && # copy complete?
  rm -r /mnt/raid/movies/series-s01 &&
  ln -s /mnt/raid2/movies/series-s01 /mnt/raid/movies/series-s01'
```

Then check in the web client under Sources: the link is listed with the source under `links` as followed, and the titles
play.

- The link must belong to **root, the server's user or the owner of the source folder**, otherwise the
  server does not follow it (`GET /sources`: `reason` `foreign_owner`; log "... not followed"). It never follows links into
  the data directory or into system folders. If you want no links out of the sources at all: `"linksAfterOutside": false`.
- Between `rm` and `ln` the folder is missing for a moment. The server only ingests after 60 s of quiet and does not
  see the gap in the script above. If more time passes in between, "Wrong order?" below applies.
- **If the second disk is ever not mounted**, the files behind the link stay in the catalog (not
  available, `source_unreachable`) and are back without further action after mounting.
- **Under systemd** the service may only write under `/srv`, `/mnt`, `/media` and `/run/media`. If the second
  disk is elsewhere, the server reads it but cannot put sidecars next to the files (warning in the log): then
  add `ReadWritePaths="-/path/to/disk"` in `cinevia-server.service.d/sources.conf`, run `sudo systemctl
  daemon-reload`, and restart.

**Option B: the second disk as an additional source.** Add it in the web client under Sources (or `sources` in
the configuration file and, under systemd, the line in `sources.conf`, section 2); **register the source first, then
move**:

```bash
# 1. register /mnt/raid2/movies as a source, wait until it is ingested
# 2. move, taking the sidecars along:
mv /mnt/raid/movies/series-s01 /mnt/raid2/movies/
```

The server recognizes each file at the new location by size and header checksum and moves its row (log "... -> ...:
moved"). If the old disk is to go away entirely: move everything, then remove the old source. A hard
swap also works (old source out, new one in, one restart): the server finds the files again in the new source.

**Wrong order?** Anyone who moved files before the new disk was a source or a link was in place loses
nothing: the titles leave the catalog as soon as file and sidecar are gone, but they stay in the server's
store for a year. If the files come back **with their sidecars** (link or new source), the titles have the same
IDs, progress and watchlist as before (log "... is back: ID kept"). Without sidecars
(`"sidecars": false`, or left out while copying) they are new titles. Therefore: always move sidecars along, and
only clean up orphaned sidecars once the move is finished.

**Already happened before the server had the store** (titles came back with new IDs, progress
or watchlist missing)? With an export from before (`export.json` in every backup, section 10) you can
carry over what was attached to the old IDs. Look first, then write with the service stopped:

```bash
sudo -u cinevia cinevia-server follow-up --data /var/lib/cinevia --file /path/backup-<time>/export.json --probe
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server follow-up --data /var/lib/cinevia --file /path/backup-<time>/export.json \
    --configuration /etc/cinevia/configuration.json
sudo systemctl start cinevia-server
```

The command lists per title what it transfers ("tit-12 (Name) -> tit-40: progress 1, watchlist 1"), and what it
leaves alone and why. It recognizes the files by size and header checksum, only transfers when the name is the same (or when
the old title was confirmed by hand), never overwrites today's progress and leaves today's IDs
as they are. A second run changes nothing.

**Both at once** (a link at the old location and the second disk as a source) is allowed: the same file is then visible
in two ways and is a single title with two locations in the catalog, not a duplicate.

## 11. Security: pairing, tokens, audit

- **TLS certificate:** The self-signed certificate (`<data>/tls/certificate.pem`, key
  `key.pem`) is valid for 825 days. At startup the log says `TLS certificate valid until ...`. From 30
  days before expiry the server warns and re-signs it with the same key, at startup and during
  operation every 12 hours; new connections get the new certificate without a restart (log line
  `TLS certificate renewed, ... key ID unchanged ...`). The key ID that
  clients pinned during pairing stays the same; pairing again is not necessary. Do not delete the key:
  a new one is then created, and every device has to be paired again. The server does not replace a
  certificate of your own (`certificate`/`key` in the configuration); it warns 30
  days in advance and reports an error after expiry. Check the expiry by hand:
  `openssl x509 -enddate -noout -in <data>/tls/certificate.pem`.

- **Pairing:** The code only appears in the log, is valid for 5 minutes and 5 attempts per pairing, and at most 8
  pairings wait at the same time. Per source address the server counts wrong codes and unknown pairing IDs across
  all pairings (10 in 15 minutes) and new requests (20 in 15 minutes). Above that
  it answers this address for 15 minutes with 429 and `Retry-After`; the log says
  `Pairing: <address> locked for 900 s (...)`. The lock only lives in memory; a restart lifts
  it. Once all devices are paired: `"pairingOpen": false`.
- **Away port:** the web interface ("Pairing", `PATCH /api/v2/away`, saved in `away.json`, takes precedence) or `"awayPort": 48443` opens a second port with
  its own connection limits, off by default and only with TLS. It only knows catalog, playback, playback position and lists;
  every other path answers 404. Step by step with the router: [remote-access.md](remote-access.md). Without a token only the redeeming of an invitation answers. A token counts there only if it
  was released for it (invitation or `token create --away`), and then with `read` and `play` at most. Never forward
  `port` in the router.
  - `"awayAddresses": ["name.of-the-router.example"]`: under which names or addresses the line is reachable, with `:port`
    if the router forwards a different port. Needed for invitations.
  - `"awayMbits": 30`: limit for everybody on this port together (0 = none). About 80 % of the upload leaves room for
    the rest of the house.
  - `"awayCheck"`: service that checks from outside whether the router lets the port through (`https://.../v1/check`, source in
    `services/reach-check`). Asked only when somebody presses "Test access" (`POST /api/v2/away/check`); it learns the address of
    the line, the port number and the public key. Default: `https://reach.juergenkoller.software/v1/check`, run by the makers of Cinevia; `""` switches the test off.
  - `"awayPage"`: web page in the invitation link; without it the link opens the app directly (`cinevia://connect`).
- **Invitations:** `POST /api/v2/invitations` (permission `manage`, only at home) returns a link and codes for
  exactly one device. The link is valid for 7 days (`valid_days`), and so is the code of 20 characters in it (`long_code`); the one of 16 characters for
  reading out for 10 minutes. Codes exist only with a public IPv4
  address and one of the ports 48443, 48444, 443, 8443, 50443, 52443, 54443, 58443. The database holds only
  derived keys, but they are enough to redeem an open invitation: treat backups like an access, and after restoring one, withdraw
  the open invitations (a redeemed one can be open again). After 100 wrong attempts in total the short codes are void. Without
  `profile_id` the device gets a profile of its own, so that a guest does not see or change what you have watched. `DELETE /api/v2/devices/{id}` ends an access at once, also a running movie.
  Whoever has the link gets in: send it only to the person it is for.
- **Devices that may more** (`PATCH /api/v2/devices/{id}`, permission `manage`, only for devices paired at home): `"may_invite": true` lets a
  device create invitations (one day, 5 open at most, age rating of the device at most); `"away_allowed": true` lets it fetch an access for
  outside by itself (`POST /api/v2/me/away`). `false` also ends what came from it. Both are in the audit log (`device_released`).
- **Approval:** `PATCH /api/v2/away` with `"approval": true`: devices that redeem an invitation wait for `POST /api/v2/invitations/{id}/approve`.
  Without it the access ends after 7 days; the invitation is used up then and a new one is needed.
- **Token lifetime:** `"tokenRuntimeDays": 180` gives tokens from pairing and renewal an expiry
  (`valid_until` in `GET /api/v2/me`). Without the entry they do not expire. Clients renew with
  `POST /api/v2/me/renew`: a new token with the same permissions; the old one remains valid for 10 minutes and does not renew a second time
  (`409 token_renewed`); revoking one of them also revokes the other.
- **Audit log:** `audit.jsonl` in the data directory (one JSON line per event, readable only by the
  service user). What is kept is what is younger than `auditDays` (default 90) and fits together into
  `auditMegabyte` (default 50); older sections are called `audit-<time>-<lines>.jsonl` and are dropped
  as a whole (section "What the Pi writes"). Read:

  ```bash
  curl -sk -H "Authorization: Bearer $TOKEN" "https://server:8443/api/v2/audit?limit=20"
  ```

  Kinds: `pairing`, `pairing_code_wrong`, `pairing_locked`, `token_created`, `token_renewed`,
  `token_revoked`, `device_removed`, `identity`, `duplicates`, `export`, `cleanup`,
  `job_retried`, `file_moved` (from `server`: a move detected during ingest, section 2).
