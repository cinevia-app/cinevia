#!/usr/bin/env python3
"""Debian-Paket cinevia_<version>_<arm64|amd64>.deb aus einem Archiv von scripts/baue-linux.sh.

Aufruf (baue-linux.sh macht das je Architektur):  python3 -I scripts/linux/baue-deb.py dist/cinevia-0.3.0-linux-aarch64.tar.gz

Ohne dpkg-deb, damit es auch auf dem Mac baut: ar-Archiv mit debian-binary, control.tar.gz, data.tar.gz
(alle Dateien root:root, feste Zeit aus SOURCE_DATE_EPOCH oder der des Archivs, also wiederholbar).

Inhalt: das entpackte Archiv unter /usr/lib/cinevia (Binaries mit Pruefsummen, web/, Units, installieren.sh,
aktualisieren.sh, install.sh). Das Paket richtet den Dienst nicht selbst ein, sondern ruft im postinst dasselbe
installieren.sh wie jeder andere Weg (bzw. aktualisieren.sh, wenn schon installiert): ein Weg, eine Pruefung
(scripts/pruefe-betrieb.sh). Programme landen wie dort unter /usr/local (die Selbstaktualisierung tauscht sie, ohne
dass dpkg es merkt); eine Filmhort-Installation zieht dabei um. Platten haengt das Paket nicht ein (--ohne-platten);
das macht nur install.sh auf Nachfrage. remove: Dienste und Programme weg, Daten bleiben; purge: auch Daten und Nutzer.
"""
import gzip, io, os, re, sys, tarfile, time

if len(sys.argv) != 2:
    sys.exit(__doc__)
archiv = sys.argv[1]
m = re.match(r"cinevia-(\d[^/]*)-linux-(aarch64|x86_64)\.tar\.gz$", os.path.basename(archiv))
if not m:
    sys.exit(f"{archiv}: erwartet cinevia-<version>-linux-<aarch64|x86_64>.tar.gz")
version, arch = m.group(1), m.group(2)
deb_arch = {"aarch64": "arm64", "x86_64": "amd64"}[arch]
# Debian sortiert "~" vor allem: 1.0.0-rc.1 -> 1.0.0~rc.1 liegt vor 1.0.0
deb_version = version.replace("-", "~")
zeit = int(os.environ.get("SOURCE_DATE_EPOCH", os.path.getmtime(archiv)))
betreuer = os.environ.get("DEB_BETREUER", "Cinevia (Juergen Koller Software GmbH) <support@juergenkoller.software>")
ziel = os.path.join(os.path.dirname(os.path.abspath(archiv)), f"cinevia_{deb_version}_{deb_arch}.deb")
BASIS = "usr/lib/cinevia"


def info(name, groesse=0, modus=0o644, art=tarfile.REGTYPE):
    t = tarfile.TarInfo(name)
    t.size, t.mode, t.type, t.mtime = groesse, modus, art, zeit
    t.uid = t.gid = 0
    t.uname = t.gname = "root"
    return t


def tar_gz(eintraege):
    """eintraege: Liste (name, bytes|None fuer Ordner, modus)"""
    roh = io.BytesIO()
    with tarfile.open(fileobj=roh, mode="w", format=tarfile.GNU_FORMAT) as t:
        for name, daten, modus in eintraege:
            if daten is None:
                t.addfile(info(name, 0, modus, tarfile.DIRTYPE))
            else:
                t.addfile(info(name, len(daten), modus), io.BytesIO(daten))
    z = io.BytesIO()
    with gzip.GzipFile(fileobj=z, mode="wb", mtime=zeit, compresslevel=9) as g:
        g.write(roh.getvalue())
    return z.getvalue()


# Daten: Archiv unter /usr/lib/cinevia, Ordner einzeln, Links und Sonderdateien abgelehnt
daten, ordner, groesse = [], set(), 0
with tarfile.open(archiv, "r:gz") as t:
    for e in sorted(t.getmembers(), key=lambda e: e.name):
        teile = e.name.split("/", 1)
        if len(teile) < 2 or not teile[1]:
            continue
        rel = teile[1]
        if ".." in rel.split("/") or rel.startswith("/"):
            sys.exit(f"unerlaubter Pfad im Archiv: {e.name}")
        if e.isdir():
            ordner.add(rel)
            continue
        if not e.isfile():
            sys.exit(f"Link oder Sonderdatei im Archiv: {e.name}")
        inhalt = t.extractfile(e).read()
        groesse += len(inhalt)
        modus = 0o755 if e.mode & 0o111 else 0o644
        daten.append((rel, inhalt, modus))
        p = os.path.dirname(rel)
        while p:
            ordner.add(p)
            p = os.path.dirname(p)
for pflicht in ("installieren.sh", "aktualisieren.sh", f"cinevia-server-linux-{arch}", "linux/gemeinsam.sh", "linux/cinevia-server.service"):
    if not any(r == pflicht for r, _, _ in daten):
        sys.exit(f"{archiv}: {pflicht} fehlt")
