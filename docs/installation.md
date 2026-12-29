# Installing Cinevia

German version: [installation.de.md](installation.de.md). Operation in detail (disks, backups, converter, hardening):
[operations.md](operations.md).

Cinevia runs on a Raspberry Pi (4 or 5, **64-bit** OS) or any machine with Debian, Ubuntu or Raspberry Pi OS on arm64
(aarch64) or amd64 (x86_64). It needs systemd (248 or newer), about 200 MB of space and your films as files (`.mkv`,
`.mp4`, `.m2ts`, disc images `.iso`/`.img`, DVD and Blu-ray folders) on a local or network disk. The optional
converter (audio for TVs, DVDs) also needs `ffmpeg`.

Three ways, same result:

| Way | for | Command |
|---|---|---|
| **install.sh** | most people, also on the Pi | `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh \| sudo bash` |
| **Debian package** | managing with `apt` | `sudo apt install ./cinevia_<version>_arm64.deb` (or `_amd64`) |
| **Docker** | NAS, Docker hosts, no systemd | `FILMS=/srv/films docker compose -f compose.example.yml up -d` |

## 1. With install.sh

```bash
curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash
```

Prefer to read scripts first: download, read, then run (`curl -fsSLO .../install.sh`, `less install.sh`,
`sudo bash install.sh`). From an unpacked archive: `sudo ./install.sh`.

The script

1. checks the system (Linux with systemd, 64-bit, space, tools) and stops with a clear message if something is missing;
2. downloads the archive for this machine and verifies it against `SHA256SUMS`;
3. asks for the folder with your films (you may leave it empty: attached disks are mounted under
   `/srv/cinevia/<name>` and you pick folders in the browser);
4. sets up the system user `cinevia` and the hardened service `cinevia-server` (with `ffmpeg` also the converter service),
   configuration in `/etc/cinevia`, data in `/var/lib/cinevia`, a daily backup to the disk;
5. shows the address for the browser and waits up to five minutes for the first device: open the Cinevia app and pick
   the server, and the **pairing code** you enter on the device appears here.

Useful options: `--source /srv/films` (no question), `--non-interactive`, `--port 8443`,
`--without-converter`, `--without-disks`, `--dry-run`. All of them: `sudo ./install.sh --help`. The German option
names of 1.x still work.

## 2. With the Debian package

```bash
sudo apt install ./cinevia_<version>_arm64.deb
```

The package puts the archive into `/usr/lib/cinevia` and runs the same `install-server.sh` as install.sh (for a newer
package `update.sh`, which rolls back if the new version does not answer). It mounts no disks and asks nothing;
pick folders in the browser. `sudo apt remove cinevia` removes services and programs and keeps data;
`sudo apt purge cinevia` also removes configuration, catalog, access tokens and the service users. Your films are
never touched.

## 3. With Docker

```bash
FILMS=/srv/films docker compose -f compose.example.yml up -d
docker compose -f compose.example.yml logs -f
```

`compose.example.yml` uses the image `ghcr.io/cinevia-app/cinevia-server` (arm64 and amd64). Data lives in the volume
`cinevia_data` (container path `/data`), films are mounted read-only at `/films`. For the app to find the server by itself (Bonjour) the
container needs `network_mode: host` (Linux only); otherwise enter the address in the app. Build yourself with
`docker compose up -d` and `docker-compose.yml` from the source tree.

## Afterwards: set up and pair

1. Open `https://<host>.local:8443/web/` in a browser on the same network (or the numeric address install.sh shows).
   Accept the certificate warning once: the server created its own certificate; the app checks its key when pairing.
2. Create your login, choose the folders with your films. The catalog fills in the background.
3. Open the Cinevia app on Apple TV, iPhone, iPad or Mac, pick the server, tap "Pair" and enter the code. Where to
   find the code: next section.

## Pairing a device

The app asks for a six-digit code. The server shows it, not the app, for five minutes, together with the device name
("Living room", "iPhone"). Three ways to get it:

