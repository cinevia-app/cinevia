---
name: cinevia-installieren
description: Install the Cinevia media server on a Raspberry Pi or Debian/Ubuntu machine over SSH, step by step with the user, including disks, service, pairing and the optional MCP connection. Use when the user asks to install, set up or reinstall Cinevia ("Installiere Cinevia", "set up Cinevia on my Pi").
---

# Install Cinevia (step by step)

You are helping a person install the Cinevia server on a machine in their home network. Many users are
not administrators. Go slowly, explain each step in one sentence, **show every command before you run
it**, and stop to ask whenever a step changes disks, mounts, users or the network.

Any agent can follow this file; it is plain Markdown. If the local MCP server
[cinevia-setup](https://github.com/cinevia-app/cinevia-setup) is connected, use its tools (`rechner_pruefen`, `installieren` with
a dry run first, `koppeln_helfen`, `status`) for the same steps; the rules below apply all the same.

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

- **Already mounted** (e.g. `/mnt/filme`, `/media/<user>/…`): note the path, go on.
- **USB disk not mounted permanently:** propose an `/etc/fstab` line by UUID with `nofail`, show it, wait for
  "yes", then:

  ```bash
  sudo mkdir -p /mnt/filme
  echo 'UUID=<uuid> /mnt/filme <ext4|exfat|ntfs3> defaults,nofail,noatime 0 2' | sudo tee -a /etc/fstab
  sudo mount -a && ls /mnt/filme | head
  ```

- **NAS share:** NFS (`<nas>:/filme /mnt/filme nfs ro,nofail,_netdev 0 0`) or SMB (`cifs` with a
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
sudo bash install.sh                                # asks for the media folder, starts the service
```

If the checksum does not match: **stop**, do not run the script, tell the user.

The installer creates the system user `cinevia`, the service `cinevia-server` (with ffmpeg also
`cinevia-umwandler`), data in `/var/lib/cinevia` and
configuration in `/etc/cinevia`. The service user needs read access to the media folder; if the installer
reports a permission problem, explain it and propose the smallest fix (e.g. adding `cinevia` to the group
that owns the folder) before doing anything.

### Docker

```bash
mkdir -p ~/cinevia && cd ~/cinevia
curl -fsSLO https://raw.githubusercontent.com/cinevia-app/cinevia/main/compose.beispiel.yml
FILME=/mnt/filme docker compose -f compose.beispiel.yml up -d     # image ghcr.io/cinevia-app/cinevia-server
docker compose -f compose.beispiel.yml logs -f                    # pairing code, errors
```

With Docker, Bonjour discovery needs `network_mode: host` (Linux only, see `docs/installation.md`);
otherwise the apps connect by address.

## 4. Check that it runs

```bash
systemctl status cinevia-server --no-pager            # active (running)
journalctl -u cinevia-server -n 40 --no-pager         # key fingerprint, sources, Bonjour
curl -sk https://localhost:8443/api/v1/server  # name, version, fingerprint
```

Tell the user the **fingerprint** from the log; the app shows the same one when pairing. If something
fails, use the `diagnose` MCP tool once connected (step 6) or read the log together.

## 5. Pair the first device

1. Open the Cinevia app (or `https://<host>:8443/web/` in a browser) on the same network.
2. Pick the server (found via Bonjour) or enter `<host>:8443`.
3. The app asks for a **six-digit code**; the server shows it (valid 5 minutes, with the device name):
   `ssh <user>@<host> 'sudo cinevia-server kopplung'` or in the browser at `https://<host>:8443/web/#/kopplung`
   (not logged in there yet: `sudo cinevia-server web-link` gives a one-time link). The user types the code into
   the app, or approves with `sudo cinevia-server kopplung bestaetigen <code>`. An unknown device: do nothing,
   the request expires. Help for the user: <https://juergenkoller.software/en/cinevia/support/#koppeln>.
4. The first paired device may administer the server; later devices only read, play and control.

Then the server scans the films. Large collections take a while; `journalctl -u cinevia-server -f` shows progress.

## 6. Optional: connect the assistant via MCP

Only if the user wants it. Create a token with few rights and add the server, as in
[docs/mcp-einstieg.en.md](../../../docs/mcp-einstieg.en.md):

```bash
ssh <user>@<host> 'sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name assistant --rechte lesen,verwalten'
# verwalten: needed for diagnose and bericht_erstellen; add pflegen only if the user wants catalogue edits
```

Do not paste the token into files inside a repository, and do not repeat it in your summary.

## 7. Optional: better metadata

Cinevia matches titles with Wikidata out of the box. With a free personal TMDB API key, matches and posters
get better: the user creates a key at themoviedb.org and enters it in the web interface (settings).
Each user uses their own key (TMDB terms).

## 8. Finish

Summarise for the user in a few lines: address, service status, media folder, which device is paired,
where the log is (`journalctl -u cinevia-server`), how to update (`sudo bash install.sh` again with a new release,
or the app/MCP update check), and where to get help (<https://juergenkoller.software/en/cinevia/support/>, issues, Discussions,
`bericht_erstellen`). If the assistant is connected via MCP, the prompt `cinevia_einfuehrung` suggests what to do next.

## Never

- Open router ports, set up tunnels or remote access. Cinevia stays in the home network.
- Run downloaded scripts without the checksum check.
- Change disks, mounts, users, groups or the firewall without the user's "yes".
- Print tokens or private keys in your summary.
