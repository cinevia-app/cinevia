#!/bin/bash
# Prueft installieren.sh und aktualisieren.sh ohne root und ohne systemd (macOS oder Linux, auch in der CI):
# Probelauf, Installation unter einer Wurzel, zweiter Lauf behaelt die Konfiguration, Start des Servers
# mit der erzeugten konfiguration.json, Aktualisieren und Zurueck, Deinstallation.
#
#   scripts/pruefe-betrieb.sh [SERVER]   SERVER: ausfuehrbarer Server fuer diesen Rechner
#                                        (Standard .build/debug/cinevia-server, sonst ohne Startprobe)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
W=$(mktemp -d "${TMPDIR:-/tmp}/pruefe-betrieb.XXXXXX")
PID=""
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$W"' EXIT
FEHLER=0
ok() { printf 'ok   %s\n' "$*"; }
falsch() { printf 'FEHL %s\n' "$*"; FEHLER=1; }
pruefe() { local text=$1; shift; if "$@"; then ok "$text"; else falsch "$text"; fi; }
modus() { if stat -c %a "$1" >/dev/null 2>&1; then stat -c %a "$1"; else stat -f %Lp "$1"; fi; }

case "$(uname -m)" in arm64|aarch64) ARCH=aarch64 ;; *) ARCH=x86_64 ;; esac
if [ -f dist/cinevia-server-linux-$ARCH ] && [ -f dist/cinevia-umwandler-linux-$ARCH ]; then
    DIST=dist
