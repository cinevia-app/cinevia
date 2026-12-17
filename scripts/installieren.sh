#!/bin/bash
# Installiert den Server und den Umwandler als systemd-Dienste auf Linux (Debian, Ubuntu,
# Raspberry Pi OS; jede Distribution mit systemd >= 248). Beschreibung: docs/betrieb.md,
# fuer Kunden Kapitel "In zehn Minuten am Pi".
#
#   sudo ./installieren.sh                  alles mit Vorgaben; Einrichtung danach im Browser
#   sudo ./installieren.sh --quelle /srv/filme [--quelle /mnt/raid/archiv] [--port 8443]
#   sudo ./installieren.sh --umwandler --ohne-server --server https://pi:8443 [--schluessel SPKI]
#   sudo ./installieren.sh --deinstallieren [--daten-loeschen]
#   sudo ./installieren.sh --wiederherstellen [--sicherung ORDNER]   neue Karte, alte Platte: Stand zurueck
#   sudo ./installieren.sh --quelle /srv/filme --port 8443 --daten-von /tmp/daten [--umwandler-token-von DATEI]
#                                           Umzug: der Server lief bisher von Hand (starten --daten /tmp/daten)
#
#   --probe          zeigt jeden Schritt, aendert nichts (auch ohne root, auch auf macOS)
#   --wurzel DIR     legt die Dateien unter DIR ab, ohne Benutzer, Rechte und systemctl (Probelauf)
#   --von DIR        Ordner mit den Binaries (Standard: neben dem Skript oder ../dist)
#   --arch A         aarch64 oder x86_64 (Standard: dieser Rechner)
#   --ohne-umwandler nur der Server (sonst auch der Umwandler, wenn sein Binary daliegt)
#   --ohne-platten   angesteckte, nicht eingehaengte Platten nicht unter /srv/cinevia einhaengen
#   --ohne-start     Dienste einrichten, aber nicht starten
#   --sicherung-nach ORDNER  taeglich um 03:30 in diesen Ordner sichern (statt auf die neu eingehaengte Platte;
#                    nur fuer eine neue konfiguration.json); der Ordner wird angelegt, ausserhalb von /srv, /mnt,
#                    /media und /run/media bekommt der Dienst Schreibrecht per Drop-in sicherung.conf
#   --staende N      so viele Staende behalten (Standard 7, 1 bis 365; nur fuer eine neue konfiguration.json)
#   --wiederherstellen  vor dem Start den neuesten Stand der Sicherung zurueckspielen (Zugaenge, Kopplungen,
#                    Fortschritt, Einstellungen, Quellen, Zertifikat); gesucht in --sicherung, im
#                    sicherungOrdner der Konfiguration und unter /srv/cinevia/*/.cinevia-sicherung (vor der
#                    Umbenennung: /srv/filmhort/*/.filmhort-sicherung)
#
#   --daten-von DIR  Umzug eines Handstarts auf die Dienste: uebernimmt aus DIR (dem bisherigen --daten-Ordner)
#                    Katalog, Zugaenge (Tokens, Kopplungen, Profile), Abgleich, Zertifikat, Einstellungen aus dem
#                    Browser, Bilder, erkannte Untertitel und das Audit-Log nach /var/lib/cinevia. Der alte Server
#                    muss beendet sein, DIR bleibt unveraendert, das Ziel darf noch keinen Katalog haben.
#                    --quelle und --port wie beim Handstart angeben (docs/betrieb.md "Umzug eines Handstarts")
#   --umwandler-token-von DATEI  Token des bisherigen Umwandlers (letzte Zeile der Datei) weiterverwenden,
#                    statt beim Start ein neues anzulegen
#
# Haengt das Skript eine Platte neu ein und schreibt eine neue konfiguration.json, sichert der Server
# taeglich um 03:30 auf diese Platte (/srv/cinevia/<Name>/.cinevia-sicherung): faellt die Karte des
# Pi aus, liegt die Sicherung nicht mit auf ihr (docs/betrieb.md "Wenn der Pi kaputt ist").
#
# Ergebnis: /usr/local/bin/cinevia-server, /usr/local/share/cinevia/{web,betrieb.md},
# /etc/cinevia/konfiguration.json (nur wenn noch keine da ist), Daten in /var/lib/cinevia,
# Systemnutzer cinevia, Unit cinevia-server.service mit Haertung, Logs in journald.
#
# Eine Installation unter dem alten Namen (filmhort-server, /var/lib/filmhort, vor Server-Sitzung 77) holt das Skript
# zuerst herueber: Dienste, Nutzer (gleiche Kennung), Daten und Konfiguration (linux/gemeinsam.sh,
# alte_installation_umziehen). Zugaenge, Kopplungen und das Zertifikat bleiben.
set -euo pipefail
SKRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=linux/gemeinsam.sh
source "$SKRIPT_DIR/linux/gemeinsam.sh"

VON="" ARCH="" PORT="" QUELLEN=() MIT_SERVER=1 MIT_UMWANDLER=auto STARTEN=1 PLATTEN=1 LSBLK_DATEI=""
SERVER_URL="" SCHLUESSEL="" MOUNTS=() DEINSTALLIEREN=0 DATEN_LOESCHEN=0 WIEDERHERSTELLEN=0 SICHERUNG="" SICHERUNG_NACH="" STAENDE=""
DATEN_VON="" UMWANDLER_TOKEN_VON=""

