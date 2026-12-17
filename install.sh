#!/bin/bash
# Cinevia installieren: ein Weg fuer Raspberry Pi OS, Debian und Ubuntu (arm64/aarch64 und amd64/x86_64).
# Anleitung: docs/installation.md (deutsch), docs/installation.en.md (englisch).
#
#   curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash
#   sudo ./install.sh                          aus einem entpackten Archiv oder dem Quellbaum (dist/)
#   sudo ./install.sh --quelle /srv/filme      ohne Rueckfrage nach dem Ordner
#
#   --quelle DIR      Ordner mit Filmen (mehrfach); sonst Rueckfrage, leer = spaeter im Browser
#   --archiv DATEI    cinevia-<version>-linux-<arch>.tar.gz statt Herunterladen (daneben SHA256SUMS, oder --sha256)
#   --sha256 HEX      erwartete Pruefsumme von --archiv
#   --von DIR         entpacktes Archiv oder Ordner mit den Binaries (wie dist/ nach scripts/baue-linux.sh)
#   --url ADRESSE     Ort der Veroeffentlichung (Standard: neueste auf GitHub; auch file:// fuer Tests)
#   --ohne-fragen     keine Rueckfragen (auch ohne Terminal, etwa per Ansible)
#   --kopplung SEK    so lange auf das erste Geraet warten und seinen Kopplungscode zeigen (Standard 300 mit
#                     Terminal, sonst 0)
#   --probe           nur zeigen, was geschaehe (auch ohne root und auf macOS)
#   weitere Optionen gehen an installieren.sh (etwa --port, --ohne-umwandler, --ohne-platten, --deinstallieren)
#
# Was geschieht: System pruefen (Linux mit systemd, Architektur, Platz, Werkzeuge), Archiv holen und gegen
# SHA256SUMS pruefen, Ordner mit den Filmen erfragen, dann installieren.sh aus dem Archiv: Systemnutzer cinevia,
# Dienst cinevia-server (und cinevia-umwandler mit ffmpeg), Konfiguration in /etc/cinevia, Daten in /var/lib/cinevia.
# Eine Installation unter dem alten Namen (Filmhort) zieht dabei um; Zugaenge und Kopplungen bleiben.
# Zum Schluss: Adresse der Einrichtung im Browser und, sobald sich ein Geraet meldet, sein Kopplungscode.
# Mit sh gestartet (sudo sh install.sh): unter bash neu starten; per Pipe (curl ... | sudo sh) geht das nicht.
if [ -z "${BASH_VERSION:-}" ]; then
    if [ -f "$0" ] && command -v bash >/dev/null 2>&1; then exec bash "$0" "$@"; fi
    echo "Fehler: install.sh braucht bash: curl -fsSL <adresse>/install.sh | sudo bash" >&2; exit 1
fi
set -euo pipefail

URL=${CINEVIA_URL:-https://github.com/cinevia-app/cinevia/releases/latest/download}
QUELLEN=() WEITER=() ARCHIV="" VON="" SHA="" FRAGEN=auto KOPPLUNG="" PROBE=0 DEINSTALL=0
while [ $# -gt 0 ]; do
    case "$1" in
        --quelle) QUELLEN+=("${2:?}"); shift ;;
        --archiv) ARCHIV=${2:?}; shift ;;
        --von) VON=${2:?}; shift ;;
        --sha256) SHA=${2:?}; shift ;;
        --url) URL=${2%/}; shift ;;
        --ohne-fragen) FRAGEN=0 ;;
        --kopplung) KOPPLUNG=${2:?}; shift ;;
        --probe) PROBE=1; WEITER+=("$1") ;;
        --deinstallieren) DEINSTALL=1; WEITER+=("$1") ;;
        -h|--hilfe|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        *) WEITER+=("$1") ;;
    esac
    shift
done

meldung() { printf '%s\n' "$*"; }
warnung() { printf 'Warnung: %s\n' "$*" >&2; }
abbruch() { printf 'Fehler: %s\n' "$*" >&2; exit 1; }

# Rueckfragen ueber das Terminal, auch wenn das Skript per Pipe kommt (curl | sudo bash: stdin ist die Pipe)
TTY=""
if [ "$FRAGEN" != 0 ] && [ -r /dev/tty ] && [ -w /dev/tty ] && { : < /dev/tty; } 2>/dev/null; then TTY=/dev/tty; fi
[ "$FRAGEN" = auto ] && { [ -n "$TTY" ] && FRAGEN=1 || FRAGEN=0; }
frage() { local antwort=""; printf '%s' "$1" > "$TTY"; IFS= read -r antwort < "$TTY" || true; printf '%s' "$antwort"; }
[ -n "$KOPPLUNG" ] || { [ "$FRAGEN" = 1 ] && KOPPLUNG=300 || KOPPLUNG=0; }

# ---------------------------------------------------------------- System
meldung "== Cinevia: System pruefen"
SYSTEM=$(uname -s)
case "$(uname -m)" in
    aarch64|arm64) ARCH=aarch64 ;;
    x86_64|amd64) ARCH=x86_64 ;;
    *) abbruch "Architektur $(uname -m) wird nicht unterstuetzt (nur arm64 und amd64; ein Raspberry Pi braucht ein 64-Bit-System)" ;;