else
    # ohne gebautes dist/: Platzhalter mit Pruefsummen (die Skripte pruefen nur Dateien)
    DIST=$W/dist; mkdir -p "$DIST/web"
    for p in cinevia-server cinevia-umwandler; do
        printf '#!/bin/sh\necho 0.0.0-probe\n' > "$DIST/$p-linux-$ARCH"
        (cd "$DIST" && shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256")
    done
    echo '<!doctype html>' > "$DIST/web/index.html"
    (cd "$DIST" && shasum -a 256 web/index.html > web.sha256)
fi
echo "dist: $DIST ($ARCH)"

if command -v shellcheck >/dev/null; then
    pruefe "shellcheck" shellcheck -S warning -x -P SCRIPTDIR install.sh scripts/installieren.sh scripts/aktualisieren.sh scripts/linux/gemeinsam.sh scripts/pruefe-betrieb.sh scripts/freigabe-probe.sh
fi

R=$W/wurzel Q="$W/fil me"
mkdir -p "$Q"
pruefe "installieren --probe aendert nichts" bash -c "scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --umwandler >/dev/null && [ ! -e '$R' ]"
pruefe "installieren --probe: umwandler.env mit --port" bash -c "scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --port 48443 --umwandler 2>&1 | grep -q 'SERVER=https://127.0.0.1:48443$'"
pruefe "installieren --wurzel" bash -c "scripts/installieren.sh --wurzel '$R' --von '$DIST' --quelle '$Q' --port 48991 --umwandler --server https://pi:48991 --schluessel abc= --quelle-mount /mnt/filme >$W/log1 2>&1"
for f in usr/local/bin/cinevia-server usr/local/bin/cinevia-umwandler usr/local/share/cinevia/web/index.html \
         etc/cinevia/konfiguration.json etc/cinevia/umwandler.env etc/systemd/system/cinevia-server.service \
         etc/systemd/system/cinevia-umwandler.service etc/systemd/system/cinevia-server.service.d/quellen.conf \
         etc/systemd/system/cinevia-aktualisieren.path etc/systemd/system/cinevia-aktualisieren.service \
         usr/local/share/cinevia/werkzeug/aktualisieren.sh usr/local/share/cinevia/werkzeug/linux/gemeinsam.sh; do
    pruefe "da: /$f" test -f "$R/$f"
done
pruefe "Server ausfuehrbar (755)" test "$(modus "$R/usr/local/bin/cinevia-server")" = 755
pruefe "Helfer der Selbstaktualisierung ausfuehrbar (755)" test "$(modus "$R/usr/local/share/cinevia/werkzeug/aktualisieren.sh")" = 755
pruefe "Helfer startet aktualisieren.sh --auftrag" grep -q '^ExecStart=/usr/local/share/cinevia/werkzeug/aktualisieren.sh --auftrag /var/lib/cinevia/aktualisierung$' "$R/etc/systemd/system/cinevia-aktualisieren.service"
pruefe "Pfad-Unit wartet auf auftrag.json" grep -q '^PathExists=/var/lib/cinevia/aktualisierung/auftrag.json$' "$R/etc/systemd/system/cinevia-aktualisieren.path"
pruefe "konfiguration.json 640" test "$(modus "$R/etc/cinevia/konfiguration.json")" = 640
pruefe "/etc/cinevia 750" test "$(modus "$R/etc/cinevia")" = 750
pruefe "umwandler.env 600" test "$(modus "$R/etc/cinevia/umwandler.env")" = 600
pruefe "Konfiguration ist JSON mit Quelle und Port" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["quellen"]==[sys.argv[2]] and k["port"]==48991, k' "$R/etc/cinevia/konfiguration.json" "$Q"
pruefe "Drop-in nennt die Quelle (mit Leerzeichen in Anfuehrungszeichen)" grep -qx "ReadWritePaths=\"-$Q\"" "$R/etc/systemd/system/cinevia-server.service.d/quellen.conf"
pruefe "umwandler.env mit Server und Schluessel" grep -q '^OPTIONEN=--schluessel abc= --quelle-mount /mnt/filme$' "$R/etc/cinevia/umwandler.env"
if grep -aq 'meldet sich beim Watchdog (sd_notify)' "$DIST/cinevia-server-linux-$ARCH"; then
    pruefe "Watchdog-Drop-in fuer ein Binary mit sd_notify" test -f "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
else
    pruefe "kein Watchdog-Drop-in fuer ein Binary ohne sd_notify (aeltere Fassung)" test ! -e "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
fi
pruefe "Unit startet mit /etc-Konfiguration und /var/lib" grep -q '^ExecStart=/usr/local/bin/cinevia-server starten --daten /var/lib/cinevia --konfiguration /etc/cinevia/konfiguration.json$' "$R/etc/systemd/system/cinevia-server.service"

echo '{"quellen": [], "port": 48992}' > "$W/eigene.json"; cp "$W/eigene.json" "$R/etc/cinevia/konfiguration.json"
R3=$W/wurzel3
pruefe "installieren --wurzel ohne --server: umwandler.env mit --port" bash -c "scripts/installieren.sh --wurzel '$R3' --von '$DIST' --quelle '$Q' --port 48443 --umwandler >/dev/null 2>&1 && grep -qx 'SERVER=https://127.0.0.1:48443' '$R3/etc/cinevia/umwandler.env'"
# Server-Sitzung 59: Sicherung in einen beliebigen Ordner; ausserhalb von /srv, /mnt, /media Drop-in mit ReadWritePaths
R4=$W/wurzel4
pruefe "installieren --sicherung-nach /data/s --staende 14: Konfiguration und Drop-in" bash -c "scripts/installieren.sh --wurzel '$R4' --von '$DIST' --quelle '$Q' --ohne-platten --ohne-umwandler --sicherung-nach /data/s --staende 14 >/dev/null 2>&1 && grep -q '\"sicherungOrdner\": \"/data/s\"' '$R4/etc/cinevia/konfiguration.json' && grep -q '\"sicherungBehalten\": 14' '$R4/etc/cinevia/konfiguration.json' && grep -qx 'ReadWritePaths=\"-/data/s\"' '$R4/etc/systemd/system/cinevia-server.service.d/sicherung.conf' && [ -d '$R4/data/s' ]"
R5=$W/wurzel5
pruefe "installieren --sicherung-nach unter /mnt: kein Drop-in noetig" bash -c "scripts/installieren.sh --wurzel '$R5' --von '$DIST' --quelle '$Q' --ohne-platten --ohne-umwandler --sicherung-nach /mnt/raid/film-sicherung/filmhort-sicherung >/dev/null 2>&1 && grep -q '/mnt/raid/film-sicherung/filmhort-sicherung' '$R5/etc/cinevia/konfiguration.json' && [ ! -f '$R5/etc/systemd/system/cinevia-server.service.d/sicherung.conf' ]"
pruefe "installieren --staende 0 bricht ab" bash -c "! scripts/installieren.sh --probe --von '$DIST' --staende 0 >/dev/null 2>&1"
pruefe "installieren --sicherung-nach relativ bricht ab" bash -c "! scripts/installieren.sh --probe --von '$DIST' --sicherung-nach raid >/dev/null 2>&1"
# Kennungen wie am Pi (Lauf 60, Server-Sitzung 67): /etc/passwd und /etc/group belegen 984 bis 999 ausser 997 und 996;
# redis eines Containers laeuft als 997 (nur als Prozess sichtbar), postgres besitzt Dateien als 996 (nur unter /mnt).
# useradd --system haette 997/996 vergeben; erwartet 983 und 982. Ohne den Blick auf die Dateien waere es 996.
ST=$W/kennungen; mkdir -p "$ST/bin" "$ST/mnt"
cat > "$ST/bin/getent" <<'STUB'
#!/bin/bash
case $1 in passwd|group) printf 'root:x:0:0\n'; for k in 984 985 986 987 988 989 990 991 992 993 994 995 998 999; do printf 'sys%s:x:%s:%s\n' "$k" "$k" "$k"; done; printf 'medien:x:1000:1000\n' ;; *) exit 2 ;; esac
STUB
cat > "$ST/bin/ps" <<'STUB'
#!/bin/bash
[ "$*" = "-e -o uid= -o gid=" ] && { printf '    0     0\n  997   998\n'; exit 0; }
[ "$*" = "-e -o uid=,pid=,cgroup=,comm=" ] && { printf '  997  8030 0::/system.slice/docker-93b.scope redis-server\n  997  8100 0::/system.slice/cinevia-server.service cinevia-server\n'; exit 0; }
exec /bin/ps "$@"
STUB
cat > "$ST/bin/id" <<'STUB'
#!/bin/bash
if [ -n "${KENNUNG_VORHANDEN:-}" ]; then case $* in cinevia|cinevia-umwandler) exit 0 ;; "-u cinevia") echo 997; exit 0 ;; "-u cinevia-umwandler") echo 996; exit 0 ;; esac; fi
case $* in cinevia|cinevia-umwandler) exit 1 ;; esac
exec /usr/bin/id "$@"
STUB
cat > "$ST/bin/timeout" <<'STUB'
#!/bin/bash
shift; [ "$1" = find ] && { printf '996\n996\n1000\n1000\n'; exit 0; }
exec "$@"
STUB
chmod +x "$ST/bin/"*
pruefe "installieren --probe: freie Kennungen 983/982 neben einem Container (Prozess 997, Dateien 996)" bash -c "aus=\$(PATH='$ST/bin':\$PATH FILMHORT_KENNUNG_ORDNER='$ST/mnt' scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --umwandler 2>&1) && grep -q -- '--uid 983 --gid cinevia ' <<< \"\$aus\" && grep -q -- '--uid 982 --gid cinevia-umwandler ' <<< \"\$aus\" && grep -q -- 'groupadd --system --gid 983 cinevia\$' <<< \"\$aus\""
pruefe "installieren --probe: ohne Blick auf die Dateien waere es 996 (Gegenprobe)" bash -c "PATH='$ST/bin':\$PATH FILMHORT_KENNUNG_ORDNER='$ST/gibt-es-nicht' scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --ohne-umwandler 2>&1 | grep -q -- '--uid 996 --gid cinevia '"
pruefe "installieren --probe: vorhandener Nutzer mit fremdem Prozess unter seiner Kennung warnt (nur redis, nicht cinevia-server)" bash -c "aus=\$(KENNUNG_VORHANDEN=1 PATH='$ST/bin':\$PATH FILMHORT_KENNUNG_ORDNER='$ST/mnt' scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --ohne-umwandler 2>&1) && grep -q 'Kennung 997 von cinevia laufen auch fremde Prozesse (8030 redis-server)' <<< \"\$aus\" && ! grep -q -- 'useradd' <<< \"\$aus\""
# Server-Sitzung 61: Umzug eines Handstarts (--daten-von): Stand uebernehmen, alter Ordner unveraendert
H=$W/handstart; R6=$W/wurzel6
mkdir -p "$H/tls" "$H/bilder" "$H/untertitel/dat-1" "$H/aktualisierung" "$H/web" "$H/sicherungen/sicherung-x"
for f in katalog.sqlite katalog.sqlite-wal zugang.sqlite abgleich.sqlite einstellungen.json audit.jsonl tls/zertifikat.pem tls/schluessel.pem \
    bilder/Q1.png untertitel/dat-1/3.vtt aktualisierung/kanal-vertrauen.json aktualisierung/auftrag.json web/index.html \
    sicherungen/sicherung-x/stand.json server.sperre katalog.sqlite-shm konfiguration.json; do
    printf 'inhalt von %s, Quelle %s\n' "$f" "$Q" > "$H/$f"
