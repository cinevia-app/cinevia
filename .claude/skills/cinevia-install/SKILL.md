---
name: cinevia-install
description: Install the Cinevia media server on a Raspberry Pi or Debian/Ubuntu machine over SSH, step by step with the user, including disks, service, pairing and the optional MCP connection. Use when the user asks to install, set up or reinstall Cinevia ("install Cinevia", "set up Cinevia on my Pi").
---

# Install Cinevia (step by step)

You are helping a person install the Cinevia server on a machine in their home network. Many users are
not administrators. Go slowly, explain each step in one sentence, **show every command before you run
it**, and stop to ask whenever a step changes disks, mounts, users or the network.

Any agent can follow this file; it is plain Markdown. If the local MCP server
[cinevia-setup](https://github.com/cinevia-app/cinevia-setup) is connected, use its tools (`check_machine`,
`install` with a dry run first, `pair_device`, `status`, `next_steps`) for the same steps; the rules below
apply all the same.

## 0. Ask first

Collect, in one short message:

1. Address of the machine (IP or host name) and the SSH user. Is SSH already working (`ssh user@host`)?
2. Where are the films? (USB disk on the Pi, internal disk, NAS share via NFS/SMB, not copied yet)
3. Install as a **service** (recommended, `install.sh`) or with **Docker**?
4. Which apps will play? (Apple TV, iPhone/iPad, Mac, browser) — only for the final tips.

If SSH does not work yet, help with that first (Raspberry Pi Imager: enable SSH, set user and password)
and stop there until the user can log in.

## 1. Check the system (read only)

```bash
ssh <user>@<host> 'uname -m; . /etc/os-release; echo "$PRETTY_NAME"; free -h | head -2; df -h -x tmpfs; lsblk -f; systemctl --version | head -1'
```

Requirements: `aarch64`/`arm64` or `x86_64`; Raspberry Pi OS 64-bit, Debian 12+ or Ubuntu 22.04+; systemd;
512 MB RAM free; a few hundred MB on the system disk. **Stop** and explain if the system is 32-bit
(`armv7l`): the user needs the 64-bit Raspberry Pi OS.

## 2. Make the films reachable (ask before every change)

Find the folder with the films and confirm it with the user (`ls` of the top level only).

- **Already mounted** (e.g. `/mnt/films`, `/media/<user>/…`): note the path, go on.
- **USB disk not mounted permanently:** propose an `/etc/fstab` line by UUID with `nofail`, show it, wait for
  "yes", then:

  ```bash
  sudo mkdir -p /mnt/films
  echo 'UUID=<uuid> /mnt/films <ext4|exfat|ntfs3> defaults,nofail,noatime 0 2' | sudo tee -a /etc/fstab
  sudo mount -a && ls /mnt/films | head
  ```

- **NAS share:** NFS (`<nas>:/films /mnt/films nfs ro,nofail,_netdev 0 0`) or SMB (`cifs` with a
  credentials file readable only by root). Read-only is enough unless the user wants sidecar files.

**Never** format, repartition, `fsck --repair`, `chown -R` or delete anything on a disk with films.

## 3. Install

### Service (recommended)

```bash
ssh <user>@<host>
cd /tmp
curl -fsSLO https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh
curl -fsSLO https://github.com/cinevia-app/cinevia/releases/latest/download/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS          # must say: install.sh: OK
head -40 install.sh                               # show the user what it does and which options it has
sudo bash install.sh --dry-run --source /mnt/films   # only shows what would happen
sudo bash install.sh --source /mnt/films             # installs and starts the service
```

If the checksum does not match: **stop**, do not run the script, tell the user.

Useful options of `install.sh`:

| Option | Effect |
|---|---|
| `--source DIR` | folder with films (repeatable); without it the installer asks, empty = choose later in the browser |
| `--dry-run` | only show what would happen (also without root) |
| `--non-interactive` | no questions (also without a terminal) |
| `--pairing-wait SECONDS` | wait this long for the first device and show its pairing code (default 300 with a terminal, otherwise 0) |
| `--url ADDRESS` | place of the release (default: newest on GitHub) |
| `--port PORT` | TCP port instead of 8443 (passed on to `scripts/install-server.sh`) |