esac
if [ "$SYSTEM" = Linux ]; then
    NAME="Linux"
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        NAME=$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-$ID}")
        ART=$(. /etc/os-release && printf '%s %s' "${ID:-}" "${ID_LIKE:-}")
        case " $ART " in *" debian "*|*" ubuntu "*|*" raspbian "*) ;;
            *) warnung "$NAME ist nicht Debian, Ubuntu oder Raspberry Pi OS; es geht meist trotzdem (systemd noetig)" ;;
        esac
    fi
    meldung "System: $NAME, $ARCH"
    if [ "$PROBE" = 0 ]; then
        [ "$(id -u)" = 0 ] || abbruch "bitte mit sudo aufrufen (Probelauf ohne root: --probe)"
        command -v systemctl >/dev/null && [ -d /run/systemd/system ] || abbruch "systemd laeuft nicht; ohne systemd: Docker (docs/installation.md)"
        SD=$(systemctl --version 2>/dev/null | awk 'NR == 1 { print $2 }')
        [ "${SD:-0}" -ge 248 ] 2>/dev/null || warnung "systemd ${SD:-?} ist alt (getestet ab 248); die Haertung der Unit kann fehlen"
        for o in /usr/local /var/lib; do
            frei=$(df -Pm "$o" 2>/dev/null | awk 'NR == 2 { print $4 }')
            [ "${frei:-0}" -ge 200 ] || abbruch "in $o sind nur ${frei:-?} MB frei (mindestens 200 MB)"
        done
    fi
elif [ "$PROBE" = 1 ]; then
    meldung "System: $SYSTEM, $ARCH (Probelauf; installiert wird nur unter Linux)"
else
    abbruch "Cinevia als Dienst laeuft unter Linux; auf $SYSTEM: Docker (docs/installation.md) oder Probelauf mit --probe"
fi
for w in tar sha256sum; do
    command -v "$w" >/dev/null || [ "$w" = sha256sum ] || abbruch "$w fehlt (sudo apt install $w)"
done
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

# ---------------------------------------------------------------- Archiv
HIER=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)
ARBEIT=""
aufraeumen() { [ -n "$ARBEIT" ] && rm -rf "$ARBEIT"; return 0; }
trap aufraeumen EXIT
BUNDLE=""
if [ -n "$VON" ]; then
    [ -d "$VON" ] || abbruch "--von: $VON ist kein Ordner"
    VON=$(cd "$VON" && pwd)
    if [ -f "$VON/installieren.sh" ]; then BUNDLE=$VON
    elif [ -f "$HIER/scripts/installieren.sh" ]; then BUNDLE=$HIER/scripts; WEITER+=(--von "$VON")
    elif [ -f "$HIER/installieren.sh" ]; then BUNDLE=$HIER; WEITER+=(--von "$VON")
    else abbruch "--von: installieren.sh nicht gefunden"; fi
elif [ -z "$ARCHIV" ] && [ -f "$HIER/installieren.sh" ] && [ -f "$HIER/cinevia-server-linux-$ARCH" ]; then
    BUNDLE=$HIER                                   # entpacktes Archiv
elif [ -z "$ARCHIV" ] && [ -f "$HIER/scripts/installieren.sh" ] && [ -f "$HIER/dist/cinevia-server-linux-$ARCH" ]; then
    BUNDLE=$HIER/scripts; WEITER+=(--von "$HIER/dist")   # Quellbaum mit gebautem dist/
fi
if [ -z "$BUNDLE" ] && [ "$DEINSTALL" = 0 ]; then
    ARBEIT=$(mktemp -d "${TMPDIR:-/tmp}/cinevia-install.XXXXXX")
    if [ -z "$ARCHIV" ]; then
        command -v curl >/dev/null || abbruch "curl fehlt (sudo apt install curl)"
        meldung "== Herunterladen von $URL"
        curl -fsSL -o "$ARBEIT/SHA256SUMS" "$URL/SHA256SUMS" || abbruch "$URL/SHA256SUMS nicht erreichbar"
        NAME_A=$(awk -v a="$ARCH" '$2 ~ "^cinevia-[0-9][^ ]*-linux-" a "\\.tar\\.gz$" { print $2 }' "$ARBEIT/SHA256SUMS" | tail -1)
        [ -n "$NAME_A" ] || abbruch "kein Archiv fuer $ARCH in $URL/SHA256SUMS"
        SHA=$(awk -v n="$NAME_A" '$2 == n { print $1 }' "$ARBEIT/SHA256SUMS")
        curl -fsSL -o "$ARBEIT/$NAME_A" "$URL/$NAME_A" || abbruch "$URL/$NAME_A nicht erreichbar"
        ARCHIV=$ARBEIT/$NAME_A
    else
        [ -f "$ARCHIV" ] || abbruch "$ARCHIV fehlt"
        if [ -z "$SHA" ] && [ -f "$(dirname "$ARCHIV")/SHA256SUMS" ]; then
            SHA=$(awk -v n="$(basename "$ARCHIV")" '$2 == n { print $1 }' "$(dirname "$ARCHIV")/SHA256SUMS")
        fi
        [ -n "$SHA" ] || abbruch "keine Pruefsumme fuer $ARCHIV (SHA256SUMS daneben oder --sha256)"
    fi
    IST=$(sha "$ARCHIV")
    [ "$IST" = "$SHA" ] || abbruch "Pruefsumme von $(basename "$ARCHIV") falsch: $IST statt $SHA"
    meldung "Pruefsumme ok: $(basename "$ARCHIV")"
    tar -xzf "$ARCHIV" -C "$ARBEIT"
    BUNDLE=$(find "$ARBEIT" -mindepth 1 -maxdepth 1 -type d -name 'cinevia-*-linux-*' | head -1)
    [ -n "$BUNDLE" ] && [ -f "$BUNDLE/installieren.sh" ] || abbruch "Archiv ohne installieren.sh"