done
printf 'start=2026-11-14T16:07:15Z pid=%s\n' 999999 > "$H/laeuft"
chmod 600 "$H/tls/schluessel.pem" "$H/zugang.sqlite"
printf 'alt\nmh1_probe_umwandler\n' > "$W/umwandler-token.txt"
summe() { (cd "$1" && find . -type f -exec shasum -a 256 {} + | sort -k2); }
summe "$H" > "$W/handstart.vorher"
pruefe "installieren --daten-von --probe aendert nichts und zeigt kein Token" bash -c "aus=\$(scripts/installieren.sh --probe --von '$DIST' --quelle '$Q' --umwandler --daten-von '$H' --umwandler-token-von '$W/umwandler-token.txt' 2>&1) && [ ! -e '$R6' ] && grep -q 'katalog.sqlite' <<< \"\$aus\" && ! grep -q mh1_probe <<< \"\$aus\""
pruefe "installieren --wurzel --daten-von" bash -c "scripts/installieren.sh --wurzel '$R6' --von '$DIST' --quelle '$Q' --port 48994 --umwandler --daten-von '$H' --umwandler-token-von '$W/umwandler-token.txt' >$W/umzug.log 2>&1"
D6=$R6/var/lib/cinevia
uebernommen() { local f; for f in "$@"; do cmp -s "$H/$f" "$D6/$f" || { echo "     fehlt oder anders: $f"; return 1; }; done; }
pruefe "Umzug: Katalog mit WAL, Zugaenge, Abgleich, Einstellungen, Audit" uebernommen katalog.sqlite katalog.sqlite-wal zugang.sqlite abgleich.sqlite einstellungen.json audit.jsonl
pruefe "Umzug: Zertifikat, Bilder, erkannte Untertitel, Kanalvertrauen" uebernommen tls/zertifikat.pem tls/schluessel.pem bilder/Q1.png untertitel/dat-1/3.vtt aktualisierung/kanal-vertrauen.json
pruefe "Umzug: Marke, Sperre, -shm, web, Sicherungen, Auftrag der Aktualisierung und konfiguration.json bleiben zurueck" bash -c "for f in laeuft server.sperre katalog.sqlite-shm web sicherungen aktualisierung/auftrag.json konfiguration.json; do [ ! -e '$D6'/\$f ] || exit 1; done"
pruefe "Umzug: Schluessel und Zugaenge behalten ihre Rechte (600), tls 700" bash -c "[ \"\$(modus() { stat -c %a \"\$1\" 2>/dev/null || stat -f %Lp \"\$1\"; }; modus '$D6/tls/schluessel.pem')\" = 600 ] && [ \"\$(stat -c %a '$D6/zugang.sqlite' 2>/dev/null || stat -f %Lp '$D6/zugang.sqlite')\" = 600 ] && [ \"\$(stat -c %a '$D6/tls' 2>/dev/null || stat -f %Lp '$D6/tls')\" = 700 ]"
pruefe "Umzug: neue konfiguration.json mit Quelle und Port, die alte zum Nachlesen daneben (640)" bash -c "grep -q '\"port\": 48994' '$R6/etc/cinevia/konfiguration.json' && cmp -s '$H/konfiguration.json' '$R6/etc/cinevia/konfiguration.handstart.json' && [ \"\$(stat -c %a '$R6/etc/cinevia/konfiguration.handstart.json' 2>/dev/null || stat -f %Lp '$R6/etc/cinevia/konfiguration.handstart.json')\" = 640 ]"
pruefe "Umzug: Token des Umwandlers ist die letzte Zeile, Modus 600" bash -c "[ \"\$(cat '$R6/etc/cinevia/umwandler.token')\" = mh1_probe_umwandler ] && [ \"\$(stat -c %a '$R6/etc/cinevia/umwandler.token' 2>/dev/null || stat -f %Lp '$R6/etc/cinevia/umwandler.token')\" = 600 ]"
pruefe "Umzug: Token steht nicht in der Ausgabe" bash -c "! grep -q mh1_probe '$W/umzug.log'"
pruefe "Umzug: alte Marke ohne Prozess nur als Warnung, Quelle im Katalog gefunden" bash -c "grep -q 'endete nicht sauber' '$W/umzug.log' && ! grep -q 'kommt im uebernommenen Katalog nicht vor' '$W/umzug.log'"
pruefe "Umzug: alter Ordner unveraendert" bash -c "$(declare -f summe); summe '$H' | cmp -s - '$W/handstart.vorher'"
pruefe "Umzug ein zweites Mal bricht ab und laesst den Stand stehen" bash -c "printf neuer > '$D6/audit.jsonl'; ! scripts/installieren.sh --wurzel '$R6' --von '$DIST' --quelle '$Q' --daten-von '$H' >$W/umzug2.log 2>&1 && grep -q 'nur in ein leeres Datenverzeichnis' '$W/umzug2.log' && [ \"\$(cat '$D6/audit.jsonl')\" = neuer ]"
# ein Prozess, der wie der Handstart aussieht (Aufruf mit "starten"), und seine Marke
printf '#!/bin/sh\nsleep 300\n' > "$W/handstart-server"; chmod 755 "$W/handstart-server"
"$W/handstart-server" starten --daten "$H" 2>/dev/null & SCHLAEFER=$!
printf 'start=2026-11-14T16:07:15Z pid=%s\n' "$SCHLAEFER" > "$H/laeuft"
pruefe "Umzug bricht ab, solange der alte Server laeuft (nichts angelegt)" bash -c "! scripts/installieren.sh --wurzel '$W/wurzel7' --von '$DIST' --quelle '$Q' --daten-von '$H' >$W/umzug3.log 2>&1 && grep -q 'laeuft noch (PID $SCHLAEFER' '$W/umzug3.log' && [ ! -e '$W/wurzel7/var/lib/cinevia/katalog.sqlite' ] && [ ! -e '$W/wurzel7/usr' ]"
# endet das sh mit seinem sleep schon nach pkill, scheitert kill: unter set -e kein Grund zum Abbruch (CI 31880)
pkill -P "$SCHLAEFER" 2>/dev/null || true; kill "$SCHLAEFER" 2>/dev/null || true; wait "$SCHLAEFER" 2>/dev/null || true
rm -f "$H/laeuft"
pruefe "Umzug: fremde Quelle wird gemeldet" bash -c "scripts/installieren.sh --wurzel '$W/wurzel8' --von '$DIST' --quelle /ganz/woanders --ohne-umwandler --daten-von '$H' 2>&1 | grep -q 'Quelle /ganz/woanders kommt im uebernommenen Katalog nicht vor'"
pruefe "--daten-von ohne Katalog, relativ, mit --wiederherstellen oder --ohne-server bricht ab" bash -c "! scripts/installieren.sh --probe --von '$DIST' --daten-von '$W' >/dev/null 2>&1 && ! scripts/installieren.sh --probe --von '$DIST' --daten-von handstart >/dev/null 2>&1 && ! scripts/installieren.sh --probe --von '$DIST' --daten-von '$H' --wiederherstellen >/dev/null 2>&1 && ! scripts/installieren.sh --probe --von '$DIST' --daten-von '$H' --ohne-server --umwandler --server https://pi:8443 >/dev/null 2>&1"
pruefe "--umwandler-token-von ohne Datei oder mit leerer letzter Zeile bricht ab" bash -c "printf 'mh1_x\n\n' > '$W/leer.txt'; ! scripts/installieren.sh --probe --von '$DIST' --umwandler-token-von '$W/fehlt.txt' >/dev/null 2>&1 && ! scripts/installieren.sh --probe --von '$DIST' --umwandler-token-von '$W/leer.txt' >/dev/null 2>&1"
pruefe "zweiter Lauf behaelt die Konfiguration" bash -c "scripts/installieren.sh --wurzel '$R' --von '$DIST' --quelle /anders >/dev/null && cmp -s '$W/eigene.json' '$R/etc/cinevia/konfiguration.json'"