hilfe() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit "${1:-0}"; }
while [ $# -gt 0 ]; do
    case "$1" in
        --probe) PROBE=1 ;;
        --wurzel) WURZEL=${2:?}; shift ;;
        --von) VON=${2:?}; shift ;;
        --arch) ARCH=${2:?}; shift ;;
        --quelle) QUELLEN+=("${2:?}"); shift ;;
        --port) PORT=${2:?}; shift ;;
        --ohne-server) MIT_SERVER=0 ;;
        --umwandler) MIT_UMWANDLER=1 ;;
        --ohne-umwandler) MIT_UMWANDLER=0 ;;
        --ohne-platten) PLATTEN=0 ;;
        --lsblk-datei) LSBLK_DATEI=${2:?}; shift ;;   # Tests: Ausgabe von lsblk -P -b statt des Befehls
        --server) SERVER_URL=${2:?}; shift ;;
        --schluessel) SCHLUESSEL=${2:?}; shift ;;
        --quelle-mount) MOUNTS+=("${2:?}"); shift ;;
        --ohne-start) STARTEN=0 ;;
        --deinstallieren) DEINSTALLIEREN=1 ;;
        --daten-loeschen) DATEN_LOESCHEN=1 ;;
        --wiederherstellen) WIEDERHERSTELLEN=1 ;;
        --sicherung) SICHERUNG=${2:?}; WIEDERHERSTELLEN=1; shift ;;
        --sicherung-nach) SICHERUNG_NACH=${2:?}; shift ;;
        --staende) STAENDE=${2:?}; shift ;;
        --daten-von) DATEN_VON=${2:?}; shift ;;
        --umwandler-token-von) UMWANDLER_TOKEN_VON=${2:?}; shift ;;
        -h|--hilfe|--help) hilfe ;;
        *) echo "Unbekannte Option: $1" >&2; hilfe 2 ;;
    esac
    shift
