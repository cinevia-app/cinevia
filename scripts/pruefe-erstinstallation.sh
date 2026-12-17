#!/bin/bash
# Prueft die Erstinstallation fuer Kunden Ende zu Ende ohne root, ohne systemd und ohne Docker (macOS
# oder Linux, auch in der CI): installieren.sh ohne Argumente unter einer Wurzel, mit einer
# angesteckten Platte aus einer lsblk-Attrappe; dann der echte Server so gestartet, wie ihn die Unit
# startet (eigene Konfiguration, Daten unter /var/lib, TLS mit selbst erzeugtem Zertifikat), und die
# Einrichtung so, wie sie der Web-Client macht: Stand offen, erster Zugang, Laufwerke mit Vorschlag,
# Quelle uebernehmen, Katalog, Kopplungscode, Stand fertig, Neustart behaelt die Quelle. Unter Linux
# dazu der Umwandler ohne ffmpeg: laeuft weiter und sagt, was fehlt.
# Zuletzt "Pi kaputt" (Server-Sitzung 38): Sicherung auf der Platte, neue Karte (neue Wurzel), Platte
# umgesteckt, installieren.sh --wiederherstellen; danach Zugang, Kopplung, Quelle, Fortschritt,
# Merkliste, Einstellungen und Schluessel wie vorher (mit protokoll-pruefen S68, wenn gebaut).
#
#   scripts/pruefe-erstinstallation.sh [SERVER [UMWANDLER [PRUEFEN]]]
#       Standard .build/debug/cinevia-server, .build/debug/cinevia-umwandler (swift build) und
#       pruefen/.build/debug/protokoll-pruefen (cd pruefen && swift build; fehlt es, ohne S68)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
UMWANDLER=${2:-.build/debug/cinevia-umwandler}
PRUEFEN=${3:-pruefen/.build/debug/protokoll-pruefen}
[ -x "$SERVER" ] || { echo "Server fehlt: $SERVER (swift build)" >&2; exit 2; }
W=$(mktemp -d "${TMPDIR:-/tmp}/pruefe-erst.XXXXXX")
PID="" UPID=""
aufraeumen() {
    [ -n "$UPID" ] && kill "$UPID" 2>/dev/null
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    wait 2>/dev/null || true
    rm -rf "$W"
}
trap aufraeumen EXIT
FEHLER=0
ok() { printf 'ok   %s\n' "$*"; }
falsch() { printf 'FEHL %s\n' "$*"; FEHLER=1; }
pruefe() { local text=$1; shift; if "$@"; then ok "$text"; else falsch "$text"; fi; }
feld() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }

case "$(uname -m)" in arm64|aarch64) ARCH=aarch64 ;; *) ARCH=x86_64 ;; esac
DIST=$W/dist; mkdir -p "$DIST/web"
for p in cinevia-server cinevia-umwandler; do
    # der Server-Platzhalter "spricht" sd_notify wie der echte (installieren.sh sucht den Text aus Systemd.bereit)
    printf '#!/bin/sh\n# meldet sich beim Watchdog (sd_notify)\necho 0.0.0-probe\n' > "$DIST/$p-linux-$ARCH"
    (cd "$DIST" && shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256")
done
echo '<!doctype html><title>Probe</title>' > "$DIST/web/index.html"
(cd "$DIST" && shasum -a 256 web/index.html > web.sha256)

# Pi mit SD-Karte (System), einer angesteckten Platte "Filme", einem vom Desktop eingehaengten Stick
# und einer kleinen FAT-Partition, die nicht in Frage kommt
cat > "$W/lsblk" <<'LSBLK'
NAME="mmcblk0" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="63864569856"
NAME="mmcblk0p1" TYPE="part" FSTYPE="vfat" UUID="4EF5-6F55" LABEL="bootfs" MOUNTPOINT="/boot/firmware" PKNAME="mmcblk0" SIZE="536870912"
NAME="mmcblk0p2" TYPE="part" FSTYPE="ext4" UUID="ce208fd3-38a8-424a-87a2-cd44114eb820" LABEL="rootfs" MOUNTPOINT="/" PKNAME="mmcblk0" SIZE="63327698944"
NAME="sda" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="2000398934016"
NAME="sda1" TYPE="part" FSTYPE="ext4" UUID="0b5c8a3e-1111-4a2b-9c3d-123456789abc" LABEL="Filme" MOUNTPOINT="" PKNAME="sda" SIZE="2000397795328"
NAME="sdb" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="64023257088"
NAME="sdb1" TYPE="part" FSTYPE="exfat" UUID="1234-ABCD" LABEL="USB Stick" MOUNTPOINT="/media/pi/USB Stick" PKNAME="sdb" SIZE="64022208512"
NAME="sdc" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="1031798784"
NAME="sdc1" TYPE="part" FSTYPE="vfat" UUID="AAAA-0001" LABEL="KLEIN" MOUNTPOINT="" PKNAME="sdc" SIZE="1030750208"
NAME="sdd" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="4000787030016"
NAME="sdd1" TYPE="part" FSTYPE="ntfs" UUID="5E1A2B3C4D5E6F70" LABEL="" MOUNTPOINT="" PKNAME="sdd" SIZE="4000785960960"
LSBLK

# ---------------------------------------------------------------- Installation ohne Argumente
R=$W/wurzel
scripts/installieren.sh --wurzel "$R" --von "$DIST" --lsblk-datei "$W/lsblk" > "$W/installieren.log" 2>&1 \
    && ok "installieren.sh ohne Argumente" || { falsch "installieren.sh ohne Argumente"; cat "$W/installieren.log"; }
pruefe "Konfiguration ohne Quelle, Port 8443, Web-Ordner" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["quellen"]==[] and k["port"]==8443 and k["webOrdner"].endswith("/web"), k' \
    "$R/etc/cinevia/konfiguration.json"
pruefe "Umwandler mit installiert (Binary lag daneben)" test -f "$R/etc/systemd/system/cinevia-umwandler.service"
pruefe "kein quellen.conf ohne --quelle" test ! -e "$R/etc/systemd/system/cinevia-server.service.d/quellen.conf"
pruefe "Watchdog-Drop-in fuer ein Binary mit sd_notify" grep -qx 'WatchdogSec=60' "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
pruefe "Unit gibt die Plattenorte frei" grep -qx 'ReadWritePaths=-/srv -/mnt -/media -/run/media' "$R/etc/systemd/system/cinevia-server.service"
pruefe "fstab: Platte Filme nach /srv/cinevia/Filme" grep -qx 'UUID=0b5c8a3e-1111-4a2b-9c3d-123456789abc /srv/cinevia/Filme ext4 defaults,nofail,noatime,x-systemd.device-timeout=10s 0 0' "$R/etc/fstab"
pruefe "fstab: NTFS ohne Namen mit ntfs3 und Rechten fuer cinevia" grep -qx 'UUID=5E1A2B3C4D5E6F70 /srv/cinevia/platte-5E1A2B3C ntfs3 defaults,nofail,noatime,x-systemd.device-timeout=10s,uid=cinevia,gid=cinevia,umask=0002 0 0' "$R/etc/fstab"
pruefe "fstab: nichts von System, Stick und kleiner Partition" test "$(grep -c '^UUID=' "$R/etc/fstab")" = 2
pruefe "Hinweis auf den Stick unter /media" grep -q 'Hinweis: /media/pi/USB Stick haengt der Desktop ein' "$W/installieren.log"
pruefe "Sicherung taeglich 03:30 auf die Platte, nicht auf die Karte" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["sicherungOrdner"]=="/srv/cinevia/Filme/.cinevia-sicherung" and k["sicherungTaeglich"]=="03:30", k' \
    "$R/etc/cinevia/konfiguration.json"
pruefe "Sicherungsordner auf der Platte angelegt" test -d "$R/srv/cinevia/Filme/.cinevia-sicherung"
pruefe "Schluss nennt die Adresse im Browser" grep -q "https://$(hostname).local:8443/web/" "$W/installieren.log"
scripts/installieren.sh --wurzel "$R" --von "$DIST" --lsblk-datei "$W/lsblk" > /dev/null 2>&1
pruefe "zweiter Lauf traegt keine Platte doppelt ein" test "$(grep -c '^UUID=' "$R/etc/fstab")" = 2
pruefe "installieren --probe zeigt die Platten" bash -c \
    "scripts/installieren.sh --probe --von '$DIST' --lsblk-datei '$W/lsblk' 2>&1 | grep -q '/srv/cinevia/Filme ext4'"

# ---------------------------------------------------------------- Erststart wie die Unit
# Die Platte: ein Ordner mit Filmen, ueber einrichtungSuchorte gezeigt (am Pi waere es der Einhaengepunkt)
PLATTE=$W/platte
mkdir -p "$PLATTE/Filme/Neu" "$PLATTE/Musik"
printf 'x' > "$PLATTE/Filme/Erster Film (2001).mkv"
# eine echte kleine MP4 (24 KB), damit ein Titel entsteht (Fortschritt und Merkliste fuer "Pi kaputt")
cp FilmhortKern/Tests/FilmhortKernTests/Fuzzdaten/klein.mp4 "$PLATTE/Filme/Neu/Zweiter Film (2002).mp4"
printf 'x' > "$PLATTE/Musik/lied.mp3"
python3 -I - "$R/etc/cinevia/konfiguration.json" "$PLATTE" "$R" <<'PY'
import json, sys
k = json.load(open(sys.argv[1])); k["einrichtungSuchorte"] = [sys.argv[2]]; k["webOrdner"] = sys.argv[3] + k["webOrdner"]
k["sicherungOrdner"] = sys.argv[3] + k["sicherungOrdner"]
json.dump(k, open(sys.argv[1], "w"), indent=2)
PY
DATEN=$R/var/lib/cinevia
KONFDATEI=$R/etc/cinevia/konfiguration.json
PORT=48996
U="https://127.0.0.1:$PORT/api/v1"
# Wie installieren.sh beim Start: ein Token nur fuer den Umwandler
"$SERVER" token anlegen --daten "$DATEN" --name "Umwandler probe" --rechte lesen,abspielen,umwandeln 2>/dev/null | sed -n 2p > "$W/umwandler.token"
starte() {
    "$SERVER" starten --daten "$DATEN" --konfiguration "$KONFDATEI" \
        --port "$PORT" --adresse 127.0.0.1 --ohne-bonjour >>"$W/server.log" 2>&1 &
    PID=$!
    for _ in $(seq 1 80); do curl -ks -m 2 "$U/gesundheit" >/dev/null 2>&1 && return 0; sleep 0.25; done
    return 1
}
anfrage() { # anfrage METHODE PFAD [JSON] -> Koerper; Status in $W/status
    local m=$1 p=$2 j=${3:-}
    local args=(-ks -m 10 -o "$W/koerper" -w '%{http_code}' -X "$m")
    [ -n "${TOKEN:-}" ] && args+=(-H "Authorization: Bearer $TOKEN")
    [ -n "$j" ] && args+=(-H 'Content-Type: application/json' --data "$j")
    curl "${args[@]}" "$U$p" > "$W/status" || echo 000 > "$W/status"
    cat "$W/koerper"
}
status() { cat "$W/status"; }

pruefe "Server startet mit der erzeugten Konfiguration, TLS selbst erzeugt" starte
pruefe "Zertifikat im Datenordner angelegt" test -n "$(find "$DATEN" -name 'zertifikat*.pem' | head -1)"
pruefe "Log nennt die Adresse zum Einrichten" grep -q "/web/" "$W/server.log"
pruefe "Log: noch keine Quelle" grep -q "Noch keine Quelle" "$W/server.log"
TOKEN=""
pruefe "/gesundheit: einrichtung offen (Umwandler-Token zaehlt nicht)" test "$(anfrage GET /gesundheit | feld 'd["einrichtung"]')" = offen
pruefe "/server: einrichtung offen" test "$(anfrage GET /server | feld 'd["einrichtung"]')" = offen
pruefe "/web/ liefert den Web-Client" bash -c "curl -ks -m 5 https://127.0.0.1:$PORT/web/ | grep -q doctype"

ERG=$(anfrage POST /einrichtung '{"name": "Browser"}')
pruefe "POST /einrichtung: 201 mit Token und verwalten" bash -c "[ '$(status)' = 201 ] && echo '$ERG' | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d[\"token\"] and \"verwalten\" in d[\"rechte\"]'"
TOKEN=$(echo "$ERG" | feld 'd["token"]' 2>/dev/null || true)
SAVED=$TOKEN; TOKEN=""
anfrage POST /einrichtung '{"name": "Zweiter"}' >/dev/null
pruefe "zweites POST /einrichtung: 409 schon_eingerichtet" bash -c "[ '$(status)' = 409 ] && grep -q schon_eingerichtet '$W/koerper'"
pruefe "/gesundheit: einrichtung fertig" test "$(anfrage GET /gesundheit | feld 'd["einrichtung"]')" = fertig
TOKEN=$SAVED

LW=$(anfrage GET /einrichtung/laufwerke)
pruefe "Laufwerke: die Platte mit Vorschlag Filme (2 Videos)" bash -c "echo '$LW' | python3 -I -c '
import json,sys; d=json.load(sys.stdin); p=sys.argv[1]
w=[x for x in d[\"eintraege\"] if x[\"pfad\"]==p]; assert w, d
v={x[\"pfad\"]: x[\"videos\"] for x in w[0][\"vorschlaege\"]}; assert v.get(p+\"/Filme\")==2 and p+\"/Musik\" not in v, v' '$PLATTE'"
anfrage POST /quellen '{"pfad": "Filme"}' >/dev/null
pruefe "POST /quellen relativ: 400" test "$(status)" = 400
Q=$(anfrage POST /quellen "{\"pfad\": \"$PLATTE/Filme\"}")
pruefe "POST /quellen: 201, entfernbar" bash -c "[ '$(status)' = 201 ] && echo '$Q' | grep -q '\"entfernbar\":true'"
QID=$(echo "$Q" | feld 'd["id"]' 2>/dev/null || true)
DATEIEN=0
for _ in $(seq 1 60); do
    DATEIEN=$(anfrage GET "/quellen/$QID" | feld 'd.get("dateien", 0)' 2>/dev/null || echo 0)
    [ "$DATEIEN" = 2 ] && break; sleep 0.5
done
pruefe "Quelle sofort eingelesen: 2 Dateien" test "$DATEIEN" = 2
pruefe "quellen.json im Datenordner" grep -q "$PLATTE/Filme" "$DATEN/quellen.json"

TOKEN=""
PAIRING=$(anfrage POST /pairing '{"geraet_name": "Fernseher", "geraet_art": "tv", "plattform": "tvos"}' | feld 'd["id"]' 2>/dev/null || true)
TOKEN=$SAVED
pruefe "GET /pairing zeigt die wartende Kopplung mit Code" bash -c "[ \"\$(curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/pairing | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(len(d[\"eintraege\"][0][\"code\"]))')\" = 6 ]"
# Der Fernseher bestaetigt mit dem Code, den die Seite zeigt: jetzt gekoppelt (fuer "Pi kaputt" unten)
CODE=$(anfrage GET /pairing | feld 'd["eintraege"][0]["code"]' 2>/dev/null || true)
TOKEN=""
TV=$(anfrage POST "/pairing/$PAIRING/bestaetigen" "{\"code\": \"$CODE\"}" | feld 'd["token"]' 2>/dev/null || true)
TOKEN=$SAVED
pruefe "Fernseher gekoppelt (Token aus dem Code)" test -n "$TV"

kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""
pruefe "Neustart" starte
pruefe "nach Neustart: Quelle noch da, einrichtung fertig" bash -c "[ \"\$(curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/quellen | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)[\"eintraege\"]))')\" = 1 ] && curl -ks -m 5 $U/gesundheit | grep -q '\"einrichtung\":\"fertig\"'"

# ---------------------------------------------------------------- Pi kaputt: neue Karte, alte Platte
# Stand anlegen wie im Alltag: Fortschritt, Merkliste, eine Einstellung; dann sichern wie die Nacht um 03:30
# Titel entstehen am Ende des Einlesens (nach dem Neustart laeuft es noch): darauf warten
TID=""
for _ in $(seq 1 120); do
    TID=$(anfrage GET /titel | feld 'd["eintraege"][0]["id"]' 2>/dev/null || true)
    [ -n "$TID" ] && break; sleep 0.25
done
pruefe "ein Titel aus der echten MP4" test -n "$TID"
JETZT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
anfrage PUT "/fortschritt/$TID" "{\"position\": 1234.5, \"dauer\": 6000, \"geaendert_am\": \"$JETZT\"}" >/dev/null
pruefe "Fortschritt gesetzt ($TID)" test "$(status)" = 200 || true
[ "$(status)" = 200 ] || echo "     Status $(status): $(head -c 300 "$W/koerper")"
anfrage PUT "/listen/merkliste/$TID" >/dev/null
pruefe "Merkliste gesetzt" grep -qE '^20[01]$' "$W/status"
grep -qE '^20[01]$' "$W/status" || echo "     Status $(status): $(head -c 300 "$W/koerper")"
anfrage PATCH /einstellungen '{"umwandlung_nachtfenster": "23:00-06:30"}' >/dev/null
pruefe "Einstellung gesetzt" test "$(status)" = 200
SPKI_VORHER=$(curl -ks -m 5 "$U/server" | feld 'd["schluessel_fingerabdruck"]' 2>/dev/null || true)
S68=0
if [ -x "$PRUEFEN" ]; then
    S68=1
    "$PRUEFEN" --url "https://127.0.0.1:$PORT" --unsicher --token "$SAVED" --nur S68 --stand "$W/stand.json" --still > "$W/s68-vorher.log" 2>&1
    pruefe "S68: Stand gemerkt" test -s "$W/stand.json"
else
    echo "--   S68 uebersprungen: $PRUEFEN fehlt (cd pruefen && swift build)"
fi
SICH=$R/srv/cinevia/Filme/.cinevia-sicherung
pruefe "sichern auf die Platte (wie taeglich)" "$SERVER" sichern --daten "$DATEN" --konfiguration "$KONFDATEI" --nach "$SICH" > "$W/sichern.log" 2>&1
pruefe "Stand mit quellen.json, zugang.sqlite und tls" bash -c "S=\$(ls -d '$SICH'/sicherung-* | tail -1); test -f \"\$S/quellen.json\" && test -f \"\$S/zugang.sqlite\" && test -d \"\$S/tls\""
kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""

# Neue Karte: frische Wurzel; die Platte wird umgesteckt (Ordner wandert mit). Das Archiv enthaelt hier den
# echten Server dieses Rechners, damit installieren.sh ihn zum Wiederherstellen aufrufen kann.
R2=$W/wurzel-neu
mkdir -p "$R2/srv/cinevia"
mv "$R/srv/cinevia/Filme" "$R2/srv/cinevia/Filme"
DIST2=$W/dist-echt; mkdir -p "$DIST2/web"
cp "$SERVER" "$DIST2/cinevia-server-linux-$ARCH"
cp "$DIST/cinevia-umwandler-linux-$ARCH" "$DIST/web/index.html" "$DIST2/" 2>/dev/null; mv "$DIST2/index.html" "$DIST2/web/"
(cd "$DIST2" && for p in cinevia-server cinevia-umwandler; do shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256"; done && shasum -a 256 web/index.html > web.sha256)
scripts/installieren.sh --wurzel "$R2" --von "$DIST2" --lsblk-datei "$W/lsblk" > "$W/neu1.log" 2>&1 \
    && ok "neue Karte: installieren.sh ohne Argumente" || { falsch "neue Karte: installieren.sh"; cat "$W/neu1.log"; }
pruefe "neue Karte: Hinweis auf die Sicherung der Platte" grep -q "sudo ./installieren.sh --wiederherstellen" "$W/neu1.log"
scripts/installieren.sh --wurzel "$R2" --von "$DIST2" --lsblk-datei "$W/lsblk" --wiederherstellen > "$W/neu2.log" 2>&1 \
    && ok "installieren.sh --wiederherstellen" || { falsch "installieren.sh --wiederherstellen"; cat "$W/neu2.log"; }
pruefe "Wiederherstellen: Pruefsummen in Ordnung, Stand von der Platte" grep -q "Pruefsummen in Ordnung" "$W/neu2.log"
python3 -I - "$R2/etc/cinevia/konfiguration.json" "$PLATTE" "$R2" <<'PY'
import json, sys
k = json.load(open(sys.argv[1])); k["einrichtungSuchorte"] = [sys.argv[2]]; k["webOrdner"] = sys.argv[3] + k["webOrdner"]
k["sicherungOrdner"] = sys.argv[3] + k["sicherungOrdner"]
json.dump(k, open(sys.argv[1], "w"), indent=2)
PY
DATEN=$R2/var/lib/cinevia KONFDATEI=$R2/etc/cinevia/konfiguration.json
pruefe "neue Karte: Server startet" starte
pruefe "Log: wiederhergestellt aus der Sicherung" grep -q "Wiederhergestellt am .* aus der Sicherung vom" "$W/server.log"
pruefe "einrichtung fertig, kein neuer Zugang noetig" bash -c "curl -ks -m 5 $U/gesundheit | grep -q '\"einrichtung\":\"fertig\"'"
pruefe "derselbe Schluessel: gekoppelte Geraete pinnen weiter" test "$(curl -ks -m 5 "$U/server" | feld 'd["schluessel_fingerabdruck"]' 2>/dev/null)" = "$SPKI_VORHER"
pruefe "Browser-Zugang gilt weiter" test "$(anfrage GET /ich | feld 'd["name"]' 2>/dev/null)" = Browser
TOKEN=$TV
pruefe "Fernseher bleibt gekoppelt (sein Token gilt)" test "$(anfrage GET /ich >/dev/null; status)" = 200
TOKEN=$SAVED
pruefe "Quelle aus dem Browser wieder da" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/quellen | grep -q '$PLATTE/Filme'"
pruefe "Fortschritt wieder da" test "$(anfrage GET "/fortschritt/$TID" | feld 'd["position"]' 2>/dev/null)" = 1234.5
pruefe "Web-Client: sicherung_wiederhergestellt in /einstellungen" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/einstellungen | python3 -I -c 'import json,sys; w=json.load(sys.stdin)[\"sicherung_wiederhergestellt\"]; assert w[\"stand\"] <= w[\"am\"] and w[\"version\"], w'"
if [ "$S68" = 1 ]; then
    "$PRUEFEN" --url "https://127.0.0.1:$PORT" --unsicher --token "$SAVED" --nur S68 --stand "$W/stand.json" > "$W/s68.log" 2>&1
    pruefe "S68: Stand wie vor der Sicherung" grep -q "^ok   S68" "$W/s68.log"
    grep -q "^ok   S68" "$W/s68.log" || cat "$W/s68.log"
fi

# ---------------------------------------------------------------- Umwandler ohne ffmpeg (nur Linux: macOS kann glaetten)
if [ "$(uname -s)" = Linux ] && [ -x "$UMWANDLER" ] && [ -s "$W/umwandler.token" ]; then
    SPKI=$(sed -n 's/.*Schluessel-Kennung (SPKI SHA-256): //p' "$W/server.log" | tail -1)
    mkdir -p "$W/leer"
    PATH="$W/leer:/usr/bin:/bin" "$UMWANDLER" dienen --server "https://127.0.0.1:$PORT" --token-datei "$W/umwandler.token" \
        ${SPKI:+--schluessel "$SPKI"} --ffmpeg "$W/leer/ffmpeg" \
        --arbeitsordner "$W/arbeit" > "$W/umwandler.log" 2>&1 &
    UPID=$!
    for _ in $(seq 1 20); do grep -q "ffmpeg fehlt" "$W/umwandler.log" && break; sleep 0.25; done
    sleep 1
    pruefe "Umwandler ohne ffmpeg: Meldung mit apt install" grep -q "sudo apt install ffmpeg" "$W/umwandler.log"
    pruefe "Umwandler ohne ffmpeg laeuft weiter" kill -0 "$UPID"
else
    echo "--   Umwandler ohne ffmpeg: nur unter Linux (macOS kann glaetten)"
fi

if [ "$FEHLER" != 0 ]; then echo "--- server.log"; tail -30 "$W/server.log"; fi
[ "$FEHLER" = 0 ] && echo "Erstinstallation: alles bestanden" || echo "Erstinstallation: Fehler"
exit "$FEHLER"