if [ -x "$SERVER" ]; then
    # erzeugte Konfiguration mit dem echten Server laden (Wurzel neu, damit die Datei wie erzeugt ist)
    R2=$W/wurzel2
    scripts/installieren.sh --wurzel "$R2" --von "$DIST" --quelle "$Q" --port 48993 >/dev/null 2>&1
    "$SERVER" starten --daten "$R2/var/lib/cinevia" --konfiguration "$R2/etc/cinevia/konfiguration.json" \
        --ohne-tls --ohne-bonjour --adresse 127.0.0.1 >"$W/server.log" 2>&1 &
    PID=$!
    ANTWORT=""
    for _ in $(seq 1 40); do
        ANTWORT=$(curl -s -m 2 http://127.0.0.1:48993/api/v1/server 2>/dev/null || true)
        [ -n "$ANTWORT" ] && break; sleep 0.25
    done
    pruefe "Server startet mit der erzeugten konfiguration.json (Port 48993)" grep -q software <<< "$ANTWORT"
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    pruefe "Server beobachtet die Quelle (Log)" grep -q "Beobachter: 1 Ordner" "$W/server.log"
    # Umzug Ende zu Ende (Server-Sitzung 61): Handstart mit dem echten Server, dann als Dienst-Verzeichnis starten;
    # das Token gilt weiter und der Schluessel des Zertifikats ist derselbe (Geraete bleiben gekoppelt)
    HE=$W/handstart-echt; R9=$W/wurzel9; QE=$W/quelle-echt; mkdir -p "$HE" "$QE"
    # eine Datei, damit der Katalog den Pfad der Quelle kennt; kein Film, also kein Titel und kein Abgleich im Netz
    printf 'kein Film\n' > "$QE/notiz.txt"
    warte_auf() { for _ in $(seq 1 80); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.25; done; return 1; }
    "$SERVER" starten --quelle "$QE" --daten "$HE" --port 48995 --ohne-bonjour --adresse 127.0.0.1 >"$W/handstart.log" 2>&1 &
    PID=$!
    warte_auf " laeuft: " "$W/handstart.log" || true
    warte_auf "Katalog: 1 Dateien" "$W/handstart.log" || true
    UMZUG_TOKEN=$("$SERVER" token anlegen --daten "$HE" --name Umzug --rechte lesen 2>/dev/null | sed -n 2p)
    SPKI_ALT=$(sed -n 's/^Schluessel-Kennung (SPKI SHA-256): //p' "$W/handstart.log" | tail -1)
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    pruefe "Umzug echt: Handstart lief, Token und Schluessel-Kennung da, Marke nach dem Ende weg" bash -c "[ -n '$UMZUG_TOKEN' ] && [ -n '$SPKI_ALT' ] && [ ! -e '$HE/laeuft' ]"
    pruefe "Umzug echt: installieren --daten-von" bash -c "scripts/installieren.sh --wurzel '$R9' --von '$DIST' --quelle '$QE' --port 48996 --ohne-umwandler --daten-von '$HE' >$W/umzug-echt.log 2>&1 && ! grep -q '^Warnung' '$W/umzug-echt.log' || { cat '$W/umzug-echt.log'; exit 1; }"
    "$SERVER" starten --daten "$R9/var/lib/cinevia" --konfiguration "$R9/etc/cinevia/konfiguration.json" \
        --ohne-bonjour --adresse 127.0.0.1 >"$W/umzug-server.log" 2>&1 &
    PID=$!
    warte_auf " laeuft: " "$W/umzug-server.log" || true
    warte_auf "Katalog: 1 Dateien" "$W/umzug-server.log" || true
    STATUS=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $UMZUG_TOKEN" https://127.0.0.1:48996/api/v1/titel 2>/dev/null || true)
    OHNE=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' https://127.0.0.1:48996/api/v1/titel 2>/dev/null || true)
    SPKI_NEU=$(sed -n 's/^Schluessel-Kennung (SPKI SHA-256): //p' "$W/umzug-server.log" | tail -1)
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    pruefe "Umzug echt: das Token des Handstarts gilt am umgezogenen Server (200, ohne Token 401)" test "$STATUS/$OHNE" = 200/401
    pruefe "Umzug echt: gleiche Schluessel-Kennung, kein neues Zertifikat" test -n "$SPKI_NEU" -a "$SPKI_NEU" = "$SPKI_ALT"
    pruefe "Umzug echt: Katalog uebernommen, nicht neu angelegt" bash -c "! grep -q 'Einrichtung offen' '$W/umzug-server.log' && grep -q 'Katalog: 1 Dateien (0 neu' '$W/umzug-server.log'"
else
    echo "--   Startprobe uebersprungen: $SERVER fehlt (swift build)"
fi

pruefe "aktualisieren --probe" bash -c "scripts/aktualisieren.sh --probe --wurzel '$R' --von '$DIST' >/dev/null"
pruefe "aktualisieren --wurzel legt .alt an" bash -c "scripts/aktualisieren.sh --wurzel '$R' --von '$DIST' >/dev/null && test -f '$R/usr/local/bin/cinevia-server.alt' && test -f '$R/usr/local/bin/cinevia-umwandler.alt'"
cp "$DIST/cinevia-server-linux-$ARCH" "$W/falsch"; echo x >> "$W/falsch"
mkdir -p "$W/falsch-dist"; cp "$W/falsch" "$W/falsch-dist/cinevia-server-linux-$ARCH"; cp "$DIST/cinevia-server-linux-$ARCH.sha256" "$W/falsch-dist/"
pruefe "aktualisieren lehnt falsche Pruefsumme ab" bash -c "! scripts/aktualisieren.sh --wurzel '$R' --von '$W/falsch-dist' --nur server >/dev/null 2>&1 && cmp -s '$DIST/cinevia-server-linux-$ARCH' '$R/usr/local/bin/cinevia-server'"
mkdir -p "$W/auftrag-link" && ln -sf /etc/hosts "$W/auftrag-link/auftrag.json"
pruefe "Helfer folgt keinem Link als auftrag.json" bash -c "aus=\$(scripts/aktualisieren.sh --wurzel '$R' --auftrag '$W/auftrag-link' 2>&1) && exit 1; grep -q 'ist ein Link' <<< \"\$aus\""
pruefe "aktualisieren --sha256 ohne --nur abgelehnt" bash -c "! scripts/aktualisieren.sh --wurzel '$R' --von '$DIST' --sha256 00 >/dev/null 2>&1"
echo neu > "$R/usr/local/bin/cinevia-server.alt"
pruefe "aktualisieren --zurueck tauscht .alt ein" bash -c "scripts/aktualisieren.sh --wurzel '$R' --zurueck --nur server >/dev/null && grep -qx neu '$R/usr/local/bin/cinevia-server' && cmp -s '$DIST/cinevia-server-linux-$ARCH' '$R/usr/local/bin/cinevia-server.alt'"

pruefe "deinstallieren behaelt Konfiguration und Daten" bash -c "scripts/installieren.sh --wurzel '$R' --deinstallieren >/dev/null && [ ! -e '$R/usr/local/bin/cinevia-server' ] && [ ! -e '$R/etc/systemd/system/cinevia-server.service' ] && [ ! -e '$R/usr/local/share/cinevia' ] && [ -f '$R/etc/cinevia/konfiguration.json' ] && [ -d '$R/var/lib/cinevia' ]"
pruefe "deinstallieren --daten-loeschen entfernt alles" bash -c "scripts/installieren.sh --wurzel '$R' --deinstallieren --daten-loeschen >/dev/null && [ ! -e '$R/etc/cinevia' ] && [ ! -e '$R/var/lib/cinevia' ] && [ ! -e '$R/var/lib/cinevia-umwandler' ]"
pruefe "Quelle unberuehrt" test -d "$Q"

# install.sh (Server-Sitzung 77): Archiv holen (hier file://), gegen SHA256SUMS pruefen, installieren.sh aus dem Archiv
REL=$W/veroeffentlichung; BAU=$W/archivbau/cinevia-0.0.0-linux-$ARCH
mkdir -p "$REL" "$BAU"
cp -R "$DIST"/cinevia-server-linux-$ARCH* "$DIST"/cinevia-umwandler-linux-$ARCH* "$DIST/web" "$DIST/web.sha256" "$BAU/"
cp scripts/installieren.sh scripts/aktualisieren.sh install.sh "$BAU/" && cp -R scripts/linux "$BAU/linux"
(cd "$W/archivbau" && COPYFILE_DISABLE=1 tar -czf "$REL/cinevia-0.0.0-linux-$ARCH.tar.gz" "cinevia-0.0.0-linux-$ARCH")
(cd "$REL" && shasum -a 256 "cinevia-0.0.0-linux-$ARCH.tar.gz" > SHA256SUMS)
pruefe "install.sh: laedt, prueft die Summe und ruft installieren.sh aus dem Archiv" bash -c "aus=\$(./install.sh --probe --ohne-fragen --url 'file://$REL' --quelle '$Q' 2>&1) && grep -q 'Pruefsumme ok: cinevia-0.0.0-linux-$ARCH.tar.gz' <<< \"\$aus\" && grep -q 'cinevia-0.0.0-linux-$ARCH/installieren.sh' <<< \"\$aus\" && grep -q 'ReadWritePaths' <<< \"\$aus\" && grep -q 'Probelauf: nichts geaendert' <<< \"\$aus\""
cp -R "$REL" "$W/falsch-rel"; echo x >> "$W/falsch-rel/cinevia-0.0.0-linux-$ARCH.tar.gz"
pruefe "install.sh: falsche Pruefsumme bricht ab, vor installieren.sh" bash -c "aus=\$(./install.sh --probe --ohne-fragen --url 'file://$W/falsch-rel' 2>&1) && exit 1; grep -q 'Pruefsumme von cinevia-0.0.0-linux-$ARCH.tar.gz falsch' <<< \"\$aus\" && ! grep -q '== Installieren' <<< \"\$aus\""
pruefe "install.sh --archiv mit SHA256SUMS daneben" bash -c "./install.sh --probe --ohne-fragen --archiv '$REL/cinevia-0.0.0-linux-$ARCH.tar.gz' 2>&1 | grep -q 'Probelauf: nichts geaendert'"
pruefe "install.sh --von dist aus dem Quellbaum" bash -c "./install.sh --probe --ohne-fragen --von '$DIST' --quelle '$Q' 2>&1 | grep -q 'Probelauf: nichts geaendert'"

# Debian-Paket aus demselben Archiv (scripts/linux/baue-deb.py): Aufbau, Steuerdatei, Inhalt, Skripte
pruefe "baue-deb.py: Paket aus dem Archiv" bash -c "python3 -I scripts/linux/baue-deb.py '$REL/cinevia-0.0.0-linux-$ARCH.tar.gz' >/dev/null"
DEB=$REL/cinevia_0.0.0_$([ "$ARCH" = aarch64 ] && echo arm64 || echo amd64).deb
pruefe "baue-deb.py: ar mit debian-binary 2.0, control und data; postinst ruft installieren.sh/aktualisieren.sh" python3 -I - "$DEB" "$ARCH" <<'PY'
import io, sys, tarfile
d = open(sys.argv[1], "rb").read()
assert d[:8] == b"!<arch>\n", "kein ar"
i, teile = 8, {}
while i < len(d):
    kopf = d[i:i + 60]; name = kopf[:16].decode().strip(); n = int(kopf[48:58])
    teile[name] = d[i + 60:i + 60 + n]; i += 60 + n + (n % 2)
assert list(teile) == ["debian-binary", "control.tar.gz", "data.tar.gz"], list(teile)
assert teile["debian-binary"] == b"2.0\n"
c = tarfile.open(fileobj=io.BytesIO(teile["control.tar.gz"]))
control = c.extractfile("./control").read().decode()
assert "Package: cinevia\n" in control and "Version: 0.0.0\n" in control, control
assert ("Architecture: arm64" if sys.argv[2] == "aarch64" else "Architecture: amd64") in control
post = c.extractfile("./postinst").read().decode()
assert "installieren.sh\" --von \"$B\" --ohne-platten" in post and "aktualisieren.sh\" --von \"$B\"" in post, post
assert c.getmember("./postinst").mode == 0o755
t = tarfile.open(fileobj=io.BytesIO(teile["data.tar.gz"]))
namen = {m.name: m for m in t.getmembers()}
for p in ["./usr/lib/cinevia/installieren.sh", "./usr/lib/cinevia/linux/cinevia-server.service", "./usr/share/doc/cinevia/copyright",
          f"./usr/lib/cinevia/cinevia-server-linux-{sys.argv[2]}"]:
    assert p in namen, p
assert namen["./usr/lib/cinevia/installieren.sh"].mode == 0o755 and all(m.uid == 0 and m.gid == 0 for m in namen.values())
assert not any(m.issym() or m.islnk() for m in namen.values())
PY
if command -v dpkg-deb >/dev/null; then
    pruefe "dpkg-deb liest das Paket" bash -c "dpkg-deb --info '$DEB' >/dev/null && dpkg-deb --contents '$DEB' | grep -q './usr/lib/cinevia/installieren.sh'"
fi

# Umbenennung (Server-Sitzung 77): eine Installation unter dem alten Namen zieht beim Installieren herueber
RA=$W/wurzel-alt
mkdir -p "$RA/etc/systemd/system/filmhort-server.service.d" "$RA/var/lib/filmhort/tls" "$RA/etc/filmhort" "$RA/usr/local/bin" "$RA/usr/local/share/filmhort/web"
echo alt > "$RA/var/lib/filmhort/katalog.sqlite"; echo geheim > "$RA/var/lib/filmhort/tls/schluessel.pem"
printf '[Unit]\n' > "$RA/etc/systemd/system/filmhort-server.service"
printf '[Service]\nReadWritePaths="-/mnt/filme"\n' > "$RA/etc/systemd/system/filmhort-server.service.d/quellen.conf"
printf '{\n  "quellen": ["/mnt/filme"],\n  "port": 48997,\n  "webOrdner": "/usr/local/share/filmhort/web",\n  "sicherungOrdner": "/srv/filmhort/Filme/.filmhort-sicherung"\n}\n' > "$RA/etc/filmhort/konfiguration.json"
echo alt > "$RA/usr/local/bin/filmhort-server"
pruefe "Umbenennung: alte Installation zieht herueber" bash -c "scripts/installieren.sh --wurzel '$RA' --von '$DIST' --ohne-platten --ohne-umwandler > '$W/umbenennung.log' 2>&1"
pruefe "Umbenennung: Katalog und Schluessel in /var/lib/cinevia, alter Ort ist ein Link" bash -c "grep -qx alt '$RA/var/lib/cinevia/katalog.sqlite' && grep -qx geheim '$RA/var/lib/cinevia/tls/schluessel.pem' && [ -L '$RA/var/lib/filmhort' ]"
pruefe "Umbenennung: Konfiguration bleibt (Port), webOrdner zeigt auf cinevia, Sicherung auf der Platte bleibt" bash -c "grep -q '\"port\": 48997' '$RA/etc/cinevia/konfiguration.json' && grep -q '\"webOrdner\": \"/usr/local/share/cinevia/web\"' '$RA/etc/cinevia/konfiguration.json' && grep -q '/srv/filmhort/Filme/.filmhort-sicherung' '$RA/etc/cinevia/konfiguration.json' && [ -L '$RA/etc/filmhort' ]"
pruefe "Umbenennung: Drop-in quellen.conf bei cinevia-server, alte Unit und Binary weg, Link fuer eigene Skripte" bash -c "grep -q 'ReadWritePaths=\"-/mnt/filme\"' '$RA/etc/systemd/system/cinevia-server.service.d/quellen.conf' && [ ! -e '$RA/etc/systemd/system/filmhort-server.service' ] && [ ! -e '$RA/etc/systemd/system/filmhort-server.service.d' ] && [ -L '$RA/usr/local/bin/filmhort-server' ] && [ ! -e '$RA/usr/local/share/filmhort' ] && [ -f '$RA/etc/systemd/system/cinevia-server.service' ]"
pruefe "Umbenennung: zweiter Lauf hat nichts mehr umzuziehen" bash -c "scripts/installieren.sh --wurzel '$RA' --von '$DIST' --ohne-platten --ohne-umwandler 2>&1 | { ! grep -q 'Umzug der Installation'; }"
mkdir -p "$W/wurzel-alt2/usr/local/bin"; echo alt > "$W/wurzel-alt2/usr/local/bin/filmhort-server"
pruefe "Umbenennung: aktualisieren.sh verweist auf installieren.sh" bash -c "aus=\$(scripts/aktualisieren.sh --wurzel '$W/wurzel-alt2' --von '$DIST' 2>&1) && exit 1; grep -q 'einmal sudo ./installieren.sh' <<< \"\$aus\""

pruefe "Umwandler-Unit haelt die Thread-Prioritaet-Zeilen aus dem Journal (Lauf 63)" grep -qx 'LogFilterPatterns=~Failed to set thread priority for worker thread' scripts/linux/cinevia-umwandler.service
pruefe "Unit erlaubt chown nach ~@privileged (Gruppe der Mediendatei fuer Sidecars, Lauf 62)" awk '/^SystemCallFilter=~@privileged/ { p = NR } /^SystemCallFilter=@chown$/ && p { c = NR } END { exit !(c > p) }' scripts/linux/cinevia-server.service
if command -v systemd-analyze >/dev/null; then
    pruefe "systemd-analyze verify" systemd-analyze verify scripts/linux/cinevia-server.service
fi
[ "$FEHLER" = 0 ] && echo "Betrieb: alles bestanden" || echo "Betrieb: Fehler"
exit "$FEHLER"