The installer creates the system user `cinevia`, the service `cinevia-server` (with ffmpeg also
`cinevia-converter`), data in `/var/lib/cinevia` and configuration in `/etc/cinevia/configuration.json`.
An installation under older names moves over on the way. The service user needs read access to the media
folder; if the installer reports a permission problem, explain it and propose the smallest fix (e.g. adding
`cinevia` to the group that owns the folder) before doing anything.

### Docker

```bash
mkdir -p ~/cinevia && cd ~/cinevia
curl -fsSLO https://raw.githubusercontent.com/cinevia-app/cinevia/main/compose.example.yml
FILMS=/mnt/films docker compose -f compose.example.yml up -d     # image ghcr.io/cinevia-app/cinevia-server
docker compose -f compose.example.yml logs -f                    # pairing code, errors
```

With Docker, Bonjour discovery needs `network_mode: host` (Linux only, see `docs/installation.md`);
otherwise the apps connect by address.

## 4. Check that it runs

```bash
systemctl status cinevia-server --no-pager            # active (running)
journalctl -u cinevia-server -n 40 --no-pager         # key fingerprint, sources, Bonjour
curl -sk https://localhost:8443/api/v2/server          # name, version, fingerprint
sudo cinevia-server diagnose                          # all checks in one list (exit 2 on problems)
```

Tell the user the **fingerprint** from the log; the app shows the same one when pairing. If something
fails, read `sudo cinevia-server diagnose --json` together, or use the `diagnose` MCP tool once connected
(step 6).

## 5. Pair the first device

1. Open the Cinevia app (or `https://<host>:8443/web/` in a browser) on the same network.
2. Pick the server (found via Bonjour) or enter `<host>:8443`.
3. The app asks for a **six-digit code**; the server shows it (valid 5 minutes, with the device name and an
   identifier): `ssh <user>@<host> 'sudo cinevia-server pairing show'` (`--wait` waits up to 5 minutes for the
   device) or in the browser at `https://<host>:8443/web/#/pairing` (not logged in there yet:
   `sudo cinevia-server web-link` gives a one-time link). The user compares the identifier with the one on
   the device and types the code into the app, or approves with `sudo cinevia-server pairing confirm <code>`.
   An unknown device: do nothing, the request expires. Help for the user:
   <https://juergenkoller.software/en/cinevia/support/#koppeln>. <!-- language-check: german-data (anchor of the external support page) -->
4. The first paired device may administer the server; later devices only read, play and control.

Then the server scans the films. Large collections take a while; `journalctl -u cinevia-server -f` shows progress.

## 6. Optional: connect the assistant via MCP

Only if the user wants it. Create a token with few permissions and add the server, as in
[docs/mcp-clients.md](../../../docs/mcp-clients.md):

```bash
ssh <user>@<host> 'sudo -u cinevia cinevia-server token create --data /var/lib/cinevia --name assistant --permissions read,control,manage'
# control: start and pause films on paired devices; manage: diagnose and create_report; add maintain only if the user wants catalog edits
```

Do not paste the token into files inside a repository, and do not repeat it in your summary.

## 7. Optional: better metadata

Cinevia matches titles with Wikidata out of the box. With a free personal TMDB API key, matches and posters
get better: the user creates a key at themoviedb.org and enters it in the web interface (settings).
Each user uses their own key (TMDB terms).

## 8. Finish

Summarize for the user in a few lines: address, service status, media folder, which device is paired,
where the log is (`journalctl -u cinevia-server`), how to update (the web interface or the MCP tool
`check_update`, or `sudo bash install.sh` again with a new release), and where to get help
(<https://juergenkoller.software/en/cinevia/support/>, issues, Discussions, `create_report`). If the assistant
is connected via MCP, the prompt `cinevia_introduction` suggests what to do next.

## Never

- Open router ports, set up tunnels or remote access. Cinevia stays in the home network.
- Run downloaded scripts without the checksum check.
- Change disks, mounts, users, groups or the firewall without the user's "yes".
- Print tokens or private keys in your summary.
