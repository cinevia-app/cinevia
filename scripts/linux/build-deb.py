#!/usr/bin/env python3
"""Debian package cinevia_<version>_<arm64|amd64>.deb from an archive of scripts/build-linux.sh.

Usage (build-linux.sh does this per architecture):  python3 -I scripts/linux/build-deb.py dist/cinevia-0.3.0-linux-aarch64.tar.gz

Without dpkg-deb, so that it also builds on the Mac: ar archive with debian-binary, control.tar.gz, data.tar.gz
(all files root:root, fixed time from SOURCE_DATE_EPOCH or that of the archive, so reproducible).

Content: the unpacked archive below /usr/lib/cinevia (binaries with checksums, web/, units, install-server.sh,
update.sh, install.sh, legacy-v1/). The package does not set up the service itself, but runs in postinst the same
install-server.sh as every other way (or update.sh if already installed): one way, one check
(scripts/check-operations.sh). Programs end up below /usr/local as there (the self-update swaps them without
dpkg noticing); an installation under older names moves over on the way. The package mounts no disks (--without-disks);
only install.sh does that on request. remove: services and programs gone, data stays; purge: also data and users.
"""
import gzip, io, os, re, sys, tarfile, time

if len(sys.argv) != 2:
    sys.exit(__doc__)
archive = sys.argv[1]
m = re.match(r"cinevia-(\d[^/]*)-linux-(aarch64|x86_64)\.tar\.gz$", os.path.basename(archive))
if not m:
    sys.exit(f"{archive}: expected cinevia-<version>-linux-<aarch64|x86_64>.tar.gz")
version, arch = m.group(1), m.group(2)
deb_arch = {"aarch64": "arm64", "x86_64": "amd64"}[arch]
# Debian sorts "~" before everything: 1.0.0-rc.1 -> 1.0.0~rc.1 comes before 1.0.0
deb_version = version.replace("-", "~")
mtime = int(os.environ.get("SOURCE_DATE_EPOCH", os.path.getmtime(archive)))
maintainer = os.environ.get("DEB_MAINTAINER", "Cinevia (Juergen Koller Software GmbH) <support@juergenkoller.software>")
target = os.path.join(os.path.dirname(os.path.abspath(archive)), f"cinevia_{deb_version}_{deb_arch}.deb")
BASE = "usr/lib/cinevia"


def info(name, size=0, mode=0o644, kind=tarfile.REGTYPE):
    t = tarfile.TarInfo(name)
    t.size, t.mode, t.type, t.mtime = size, mode, kind, mtime
    t.uid = t.gid = 0
    t.uname = t.gname = "root"
    return t


def tar_gz(entries):
    """entries: list of (name, bytes|None for a folder, mode)"""
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.GNU_FORMAT) as t:
        for name, content, mode in entries:
            if content is None:
                t.addfile(info(name, 0, mode, tarfile.DIRTYPE))
            else:
                t.addfile(info(name, len(content), mode), io.BytesIO(content))
    z = io.BytesIO()
    with gzip.GzipFile(fileobj=z, mode="wb", mtime=mtime, compresslevel=9) as g:
        g.write(raw.getvalue())
    return z.getvalue()


# Data: archive below /usr/lib/cinevia, folders one by one, links and special files rejected
files, folders, size = [], set(), 0
with tarfile.open(archive, "r:gz") as t:
    for e in sorted(t.getmembers(), key=lambda e: e.name):
        parts = e.name.split("/", 1)
        if len(parts) < 2 or not parts[1]:
            continue
        rel = parts[1]
        if ".." in rel.split("/") or rel.startswith("/"):
            sys.exit(f"path not allowed in the archive: {e.name}")
        if e.isdir():
            folders.add(rel)
            continue
        if not e.isfile():
            sys.exit(f"link or special file in the archive: {e.name}")
        content = t.extractfile(e).read()
        size += len(content)
        mode = 0o755 if e.mode & 0o111 else 0o644
        files.append((rel, content, mode))
        p = os.path.dirname(rel)
        while p:
            folders.add(p)
            p = os.path.dirname(p)
for required in ("install-server.sh", "update.sh", f"cinevia-server-linux-{arch}", "linux/common.sh", "linux/cinevia-server.service"):
    if not any(r == required for r, _, _ in files):
        sys.exit(f"{archive}: {required} is missing")