lizenz = next((d for r, d, _ in daten if r == "LICENSE"), b"")
hinweis = next((d for r, d, _ in daten if r == "NOTICE"), b"")

eintraege = [("./", None, 0o755)]
for p in ["usr", "usr/lib", BASIS, "usr/share", "usr/share/doc", "usr/share/doc/cinevia"]:
    eintraege.append((f"./{p}/", None, 0o755))
for p in sorted(ordner):
    eintraege.append((f"./{BASIS}/{p}/", None, 0o755))
for rel, inhalt, modus in daten:
    eintraege.append((f"./{BASIS}/{rel}", inhalt, modus))
copyright = (b"Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/\n"
             b"Upstream-Name: cinevia\nSource: https://github.com/cinevia-app/cinevia\n\n"
             b"Files: *\nLicense: Apache-2.0\n On Debian systems the full text is in /usr/share/common-licenses/Apache-2.0;\n"
             b" it is also in /usr/lib/cinevia/LICENSE. Third-party notices: /usr/lib/cinevia/THIRD-PARTY-NOTICES.md\n\n"
             + b"\n".join(b" " + z if z else b" ." for z in hinweis.splitlines()) + b"\n")
eintraege.append(("./usr/share/doc/cinevia/copyright", copyright, 0o644))
data_tar = tar_gz(eintraege)

control = f"""Package: cinevia
Version: {deb_version}
Architecture: {deb_arch}
Maintainer: {betreuer}
Installed-Size: {(groesse + 1023) // 1024}
Depends: systemd (>= 248), tar, coreutils
Recommends: ffmpeg, curl
Section: video
Priority: optional
Homepage: https://github.com/cinevia-app/cinevia
Description: offener Mediathek-Server fuer Raspberry Pi und Linux
 Cinevia katalogisiert Filme, Blu-ray- und DVD-Sicherungen und liefert sie unveraendert per HTTP Range aus
 (Apple-App, Browser, eigene Clients ueber ein offenes Protokoll). Statisches Binary ohne Abhaengigkeiten,
 laeuft als gehaerteter systemd-Dienst unter dem Nutzer cinevia. Nach der Installation: im Browser
 https://<rechner>.local:8443/web/ oeffnen. Optional der Umwandler (Ton fuer Fernseher, mit ffmpeg).
 .
 An open media library server for the Raspberry Pi and Linux.
""".encode()

POSTINST = f"""#!/bin/sh
# Cinevia: Dienst einrichten oder aktualisieren, mit denselben Skripten wie install.sh (docs/installation.md).
set -e
B=/{BASIS}
case "$1" in
    configure)
        if [ -f /usr/local/bin/cinevia-server ] && [ ! -L /usr/local/bin/cinevia-server ]; then
            # schon installiert (Paket, install.sh oder Archiv): pruefen, tauschen, neu starten, sonst zurueck
            "$B/aktualisieren.sh" --von "$B"
        else
            # neu, oder eine Filmhort-Installation (zieht dabei um: Nutzer, Daten, Konfiguration)
            "$B/installieren.sh" --von "$B" --ohne-platten
        fi
        ;;
esac
exit 0
"""
PRERM = f"""#!/bin/sh
# remove: Dienste und Programme weg; Konfiguration, Katalog, Zugaenge und Nutzer bleiben (purge entfernt sie).
set -e
case "$1" in
    remove|deconfigure)
        [ -x /{BASIS}/installieren.sh ] && /{BASIS}/installieren.sh --deinstallieren || true
        ;;
esac
exit 0
"""
POSTRM = """#!/bin/sh
# purge: auch Konfiguration, Katalog, Zugaenge, Zertifikat und die Dienstnutzer. Filme und <datei>.mediathek.json bleiben.
set -e
case "$1" in
    purge)
        rm -rf /etc/cinevia /var/lib/cinevia /var/lib/cinevia-umwandler
        for n in cinevia-umwandler cinevia; do
            if id "$n" >/dev/null 2>&1; then userdel "$n" || true; fi
        done
        ;;
esac
exit 0
"""
control_tar = tar_gz([("./", None, 0o755), ("./control", control, 0o644),
                      ("./postinst", POSTINST.encode(), 0o755), ("./prerm", PRERM.encode(), 0o755),
                      ("./postrm", POSTRM.encode(), 0o755)])


def ar_eintrag(name, daten):
    kopf = f"{name:<16}{zeit:<12}{0:<6}{0:<6}{'100644':<8}{len(daten):<10}`\n".encode()
    assert len(kopf) == 60
    return kopf + daten + (b"\n" if len(daten) % 2 else b"")


deb = b"!<arch>\n" + ar_eintrag("debian-binary", b"2.0\n") + ar_eintrag("control.tar.gz", control_tar) + ar_eintrag("data.tar.gz", data_tar)
with open(ziel + ".neu", "wb") as f:
    f.write(deb)
os.replace(ziel + ".neu", ziel)
print(f"{os.path.basename(ziel)}: {len(deb)} Bytes, {len(daten)} Dateien unter /{BASIS}")