elif [ -z "$BUNDLE" ]; then
    abbruch "zum Deinstallieren install.sh aus dem entpackten Archiv aufrufen (oder: sudo apt remove cinevia)"
fi

# ---------------------------------------------------------------- Ordner mit den Filmen
vorschlaege() { # eingehaengte Platten mit Platz, ohne System
    df -P -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null \
        | awk 'NR > 1 && $2 > 8000000 && $6 != "/" && $6 !~ "^/(boot|run|sys|proc|dev|snap|var/lib/docker)" { print $6 }' \
        | head -8 || true
}
if [ "$DEINSTALL" = 0 ] && [ ${#QUELLEN[@]} -eq 0 ] && [ "$FRAGEN" = 1 ]; then
    meldung ""
    meldung "Wo liegen deine Filme? Ein Ordner auf diesem Rechner oder einer eingehaengten Platte."
    v=$(vorschlaege); [ -n "$v" ] && { meldung "Eingehaengt:"; printf '    %s\n' $v; }
    meldung "(Leer lassen: angesteckte Platten haengt das Skript unter /srv/cinevia ein, die Ordner waehlst du im Browser.)"
    while :; do
        q=$(frage "Ordner: ")
        [ -n "$q" ] || break
        if [ "${q:0:1}" = / ] && [ -d "$q" ]; then QUELLEN+=("$q"); meldung "Gemerkt: $q"; break; fi
        meldung "$q ist kein Ordner (absoluter Pfad, etwa /srv/filme)"
    done
fi

# ---------------------------------------------------------------- installieren.sh
ARGS=()
for q in "${QUELLEN[@]+"${QUELLEN[@]}"}"; do ARGS+=(--quelle "$q"); done
meldung ""
meldung "== Installieren ($BUNDLE/installieren.sh)"
"$BUNDLE/installieren.sh" "${ARGS[@]+"${ARGS[@]}"}" "${WEITER[@]+"${WEITER[@]}"}"
[ "$DEINSTALL" = 1 ] && exit 0
[ "$PROBE" = 1 ] && { meldung "Probelauf: nichts geaendert."; exit 0; }

# ---------------------------------------------------------------- Kopplungscode
# Meldet sich ein Geraet (App: Server waehlen, "Koppeln"), schreibt der Server "Kopplung ...: Geraet ... meldet sich.
# Code 123456, gueltig bis ..." ins Journal (nur dort und in der Web-Oberflaeche). Den Code tippt man am Geraet ein.
if [ "$KOPPLUNG" -gt 0 ] 2>/dev/null && systemctl is-active --quiet cinevia-server; then
    meldung ""
    meldung "== Koppeln: oeffne jetzt die Cinevia-App auf Fernseher oder Telefon (gleiches Netz) und waehle diesen Server."
    meldung "   Der Code erscheint hier (warte hoechstens $KOPPLUNG s; Abbrechen mit Strg+C, spaeter: sudo cinevia-server kopplung)."
    zeile=$(timeout "$KOPPLUNG" journalctl -u cinevia-server -f -n 0 -o cat 2>/dev/null | grep -m1 -E '^Kopplung .* Code [0-9A-Z-]+' || true)
    if [ -n "$zeile" ]; then
        code=$(sed -E 's/.* Code ([0-9A-Z-]+).*/\1/' <<< "$zeile")
        geraet=$(sed -nE 's/.*Geraet "([^"]*)".*/\1/p' <<< "$zeile")
        meldung ""
        meldung "   Kopplungscode fuer ${geraet:-das Geraet}:  $code"
        meldung "   Gib ihn am Geraet ein (gueltig 5 Minuten). Wieder anzeigen: sudo cinevia-server kopplung"
    else
        meldung "   Kein Geraet hat sich gemeldet. Spaeter zeigt sudo cinevia-server kopplung den Code (oder /web/#/kopplung im Browser)."
    fi
fi
meldung ""
meldung "Hilfe per KI (MCP: Werkzeuge diagnose und bericht_erstellen) und bei Fehlern: docs/installation.md"