notice = next((d for r, d, _ in files if r == "NOTICE"), b"")

entries = [("./", None, 0o755)]
for p in ["usr", "usr/lib", BASE, "usr/share", "usr/share/doc", "usr/share/doc/cinevia"]:
    entries.append((f"./{p}/", None, 0o755))
for p in sorted(folders):
    entries.append((f"./{BASE}/{p}/", None, 0o755))
for rel, content, mode in files:
    entries.append((f"./{BASE}/{rel}", content, mode))
copyright = (b"Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/\n"
             b"Upstream-Name: cinevia\nSource: https://github.com/cinevia-app/cinevia\n\n"
             b"Files: *\nLicense: Apache-2.0\n On Debian systems the full text is in /usr/share/common-licenses/Apache-2.0;\n"
             b" it is also in /usr/lib/cinevia/LICENSE. Third-party notices: /usr/lib/cinevia/THIRD-PARTY-NOTICES.md\n\n"
             + b"\n".join(b" " + z if z else b" ." for z in notice.splitlines()) + b"\n")
entries.append(("./usr/share/doc/cinevia/copyright", copyright, 0o644))
data_tar = tar_gz(entries)

control = f"""Package: cinevia
Version: {deb_version}
Architecture: {deb_arch}
Maintainer: {maintainer}
Installed-Size: {(size + 1023) // 1024}
Depends: systemd (>= 248), tar, coreutils
Recommends: ffmpeg, curl
Section: video
Priority: optional
Homepage: https://github.com/cinevia-app/cinevia
Description: open media library server for the Raspberry Pi and Linux
 Cinevia catalogs films, Blu-ray and DVD backups and delivers them unchanged via HTTP range
 (Apple app, browser, own clients through an open protocol). Static binary without dependencies,
 runs as a hardened systemd service under the user cinevia. After the installation: open
 https://<host>.local:8443/web/ in the browser. Optionally the converter (audio for TVs, with ffmpeg).
""".encode()

POSTINST = f"""#!/bin/sh
# Cinevia: set up or update the service, with the same scripts as install.sh (docs/installation.md).
set -e
B=/{BASE}
case "$1" in
    configure)
        if [ -f /usr/local/bin/cinevia-server ] && [ ! -L /usr/local/bin/cinevia-server ]; then
            # already installed (package, install.sh or archive): check, swap, restart, otherwise back;
            # an installation with the German names of 1.x moves over on the way
            "$B/update.sh" --from "$B"
        else
            # new, or an installation under the former product name (moves over: users, data, configuration)
            "$B/install-server.sh" --from "$B" --without-disks
        fi
        ;;
esac
exit 0
"""
PRERM = f"""#!/bin/sh
# remove: services and programs gone; configuration, catalog, accesses and users stay (purge removes them).
set -e
case "$1" in
    remove|deconfigure)
        [ -x /{BASE}/install-server.sh ] && /{BASE}/install-server.sh --uninstall || true
        ;;
esac
exit 0
"""
POSTRM = """#!/bin/sh
# purge: also configuration, catalog, accesses, certificate and the service users. Films and <file>.cinevia.json stay.
set -e
case "$1" in
    purge)
        rm -rf /etc/cinevia /var/lib/cinevia /var/lib/cinevia-converter
        for n in cinevia-converter cinevia; do
            if id "$n" >/dev/null 2>&1; then userdel "$n" || true; fi
        done
        ;;
esac
exit 0
"""
control_tar = tar_gz([("./", None, 0o755), ("./control", control, 0o644),
                      ("./postinst", POSTINST.encode(), 0o755), ("./prerm", PRERM.encode(), 0o755),
                      ("./postrm", POSTRM.encode(), 0o755)])


def ar_entry(name, content):
    header = f"{name:<16}{mtime:<12}{0:<6}{0:<6}{'100644':<8}{len(content):<10}`\n".encode()
    assert len(header) == 60
    return header + content + (b"\n" if len(content) % 2 else b"")


deb = b"!<arch>\n" + ar_entry("debian-binary", b"2.0\n") + ar_entry("control.tar.gz", control_tar) + ar_entry("data.tar.gz", data_tar)
with open(target + ".new", "wb") as f:
    f.write(deb)
os.replace(target + ".new", target)
print(f"{os.path.basename(target)}: {len(deb)} bytes, {len(files)} files below /{BASE}")