1. **In the browser:** `https://<host>.local:8443/web/#/pairing` (the app's "Open server page" button leads there).
   The code is shown in large digits, with "Approve": a newer app then pairs itself. The page shows codes only to a
   browser with the `manage` permission, such as the one you set it up with. If this browser is not signed in
   yet: run `sudo cinevia-server web-link` on the server and open the link (15 minutes, once) in the browser.
2. **In a terminal on the server:** `sudo cinevia-server pairing show` shows device, code and time left
   (`sudo cinevia-server pairing show --wait` waits until a device asks). Approve instead of typing:
   `sudo cinevia-server pairing confirm 381204`.
3. **Via AI (MCP):** the tool `pending_pairings` names code and device. It is off by default because the code is
   enough to pair; turn it on with `"mcpPairing": true` in `/etc/cinevia/configuration.json` and
   `sudo systemctl restart cinevia-server`.

A device you do not know? Do nothing; the request expires after five minutes. `sudo cinevia-server diagnose` also
mentions a waiting pairing (without the code).

## Updating

The server checks for new versions itself and installs them after you confirm in the browser (signed, with rollback).
By hand: unpack the new archive and run `sudo ./update.sh`, or install the newer .deb.
From 1.x to 2.0 the update also renames the installed files to their English names
([operations.md](operations.md), section 3); nothing to do beforehand. Docker: the data path in the container is now
`/data` and the variable `FILME` is now `FILMS`; keep an existing volume with `DATA_VOLUME=cinevia_daten`. <!-- language-check: german-data -->

### From Filmhort to Cinevia <!-- language-check: german-data -->

Until December 2026 the server was called Filmhort (`filmhort-server`, `/var/lib/filmhort`). Such a server **cannot** <!-- language-check: german-data -->
update itself to Cinevia; run install.sh or the .deb once. This stops the old service, renames the user `filmhort` to <!-- language-check: german-data -->
`cinevia` (same id, so permissions on your disks still fit), moves `/var/lib/filmhort`, `/var/lib/filmhort-umwandler` <!-- language-check: german-data -->
and `/etc/filmhort` (leaving a link) and carries over your drop-ins. Logins, pairings, playback positions and the <!-- language-check: german-data -->
certificate stay: paired devices notice nothing, and the app finds the server under both Bonjour names
(`_cinevia._tcp`, `_filmhort._tcp`). Disks under `/srv/filmhort/<name>` and backups in `.filmhort-sicherung` stay <!-- language-check: german-data -->
where they are. Docker: keep the old volume with `DATA_VOLUME=filmhort_daten`. <!-- language-check: german-data -->

## Uninstalling

`sudo ./install.sh --uninstall` from the archive (keeps data; `--delete-data` removes it too), or
`sudo apt remove cinevia` / `purge` for the package.

## Help via MCP (for you and your AI)

Cinevia includes an MCP server (`https://<host>:8443/mcp`, [protocol/mcp.md](../protocol/mcp.md)). Connect your AI
(Claude, Codex, Copilot ...) and it can help with setup, operation and errors:

```bash
claude mcp add --transport http cinevia https://<host>:8443/mcp --header "Authorization: Bearer <token>"
```

Create the token on the machine (`control` for starting films, `maintain` for matches and jobs, `manage` for the tools below):
`sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name AI --permissions read,control,maintain,manage`.

- **Getting started:** tool **`status`** (overview and next steps, permission `read`), prompts
  **`cinevia_introduction`** and **`cinevia_troubleshooting`** (selectable in the client, in Claude Code as
  `/mcp__cinevia__cinevia_introduction`; argument `language`), tool **`help`** with instructions from installation and pairing
  to watching away from home and backing up discs (also as resources `cinevia://help/{topic}`).
- **`list_devices`, `start_playback`, `control_playback`**: what is playing where, start and control films; the app must be open.
  More: [mcp-getting-started.md](mcp-getting-started.md).
- **`diagnose`**: system, service, folders and permissions, network and Bonjour, storage, recent log warnings, each
  with an assessment and the next step. No secrets (no tokens, keys or pairing codes).
- **`create_report`**: a ready bug report as text for a GitHub issue (version, system, diagnosis, log excerpt),
  without tokens, without user names in paths, host names and addresses shortened. Read it before you post it.
- **`pending_pairings`**: devices that want to pair right now, with their code ("show me the waiting pairing"). Off by
  default (section "Pairing a device").

If the service does not run (then MCP does not answer either), the same on the machine: `sudo cinevia-server diagnose`
or `sudo cinevia-server diagnose --report`.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| install.sh stops: architecture `armv7l` is not supported | 32-bit OS on the Pi: install Raspberry Pi OS **64-bit**. |
| Browser cannot find `<host>.local` | Use the numeric address (install.sh shows it, or `hostname -I`). |
| Title list stays empty | Folder not readable for `cinevia`: `sudo cinevia-server diagnose` names it; mount the disk under `/srv` or grant access. |
| App does not find the server | Same network? Bonjour in a container only with `network_mode: host`; otherwise enter the address. |
| Service does not start | `journalctl -u cinevia-server -n 50`, `sudo cinevia-server diagnose`. |

Report bugs at <https://github.com/cinevia-app/cinevia/issues> with the output of `create_report`
(or `cinevia-server diagnose --report`).