done
[ -n "$WURZEL" ] && { mkdir -p "$WURZEL"; WURZEL=$(cd "$WURZEL" && pwd); }
case "$SICHERUNG_NACH" in ""|/*) ;; *) abbruch "--sicherung-nach braucht einen absoluten Pfad" ;; esac
case "$STAENDE" in ""|[1-9]|[1-9][0-9]|[1-2][0-9][0-9]|3[0-5][0-9]|36[0-5]) ;; *) abbruch "--staende: 1 bis 365" ;; esac
braucht_root
if [ -n "$WURZEL" ] || [ "$PROBE" = 1 ]; then STARTEN=0; fi
[ "$DEINSTALLIEREN" = 1 ] || alte_installation_umziehen

# ---------------------------------------------------------------- Deinstallation
if [ "$DEINSTALLIEREN" = 1 ]; then
    meldung "== Deinstallation"
    for u in $SERVER_BIN $UMWANDLER_BIN; do
        if [ -f "$(ziel $UNIT_ORDNER/$u.service)" ]; then
            system_tu systemctl disable --now "$u.service" || true
            tu rm -f "$(ziel $UNIT_ORDNER/$u.service)"
            tu rm -rf "$(ziel $UNIT_ORDNER/$u.service.d)"
        fi
        tu rm -f "$(ziel $BIN_ORDNER/$u)" "$(ziel $BIN_ORDNER/$u.alt)"
    done
    if [ -f "$(ziel $UNIT_ORDNER/$HELFER.path)" ]; then
        system_tu systemctl disable --now "$HELFER.path" || true
        tu rm -f "$(ziel $UNIT_ORDNER/$HELFER.path)" "$(ziel $UNIT_ORDNER/$HELFER.service)"
    fi
    system_tu systemctl daemon-reload
    tu rm -rf "$(ziel "$TEILEN_ORDNER")"
    if [ "$DATEN_LOESCHEN" = 1 ]; then
        tu rm -rf "$(ziel "$KONF_ORDNER")" "$(ziel "$DATEN_ORDNER")" "$(ziel "$UMWANDLER_DATEN")"
        for n in $UMWANDLER_NUTZER $DIENST_NUTZER; do
            if [ -z "$WURZEL" ] && id "$n" >/dev/null 2>&1; then system_tu userdel "$n"; fi
        done
        meldung "Programme, Konfiguration, Katalog, Tokens und Nutzer entfernt. Die Filme und die"
        meldung "<datei>.mediathek.json daneben bleiben."
    else
        meldung "Programme und Units entfernt. Geblieben sind $KONF_ORDNER, $DATEN_ORDNER (Katalog,"
        meldung "Tokens, Zertifikat) und die Nutzer $DIENST_NUTZER/$UMWANDLER_NUTZER; alles weg mit --daten-loeschen."
    fi
    exit 0
fi

# ---------------------------------------------------------------- Umzug eines Handstarts: pruefen, bevor etwas geschieht
# Was zum Stand eines Servers gehoert (wie die Sicherung, Sicherung.swift), dazu was sich nur teuer neu holen laesst:
# bilder/ (Poster und Nachweise aus dem Abgleich), untertitel/ (erkannte Untertitel, Stunden am Umwandler) und
# audit.jsonl. Nicht: laeuft, server.sperre, web/ (kommt aus dem Archiv), sicherungen/, konfiguration.json (Pfade
# des Handstarts; liegt zum Nachlesen als konfiguration.handstart.json unter /etc/cinevia).
UMZUG_DATEIEN=(katalog.sqlite katalog.sqlite-wal zugang.sqlite zugang.sqlite-wal abgleich.sqlite abgleich.sqlite-wal
    einstellungen.json quellen.json audit.jsonl aktualisierung/kanal-vertrauen.json tls bilder untertitel)
if [ -n "$DATEN_VON" ]; then
    [ "$MIT_SERVER" = 1 ] || abbruch "--daten-von geht nur mit dem Server (ohne --ohne-server)"
    [ "$WIEDERHERSTELLEN" = 0 ] || abbruch "--daten-von und --wiederherstellen schliessen sich aus (Umzug oder Sicherung)"
    [ "${DATEN_VON:0:1}" = / ] || abbruch "--daten-von braucht einen absoluten Pfad: $DATEN_VON"
    [ -d "$DATEN_VON" ] || abbruch "--daten-von: $DATEN_VON ist kein Ordner"
    DATEN_VON=$(cd "$DATEN_VON" && pwd)
    [ -f "$DATEN_VON/katalog.sqlite" ] || abbruch "--daten-von: in $DATEN_VON liegt kein katalog.sqlite (der --daten-Ordner des Handstarts?)"
    [ "$DATEN_VON" != "$(ziel "$DATEN_ORDNER")" ] || abbruch "--daten-von: $DATEN_VON ist schon das Datenverzeichnis der Dienste"
    # Laeuft der alte Server noch, waere die Kopie mitten aus dem Schreiben und zwei Server teilten sich Port und Zugaenge
    if [ -f "$DATEN_VON/laeuft" ]; then
        ALT_PID=$(sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' "$DATEN_VON/laeuft" | head -1)
        if [ -n "$ALT_PID" ] && ps -p "$ALT_PID" -o args= 2>/dev/null | grep -q 'starten'; then
            abbruch "Der alte Server laeuft noch (PID $ALT_PID, $DATEN_VON/laeuft): erst beenden (kill $ALT_PID), dann noch einmal"
        fi
        warnung "$DATEN_VON/laeuft liegt noch da: der alte Server endete nicht sauber; der Umzug nimmt den Stand, wie er liegt"
    fi
    for n in "${UMZUG_DATEIEN[@]}"; do
        [ ! -e "$(ziel "$DATEN_ORDNER")/$n" ] || abbruch "Umzug nur in ein leeres Datenverzeichnis: $DATEN_ORDNER/$n gibt es schon (nichts geaendert)"
    done
fi
if [ -n "$UMWANDLER_TOKEN_VON" ]; then
    [ -f "$UMWANDLER_TOKEN_VON" ] && [ -n "$(tail -n 1 "$UMWANDLER_TOKEN_VON" | tr -d '[:space:]')" ] \
        || abbruch "--umwandler-token-von: $UMWANDLER_TOKEN_VON fehlt oder die letzte Zeile ist leer"
fi

# ---------------------------------------------------------------- Dateien finden und pruefen
[ -n "$ARCH" ] || ARCH=$(architektur)
case "$ARCH" in aarch64|x86_64) ;; *) abbruch "--arch: aarch64 oder x86_64" ;; esac
if [ -z "$VON" ]; then
    if [ -f "$SKRIPT_DIR/$SERVER_BIN-linux-$ARCH" ] || [ -f "$SKRIPT_DIR/$UMWANDLER_BIN-linux-$ARCH" ]; then VON=$SKRIPT_DIR
    else VON=$SKRIPT_DIR/../dist; fi
fi
[ -d "$VON" ] || abbruch "Ordner mit den Binaries fehlt: $VON (scripts/baue-linux.sh oder --von)"
VON=$(cd "$VON" && pwd)
BETRIEB_MD=""
for d in "$VON/betrieb.md" "$SKRIPT_DIR/betrieb.md" "$SKRIPT_DIR/../docs/betrieb.md"; do
    [ -f "$d" ] && { BETRIEB_MD=$d; break; }
done
UNITS=$SKRIPT_DIR/linux
meldung "== Dateien aus $VON ($ARCH)"
if [ "$MIT_UMWANDLER" = auto ]; then
    MIT_UMWANDLER=0
    [ -f "$VON/$UMWANDLER_BIN-linux-$ARCH" ] && [ "$MIT_SERVER" = 1 ] && MIT_UMWANDLER=1
fi
[ "$MIT_SERVER" = 1 ] && pruefsumme "$VON/$SERVER_BIN-linux-$ARCH"
[ "$MIT_UMWANDLER" = 1 ] && pruefsumme "$VON/$UMWANDLER_BIN-linux-$ARCH"
WEB=0
if [ "$MIT_SERVER" = 1 ] && [ -d "$VON/web" ]; then pruefe_liste "$VON" "$VON/web.sha256"; WEB=1; fi
for q in "${QUELLEN[@]+"${QUELLEN[@]}"}"; do
    [ "${q:0:1}" = / ] || abbruch "--quelle braucht einen absoluten Pfad: $q"
    [ -d "$q" ] || [ -n "$WURZEL" ] || [ "$PROBE" = 1 ] || abbruch "Quelle $q ist kein Ordner"
done

# Kennungen, die schon jemand hat: /etc/passwd und /etc/group, dazu laufende Prozesse und die Eigner unter /srv, /mnt,
# /opt und den Docker-Volumes. Container ohne eigenen Nutzer-Namensraum laufen mit Kennungen, die /etc/passwd nicht
# kennt (am Pi GitLab: redis 997, postgres 996); `useradd --system` gab genau diese an filmhort und filmhort-umwandler (heute cinevia),
# und GitLabs Daten auf dem Host gehoerten damit den Diensten (Lauf 60, docs/betrieb.md "Kennungen der Dienstnutzer").
# FILMHORT_KENNUNG_ORDNER ersetzt die Ordnerliste (nur fuer scripts/pruefe-betrieb.sh).
belegte_kennungen() {
    {
        getent passwd 2>/dev/null | cut -d: -f3 || true
        getent group 2>/dev/null | cut -d: -f3 || true
        ps -e -o uid= -o gid= 2>/dev/null | tr -s ' ' '\n' || true
        local d
        if command -v timeout >/dev/null; then
            for d in ${FILMHORT_KENNUNG_ORDNER:-/srv /mnt /opt /var/lib/docker/volumes}; do
                [ -d "$d" ] && { timeout 30 find "$d" -xdev -maxdepth 4 -printf '%U\n%G\n' 2>/dev/null || true; }
            done
        fi
    } | { grep -E '^[0-9]+$' || true; } | sort -un
}
freie_kennung() { # hoechste freie Kennung unter 1000, die weder Nutzer noch Gruppe noch Prozess noch Datei hat
    local belegt k
    belegt=$(belegte_kennungen; printf '%s\n' $VERGEBEN)
    for ((k = 999; k > 100; k--)); do
        grep -qx "$k" <<<"$belegt" || { printf '%s' "$k"; return 0; }
    done
    return 1
}
VERGEBEN=""
fremde_prozesse() { # Prozesse unter der Kennung, die in keiner Unit des Servers laufen (tesseract und curl des Umwandlers schon)
    { ps -e -o uid=,pid=,cgroup=,comm= 2>/dev/null || true; } \
        | awk -v u="$1" '$1 == u && $3 !~ /cinevia|filmhort/ { print $2 " " $4 }' | head -3
}

legen_nutzer_an() { # Systemnutzer mit eigener Gruppe, ohne Anmeldung
    local n=$1 heim=$2 k fremd
    if [ -z "$WURZEL" ] && id "$n" >/dev/null 2>&1; then
        meldung "Nutzer $n gibt es schon"
        fremd=$(fremde_prozesse "$(id -u "$n")")
        [ -z "$fremd" ] || warnung "Unter der Kennung $(id -u "$n") von $n laufen auch fremde Prozesse ($(tr '\n' ',' <<<"$fremd" | sed 's/,$//')), etwa ein Container ohne eigenen Nutzer-Namensraum: deren Dateien gehoeren dann $n. docs/betrieb.md, Abschnitt \"Kennungen der Dienstnutzer\"."
        return
    fi
    k=$(freie_kennung) || abbruch "Keine freie Kennung unter 1000 fuer $n"
    VERGEBEN="$VERGEBEN $k"
    system_tu groupadd --system --gid "$k" "$n"
    system_tu useradd --system --uid "$k" --gid "$n" --home-dir "$heim" --no-create-home \
        --shell /usr/sbin/nologin --comment "Mediathek-Server" "$n"
}

ordner "$(ziel $BIN_ORDNER)" 0755
ordner "$(ziel "$TEILEN_ORDNER")" 0755
ordner "$(ziel $UNIT_ORDNER)" 0755

# ---------------------------------------------------------------- Platten
# Angesteckte Platten, die niemand eingehaengt hat (Raspberry Pi OS Lite haengt nichts ein), kommen
# nach /srv/cinevia/<Name> mit einer Zeile in /etc/fstab (UUID, nofail: fehlt die Platte, startet
# der Rechner trotzdem). Die Systemplatte, kleine Partitionen und Swap bleiben aussen vor. Platten,
# die der Desktop unter /media/<nutzer> einhaengt, kann der Dienst oft nicht lesen: Hinweis am Ende.
PLATTEN_ORT=/srv/$KENNUNG
EINGEHAENGT=() FREMD=()
platten() {
    if [ -n "$LSBLK_DATEI" ]; then cat "$LSBLK_DATEI"; return; fi
    command -v lsblk >/dev/null || return 0
    lsblk -P -b -o NAME,TYPE,FSTYPE,UUID,LABEL,MOUNTPOINT,PKNAME,SIZE 2>/dev/null || true
}
feld() { # feld NAME ZEILE: Wert aus einer Zeile von lsblk -P
    local re="(^| )$1=\"([^\"]*)\""
    [[ $2 =~ $re ]] && printf '%s' "${BASH_REMATCH[2]}"
}
systemplatte() {
    [ -n "$LSBLK_DATEI" ] && { sed -n 's/.*MOUNTPOINT="\/" PKNAME="\([^"]*\)".*/\1/p' "$LSBLK_DATEI" | head -1; return; }
    local quelle; quelle=$(findmnt -n -o SOURCE / 2>/dev/null || true)
    [ -n "$quelle" ] && lsblk -n -o PKNAME "$quelle" 2>/dev/null | head -1
}
# Mit --wurzel nur Platten aus --lsblk-datei: die echten des Rechners gehoeren nicht in einen Probelauf
[ -n "$WURZEL" ] && [ -z "$LSBLK_DATEI" ] && PLATTEN=0
if [ "$MIT_SERVER" = 1 ] && [ "$PLATTEN" = 1 ]; then
    SYS=$(systemplatte || true)
    while IFS= read -r z; do
        [ -n "$z" ] || continue
        typ=$(feld TYPE "$z"); fs=$(feld FSTYPE "$z"); uuid=$(feld UUID "$z"); name=$(feld LABEL "$z")
        punkt=$(feld MOUNTPOINT "$z"); eltern=$(feld PKNAME "$z"); groesse=$(feld SIZE "$z")
        case "$typ" in part|disk) ;; *) continue ;; esac
        case "$fs" in ext4|ext3|btrfs|xfs|exfat|vfat|ntfs) ;; *) continue ;; esac
        [ -n "$uuid" ] || continue
        [ -n "$SYS" ] && [ "$eltern" = "$SYS" ] && continue
        [ "${groesse:-0}" -ge 8000000000 ] 2>/dev/null || continue
        case "$name" in bootfs|rootfs|boot|EFI|SYSTEM|RECOVERY) continue ;; esac
        if [ -n "$punkt" ]; then
            case "$punkt" in /media/*|/run/media/*) FREMD+=("$punkt") ;; esac
            continue
        fi
        grep -q "UUID=$uuid" "$(ziel /etc/fstab)" 2>/dev/null && continue
        kurz=$(printf '%s' "${name:-platte-${uuid:0:8}}" | tr -c 'A-Za-z0-9._-' '-' | sed 's/^-*//; s/-*$//')
        [ -n "$kurz" ] || kurz=platte-${uuid:0:8}
        ort=$PLATTEN_ORT/$kurz
        opt="defaults,nofail,noatime,x-systemd.device-timeout=10s"
        case "$fs" in
            exfat|vfat|ntfs) opt+=",uid=$DIENST_NUTZER,gid=$DIENST_NUTZER,umask=0002" ;;
        esac
        [ "$fs" = ntfs ] && fs=ntfs3
        meldung "== Platte ${name:-$uuid} ($fs, $((groesse / 1000000000)) GB) nach $ort"
        ordner "$(ziel "$ort")" 0755
        if [ "$PROBE" = 1 ]; then
            meldung "+ echo 'UUID=$uuid $ort $fs $opt 0 0' >> /etc/fstab"
        else
            mkdir -p "$(dirname "$(ziel /etc/fstab)")"
            printf '# %s: %s\nUUID=%s %s %s %s 0 0\n' "$KENNUNG" "${name:-Platte}" "$uuid" "$ort" "$fs" "$opt" >> "$(ziel /etc/fstab)"
        fi
        EINGEHAENGT+=("$ort")
    done < <(platten)
    if [ ${#EINGEHAENGT[@]} -gt 0 ]; then
        system_tu systemctl daemon-reload
        for o in "${EINGEHAENGT[@]}"; do system_tu mount "$o" || warnung "$o liess sich nicht einhaengen (journalctl -b, dmesg)"; done
    fi
fi

# ---------------------------------------------------------------- Server
KONF=$KONF_ORDNER/konfiguration.json
# Port des Servers: aus der Konfiguration, wenn es sie gibt; sonst --port (beim Probelauf ist die neue Datei nicht
# geschrieben, umwandler.env nannte deshalb 8443 statt --port; Server-Sitzung 59)
konf_port() {
    if [ -f "$(ziel "$KONF")" ]; then port_aus "$(ziel "$KONF")"; else echo "${PORT:-8443}"; fi
}
if [ "$MIT_SERVER" = 1 ]; then
    meldung "== Server"
    legen_nutzer_an $DIENST_NUTZER $DATEN_ORDNER
    lege_ab "$VON/$SERVER_BIN-linux-$ARCH" "$(ziel $BIN_ORDNER/$SERVER_BIN)" 0755
    if [ "$WEB" = 1 ]; then
        tu rm -rf "$(ziel "$TEILEN_ORDNER/web.neu")"
        tu cp -R "$VON/web" "$(ziel "$TEILEN_ORDNER/web.neu")"
        tu rm -rf "$(ziel "$TEILEN_ORDNER/web")"
        tu mv "$(ziel "$TEILEN_ORDNER/web.neu")" "$(ziel "$TEILEN_ORDNER/web")"
    fi
    [ -n "$BETRIEB_MD" ] && lege_ab "$BETRIEB_MD" "$(ziel "$TEILEN_ORDNER/betrieb.md")" 0644
    ordner "$(ziel "$KONF_ORDNER")" 0750 "root:$DIENST_NUTZER"
    ordner "$(ziel "$DATEN_ORDNER")" 0750 "$DIENST_NUTZER:$DIENST_NUTZER"

    if [ -f "$(ziel "$KONF")" ]; then
        meldung "$KONF bleibt, wie sie ist (--quelle/--port/--sicherung-nach/--staende gelten nur fuer eine neue Datei)"
    else
        Q=""; for q in "${QUELLEN[@]+"${QUELLEN[@]}"}"; do Q+="${Q:+, }$(json_text "$q")"; done
        WEB_ZEILE=""; [ "$WEB" = 1 ] && WEB_ZEILE=$(printf ',\n  "webOrdner": %s' "$(json_text "$TEILEN_ORDNER/web")")
        # Sicherung auf die eben eingehaengte Platte, nicht auf die Karte (die faellt am ehesten aus)
        SICHERUNG_ZEILE=""
        if [ -n "$SICHERUNG_NACH" ]; then
            SICHERUNG_ORT=$SICHERUNG_NACH
        elif [ ${#EINGEHAENGT[@]} -gt 0 ]; then
            SICHERUNG_ORT=${EINGEHAENGT[0]}/.$KENNUNG-sicherung
        fi
        if [ -n "${SICHERUNG_ORT:-}" ]; then
            SICHERUNG_ZEILE=$(printf ',\n  "sicherungOrdner": %s,\n  "sicherungTaeglich": "03:30"' "$(json_text "$SICHERUNG_ORT")")
        fi
        [ -n "$STAENDE" ] && SICHERUNG_ZEILE+=$(printf ',\n  "sicherungBehalten": %s' "$STAENDE")
        schreibe "$(ziel "$KONF")" 0640 "root:$DIENST_NUTZER" <<JSON
{
  "quellen": [$Q],
  "port": ${PORT:-8443}$WEB_ZEILE$SICHERUNG_ZEILE
}
JSON
        if [ -n "${SICHERUNG_ORT:-}" ]; then
            # Der Dienst darf im Wurzelordner der Platte (root) nichts anlegen; exFAT und NTFS kennen kein chown
            tu mkdir -p "$(ziel "$SICHERUNG_ORT")"
            tu chmod 0700 "$(ziel "$SICHERUNG_ORT")" || true
            system_tu chown "$DIENST_NUTZER:$DIENST_NUTZER" "$(ziel "$SICHERUNG_ORT")" 2>/dev/null || true
            meldung "Taegliche Sicherung um 03:30 nach $SICHERUNG_ORT, ${STAENDE:-7} Staende (aendern im Browser unter Einstellungen)"
        fi
    fi

    # Umzug eines Handstarts (--daten-von): Stand uebernehmen, bevor der Dienst das erste Mal startet
    if [ -n "$DATEN_VON" ]; then
        meldung "== Umzug der Daten aus $DATEN_VON"
        NEU=$(ziel "$DATEN_ORDNER"); UEBERNOMMEN=()
        for n in "${UMZUG_DATEIEN[@]}"; do
            [ -e "$DATEN_VON/$n" ] || continue
            if [ -L "$DATEN_VON/$n" ]; then warnung "$n ist ein Link und bleibt, wo er ist"; continue; fi
            case "$n" in */*) tu mkdir -p "$(dirname "$NEU/$n")" ;; esac
            tu cp -pR "$DATEN_VON/$n" "$NEU/$n"
            UEBERNOMMEN+=("$n")
        done
        # Schluessel des Zertifikats und Zugaenge nur fuer den Dienst
        if [ -d "$DATEN_VON/tls" ]; then tu chmod 0700 "$NEU/tls"; fi
        system_tu chown -R "$DIENST_NUTZER:$DIENST_NUTZER" "$DATEN_ORDNER"
        meldung "Uebernommen: ${UEBERNOMMEN[*]}"
        if [ -d "$DATEN_VON/tls" ]; then
            meldung "Das Zertifikat zieht mit: gekoppelte Geraete und der Umwandler erkennen den Server wieder (gleicher Schluessel)."
        else
            warnung "Kein tls/ in $DATEN_VON: der Server erzeugt ein neues Zertifikat, Geraete mit Pinning muessen neu koppeln"
        fi
        if [ -f "$DATEN_VON/konfiguration.json" ]; then
            lege_ab "$DATEN_VON/konfiguration.json" "$(ziel "$KONF_ORDNER/konfiguration.handstart.json")" 0640
            system_tu chown "root:$DIENST_NUTZER" "$KONF_ORDNER/konfiguration.handstart.json"
            meldung "Die konfiguration.json des Handstarts liegt zum Nachlesen als $KONF_ORDNER/konfiguration.handstart.json;"
            meldung "  es gilt $KONF. Eigene Werte von dort von Hand uebernehmen (nicht webOrdner und Pfade unter $DATEN_VON)."
        fi
        # Der Katalog kennt seine Dateien unter dem Pfad der Quelle: eine Quelle unter anderem Pfad liest alles neu ein
        for q in "${QUELLEN[@]+"${QUELLEN[@]}"}"; do
            grep -aqF -- "$q" "$DATEN_VON/katalog.sqlite" 2>/dev/null || grep -aqF -- "$q" "$DATEN_VON/katalog.sqlite-wal" 2>/dev/null \
                || warnung "Quelle $q kommt im uebernommenen Katalog nicht vor (anderer Pfad als beim Handstart? Dann entstehen die Titel neu)"
        done
        if [ ${#QUELLEN[@]} -eq 0 ] && [ ! -f "$DATEN_VON/quellen.json" ]; then
            warnung "Keine --quelle angegeben: die Quellen des Handstarts (starten --quelle ...) muessen in $KONF stehen, sonst findet der Server die Dateien des Katalogs nicht"
        fi
        meldung "$DATEN_VON bleibt unveraendert; nach der Pruefung (Titel, Kopplungen, Fortschritt) kann der Ordner weg."
    fi

    lege_ab "$UNITS/$SERVER_BIN.service" "$(ziel $UNIT_ORDNER/$SERVER_BIN.service)" 0644
    watchdog_einrichten "$SERVER_BIN"
    sicherung_freigeben
    helfer_einrichten "$SKRIPT_DIR"
    if [ ${#QUELLEN[@]} -gt 0 ]; then
        # Schreibrecht nur in den Quellen (fuer <datei>.mediathek.json), "-": fehlt sie, startet der Dienst trotzdem
        ordner "$(ziel $UNIT_ORDNER/$SERVER_BIN.service.d)" 0755
        {
            echo "# Von installieren.sh: Schreibrecht in den Quellen (sidecars). Neue Quelle: Zeile ergaenzen,"
            echo "# dann systemctl daemon-reload && systemctl restart $SERVER_BIN"
            echo "[Service]"
            for q in "${QUELLEN[@]}"; do echo "ReadWritePaths=\"-$q\""; done
        } | schreibe "$(ziel $UNIT_ORDNER/$SERVER_BIN.service.d/quellen.conf)" 0644
    fi
    P=$(konf_port)
    if [ "$P" -lt 1024 ]; then
        warnung "Port unter 1024: AmbientCapabilities=CAP_NET_BIND_SERVICE per systemctl edit $SERVER_BIN setzen"
    fi
fi

# ---------------------------------------------------------------- Umwandler
if [ "$MIT_UMWANDLER" = 1 ]; then
    meldung "== Umwandler"
    legen_nutzer_an $UMWANDLER_NUTZER $UMWANDLER_DATEN
    lege_ab "$VON/$UMWANDLER_BIN-linux-$ARCH" "$(ziel $BIN_ORDNER/$UMWANDLER_BIN)" 0755
    command -v ffmpeg >/dev/null || [ -n "$WURZEL" ] || warnung "ffmpeg fehlt (sudo apt install ffmpeg); bis dahin wartet der Umwandler, abspielen geht trotzdem"
    command -v curl >/dev/null || [ -n "$WURZEL" ] || warnung "curl fehlt (apt install curl); der Umwandler laedt damit"
    [ "$MIT_SERVER" = 1 ] || [ -d "$(ziel "$KONF_ORDNER")" ] || ordner "$(ziel "$KONF_ORDNER")" 0755
    ordner "$(ziel "$UMWANDLER_DATEN")" 0750 "$UMWANDLER_NUTZER:$UMWANDLER_NUTZER"

    LOKAL=0
    if [ -z "$SERVER_URL" ]; then
        [ "$MIT_SERVER" = 1 ] || [ -x "$(ziel $BIN_ORDNER/$SERVER_BIN)" ] || abbruch "--server URL fehlt (kein Server auf diesem Rechner)"
        P=$(konf_port)
        SERVER_URL="$(tls_aus "$(ziel "$KONF")")://127.0.0.1:$P"; LOKAL=1
    fi
    ENV=$KONF_ORDNER/umwandler.env
    if [ -f "$(ziel "$ENV")" ]; then
        meldung "$ENV bleibt, wie sie ist"
    else
        OPT=""
        [ -n "$SCHLUESSEL" ] && OPT="--schluessel $SCHLUESSEL"
        [ -z "$SCHLUESSEL" ] && [ "$LOKAL" = 1 ] && OPT="--schluessel @erster-start@"
        for m in "${MOUNTS[@]+"${MOUNTS[@]}"}"; do OPT+="${OPT:+ }--quelle-mount $m"; done
        schreibe "$(ziel "$ENV")" 0600 root:root <<ENVDATEI
# Umwandler: Adresse des Servers und weitere Optionen von $UMWANDLER_BIN dienen.
# --schluessel: schluessel_fingerabdruck aus GET /api/v1/server (Pinning; ohne gilt die System-CA).
SERVER=$SERVER_URL
OPTIONEN=$OPT
ENVDATEI
    fi
    # Token des bisherigen Umwandlers weiterverwenden (Umzug): derselbe Zugang, dieselben Auftraege
    if [ -n "$UMWANDLER_TOKEN_VON" ]; then
        if [ -s "$(ziel "$KONF_ORDNER/umwandler.token")" ]; then
            meldung "$KONF_ORDNER/umwandler.token bleibt, wie sie ist"
        elif [ "$PROBE" = 1 ]; then
            meldung "+ letzte Zeile von $UMWANDLER_TOKEN_VON nach $KONF_ORDNER/umwandler.token (Modus 600)"
        else
            tail -n 1 "$UMWANDLER_TOKEN_VON" | tr -d '[:space:]' | { cat; echo; } | schreibe "$(ziel "$KONF_ORDNER/umwandler.token")" 0600 root:root
            meldung "Token des Umwandlers aus $UMWANDLER_TOKEN_VON uebernommen ($KONF_ORDNER/umwandler.token)"
        fi
    fi
    lege_ab "$UNITS/$UMWANDLER_BIN.service" "$(ziel $UNIT_ORDNER/$UMWANDLER_BIN.service)" 0644
    if [ ${#MOUNTS[@]} -gt 0 ]; then
        ordner "$(ziel $UNIT_ORDNER/$UMWANDLER_BIN.service.d)" 0755
        {
            echo "# Von installieren.sh: der Umwandler schreibt Ergebnisse neben die Originale (--quelle-mount)."
            echo "[Service]"
            for m in "${MOUNTS[@]}"; do echo "ReadWritePaths=\"-${m#*=}\""; done
        } | schreibe "$(ziel $UNIT_ORDNER/$UMWANDLER_BIN.service.d/mounts.conf)" 0644
    fi
fi

schluss() {
    [ "$MIT_SERVER" = 1 ] || return 0
    ADRESSE="$(tls_aus "$(ziel "$KONF")")://$(hostname).local:$(port_aus "$(ziel "$KONF")")/web/"
    # Zahlenadresse fuer Geraete ohne .local (aeltere Windows, manche Android-Telefone); unter --wurzel nicht
    local ip=""
    [ -z "$WURZEL" ] && ip=$(hostname -I 2>/dev/null | awk '{print $1}' || true)   # -I nur unter Linux
    cat <<TEXT

${1:-Fertig.} Jetzt im Browser eines Rechners oder Telefons im selben Netz oeffnen:

    $ADRESSE
${ip:+
Findet der Browser diesen Namen nicht, dieselbe Seite mit der Zahlenadresse:

    $(tls_aus "$(ziel "$KONF")")://$ip:$(port_aus "$(ziel "$KONF")")/web/
}
Der Browser warnt beim ersten Mal vor dem Zertifikat (der Server hat es selbst erzeugt):
"Erweitert" und "Weiter zu ..." waehlen. Dort legst du deinen Zugang an, waehlst die Ordner mit
deinen Filmen und koppelst Fernseher und Telefone. Mehr: $TEILEN_ORDNER/betrieb.md
TEXT
    [ -n "$DATEN_VON" ] && meldung "Nach dem Umzug gelten Zugaenge, Kopplungen und Titel des Handstarts weiter; die Einrichtung im Browser entfaellt."
    [ ${#EINGEHAENGT[@]} -gt 0 ] && meldung "Eingehaengt (bleibt nach dem Neustart): ${EINGEHAENGT[*]}"
    for f in "${FREMD[@]+"${FREMD[@]}"}"; do
        meldung "Hinweis: $f haengt der Desktop ein; der Dienst darf dort oft nicht lesen. Platte abziehen und"
        meldung "  das Skript noch einmal starten, oder unter /srv einhaengen (betrieb.md, Platten)."
    done
    command -v ffmpeg >/dev/null || [ -n "$WURZEL" ] || [ "$MIT_UMWANDLER" = 0 ] || \
        meldung "Zum Umwandeln (Ton fuer den Fernseher, DVDs): sudo apt install ffmpeg"
}

# ---------------------------------------------------------------- Wiederherstellen
# Neuester Stand (sicherung-<Zeit>/) aus --sicherung, dem sicherungOrdner der Konfiguration oder einer
# eingehaengten Platte; die Namen sortieren nach der Zeit.
sicherung_finden() {
    local kandidaten=() k s beste=""
    if [ -n "$SICHERUNG" ]; then
        kandidaten+=("$SICHERUNG")
    else
        k=$(sed -n 's/.*"sicherungOrdner"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$(ziel "$KONF")" 2>/dev/null | head -1)
        [ -n "$k" ] && kandidaten+=("$(ziel "$k")")
        for k in "$(ziel "$PLATTEN_ORT")"/*/."$KENNUNG"-sicherung "$(ziel "/srv/$ALTE_KENNUNG")"/*/."$ALTE_KENNUNG"-sicherung \
                 "$(ziel "/srv/$ALTE_KENNUNG")"/*/."$KENNUNG"-sicherung; do [ -d "$k" ] && kandidaten+=("$k"); done
    fi
    for k in "${kandidaten[@]+"${kandidaten[@]}"}"; do
        if [ -f "$k/stand.json" ]; then s=$k
        else s=$(find "$k" -mindepth 1 -maxdepth 1 -type d -name 'sicherung-*' ! -name '*.teil' 2>/dev/null | sort | tail -1); fi
        [ -n "$s" ] || continue
        if [ -z "$beste" ] || [[ "$(basename "$s")" > "$(basename "$beste")" ]]; then beste=$s; fi
    done
    [ -n "$beste" ] && printf '%s\n' "$beste"
}

if [ "$MIT_SERVER" = 1 ]; then
    STAND=$(sicherung_finden || true)
    if [ "$WIEDERHERSTELLEN" = 1 ]; then
        [ -n "$STAND" ] || abbruch "Keine Sicherung gefunden${SICHERUNG:+ in $SICHERUNG} (Platte angesteckt? --sicherung ORDNER)"
        meldung "== Wiederherstellen aus $STAND"
        if [ -z "$WURZEL" ] && [ "$PROBE" = 0 ] && systemctl is-active --quiet "$SERVER_BIN"; then tu systemctl stop "$SERVER_BIN"; fi
        # Die Konfiguration bleibt die neue (Pfade dieses Pi); die alte liegt im Stand zum Nachlesen
        if [ -n "$WURZEL" ]; then
            tu "$(ziel $BIN_ORDNER/$SERVER_BIN)" wiederherstellen --daten "$(ziel $DATEN_ORDNER)" --sicherung "$STAND" --ohne-konfiguration
        else
            tu runuser -u "$DIENST_NUTZER" -- "$BIN_ORDNER/$SERVER_BIN" wiederherstellen --daten "$DATEN_ORDNER" --sicherung "$STAND" --ohne-konfiguration
        fi
    elif [ -n "$STAND" ] && [ ! -e "$(ziel $DATEN_ORDNER)/katalog.sqlite" ]; then
        meldung "Auf der Platte liegt eine Sicherung ($STAND). Zurueckholen (Zugaenge, Kopplungen, Fortschritt):"
        meldung "  sudo ./installieren.sh --wiederherstellen"
    fi
fi

# ---------------------------------------------------------------- systemd
system_tu systemctl daemon-reload
if [ "$STARTEN" = 0 ]; then
    meldung "Nicht gestartet. Start: systemctl enable --now $SERVER_BIN (Umwandler: docs/betrieb.md)"
    schluss "Nach dem Start:"
    exit 0
fi

if [ "$MIT_SERVER" = 1 ]; then
    tu systemctl enable "$SERVER_BIN.service"
    tu systemctl restart "$SERVER_BIN.service"
    SPKI=""
    for _ in $(seq 1 30); do
        SPKI=$(journalctl -u "$SERVER_BIN" -n 200 --no-pager -o cat 2>/dev/null | sed -n 's/^Schluessel-Kennung (SPKI SHA-256): //p' | tail -1)
        [ -n "$SPKI" ] && break
        if journalctl -u "$SERVER_BIN" -n 50 --no-pager -o cat 2>/dev/null | grep -q " laeuft: "; then break; fi
        sleep 1
    done
    systemctl is-active --quiet "$SERVER_BIN" || abbruch "Server laeuft nicht: journalctl -u $SERVER_BIN -n 50"
    meldung "Server laeuft (journalctl -u $SERVER_BIN -f)."
    [ -n "$SPKI" ] && meldung "Schluessel-Kennung fuer das Pinning: $SPKI"
fi

if [ "$MIT_UMWANDLER" = 1 ]; then
    ENV=$KONF_ORDNER/umwandler.env
    if grep -q '@erster-start@' "$ENV"; then
        if [ -n "${SPKI:-}" ]; then sed -i "s|@erster-start@|$SPKI|" "$ENV"
        else sed -i 's| *--schluessel @erster-start@||' "$ENV"; warnung "Schluessel unbekannt, Umwandler ohne Pinning (in $ENV nachtragen)"; fi
    fi
    TOKEN=$KONF_ORDNER/umwandler.token
    if [ ! -s "$TOKEN" ] && [ "${LOKAL:-0}" = 1 ]; then
        ( umask 077
          runuser -u "$DIENST_NUTZER" -- "$BIN_ORDNER/$SERVER_BIN" token anlegen --daten "$DATEN_ORDNER" \
              --name "Umwandler $(hostname)" --rechte lesen,abspielen,umwandeln | sed -n 2p > "$TOKEN" )
        meldung "Token fuer den Umwandler angelegt ($TOKEN)"
    fi
    if [ -s "$TOKEN" ]; then
        tu systemctl enable "$UMWANDLER_BIN.service"
        tu systemctl restart "$UMWANDLER_BIN.service"
        meldung "Umwandler laeuft (journalctl -u $UMWANDLER_BIN -f)."
    else
        meldung "Umwandler eingerichtet, aber nicht gestartet: Token mit lesen,abspielen,umwandeln am Server"
        meldung "anlegen, nach $TOKEN legen (chmod 600), dann systemctl enable --now $UMWANDLER_BIN"
    fi
fi

schluss
exit 0
