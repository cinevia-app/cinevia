#!/bin/bash
# Aktualisiert einen mit installieren.sh eingerichteten Server und Umwandler. Beschreibung: docs/betrieb.md.
#
#   sudo scripts/aktualisieren.sh                      # aus ../dist bzw. neben dem Skript
#   sudo scripts/aktualisieren.sh --von /tmp/neu       # Ordner mit Binaries, *.sha256, web/, web.sha256
#   sudo scripts/aktualisieren.sh --url https://example.org/cinevia/1.0.0 --sha256 <hex> --nur server
#   sudo scripts/aktualisieren.sh --zurueck            # vorige Fassung (<programm>.alt) wieder einsetzen
#   aktualisieren.sh --auftrag /var/lib/cinevia/aktualisierung   # Helfer der Selbstaktualisierung (systemd)
#
#   --probe / --wurzel DIR   Probelauf wie bei installieren.sh
#   --nur server|umwandler   nur dieses Programm (Standard: was installiert ist)
#   --sha256 HEX             erwartete Pruefsumme (mit --nur); sonst <datei>.sha256 aus derselben Quelle
#   --arch A                 aarch64 oder x86_64 (Standard: dieser Rechner)
#
# Ablauf je Programm: Pruefsumme, --version des neuen Binaries, alte Fassung nach <programm>.alt,
# neue atomar an ihren Platz, Dienst neu starten, beim Server warten, bis GET /api/v1/server die
# neue Version meldet; sonst zurueck auf .alt. Konfiguration, Katalog und Tokens bleiben unberuehrt.
set -euo pipefail
SKRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=linux/gemeinsam.sh
source "$SKRIPT_DIR/linux/gemeinsam.sh"

VON="" URL="" SHA="" NUR="" ARCH="" ZURUECK=0 AUFTRAG=""
hilfe() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
while [ $# -gt 0 ]; do
    case "$1" in
        --probe) PROBE=1 ;;
        --wurzel) WURZEL=${2:?}; shift ;;
        --von) VON=${2:?}; shift ;;
        --url) URL=${2%/}; shift ;;
        --sha256) SHA=${2:?}; shift ;;
        --nur) NUR=${2:?}; shift ;;
        --arch) ARCH=${2:?}; shift ;;
        --zurueck) ZURUECK=1 ;;
        --auftrag) AUFTRAG=${2:?}; shift ;;
        -h|--hilfe|--help) hilfe ;;
        *) echo "Unbekannte Option: $1" >&2; hilfe 2 ;;
    esac
    shift
done
[ -n "$WURZEL" ] && WURZEL=$(cd "$WURZEL" && pwd)
braucht_root
[ -n "$ARCH" ] || ARCH=$(architektur)
[ -n "$SHA" ] && [ -z "$NUR" ] && abbruch "--sha256 gilt fuer ein Programm: --nur server oder --nur umwandler"
[ -n "$VON" ] && [ -n "$URL" ] && abbruch "--von oder --url, nicht beides"

# ---------------------------------------------------------------- Helfer der Selbstaktualisierung
# Der Server (Nutzer cinevia) hat Archiv und auftrag.json in $AUFTRAG abgelegt. Nichts davon ist
# vertrauenswuerdig: Auftrag und Archiv werden in einen Ordner nur fuer root kopiert, dort prueft das
# INSTALLIERTE Binary Signatur (Schluessel im Binary), Pruefsumme, Groesse und dass die Fassung neuer ist.
# Erst dann wird entpackt und das aktualisieren.sh aus dem Archiv eingespielt (Tausch, Web, Neustart,
# Rueckfall). Ergebnis fuer den Server in $AUFTRAG/ergebnis.json.
if [ -n "$AUFTRAG" ]; then
    A=$AUFTRAG
    ARBEIT=$(mktemp -d "${TMPDIR:-/tmp}/aktualisieren.XXXXXX")
    trap 'rm -rf "$ARBEIT"' EXIT
    ergebnis() { # ergebnis OK VERSION GRUND DETAIL
        local d; d=$(printf '%s' "$4" | tr -d '\000-\037' | cut -c1-400); d=${d//\\/\\\\}; d=${d//\"/\\\"}
        printf '{"version":"%s","ok":%s,"grund":"%s","detail":"%s"}\n' "$2" "$1" "$3" "$d" > "$ARBEIT/ergebnis.json"
        tu install -m 0640 -o root -g "$DIENST_NUTZER" "$ARBEIT/ergebnis.json" "$A/ergebnis.json.neu"
        tu mv -f "$A/ergebnis.json.neu" "$A/ergebnis.json"
        meldung "Ergebnis: ok=$1 $2 $3 $4"
    }
    # Kopieren ohne Links zu folgen (-P) und die Kopie im Ordner nur fuer root pruefen: der Nutzer cinevia
    # koennte die Datei zwischen Pruefung und Kopie gegen einen Link auf eine Datei nur fuer root tauschen.
    kopie() { rm -f "$2"; cp -P "$1" "$2" 2>/dev/null && [ -f "$2" ] && [ ! -L "$2" ]; }
    kopie "$A/auftrag.json" "$ARBEIT/auftrag.json" || abbruch "$A/auftrag.json fehlt oder ist ein Link"
    rm -f "$A/auftrag.json"
    BIN=$(ziel $BIN_ORDNER/$SERVER_BIN)
    V=$("$BIN" aktualisierung pruefen --auftrag "$ARBEIT/auftrag.json" --nur-version 2>&1 | tail -1) || {
        ergebnis false "?" signatur_falsch "Auftrag abgelehnt: $V"; exit 1; }
    case "$V" in [0-9]*.[0-9]*.[0-9]*) ;; *) ergebnis false "?" freigabe_ungueltig "Version: $V"; exit 1 ;; esac
    case "$V" in *[!0-9A-Za-z.-]*) ergebnis false "?" freigabe_ungueltig "Version: $V"; exit 1 ;; esac
    NAME=$KENNUNG-$V-linux-$ARCH
    kopie "$A/$NAME.tar.gz" "$ARBEIT/archiv.tar.gz" || { ergebnis false "$V" einspielen_fehlgeschlagen "$NAME.tar.gz fehlt oder ist ein Link"; exit 1; }
    rm -f "$A/$NAME.tar.gz"
    status=0; aus=$("$BIN" aktualisierung pruefen --auftrag "$ARBEIT/auftrag.json" --archiv "$ARBEIT/archiv.tar.gz" 2>&1) || status=$?
    case $status in
        0) ;;
        2) ergebnis false "$V" signatur_falsch "$aus"; exit 1 ;;
        3) ergebnis false "$V" pruefsumme_falsch "$aus"; exit 1 ;;
        *) ergebnis false "$V" freigabe_ungueltig "$aus"; exit 1 ;;
    esac
    tar -xzf "$ARBEIT/archiv.tar.gz" -C "$ARBEIT" || { ergebnis false "$V" freigabe_ungueltig "Archiv laesst sich nicht entpacken"; exit 1; }
    [ -x "$ARBEIT/$NAME/aktualisieren.sh" ] || { ergebnis false "$V" freigabe_ungueltig "aktualisieren.sh fehlt im Archiv"; exit 1; }
    status=0; "$ARBEIT/$NAME/aktualisieren.sh" --von "$ARBEIT/$NAME" > "$ARBEIT/lauf.log" 2>&1 || status=$?
    cat "$ARBEIT/lauf.log"
    if [ $status = 0 ]; then ergebnis true "$V" "" ""; exit 0; fi
    letzte=$(grep -v '^$' "$ARBEIT/lauf.log" | tail -1)
    if grep -q 'meldet nach dem Neustart nicht' "$ARBEIT/lauf.log"; then
        ergebnis false "$V" neue_fassung_startet_nicht "$letzte"
    else
        ergebnis false "$V" einspielen_fehlgeschlagen "$letzte"
    fi
    exit 1
fi

PROGRAMME=()
case "$NUR" in
    server) PROGRAMME=("$SERVER_BIN") ;;
    umwandler) PROGRAMME=("$UMWANDLER_BIN") ;;
    "") for p in $SERVER_BIN $UMWANDLER_BIN; do [ -f "$(ziel $BIN_ORDNER/$p)" ] && PROGRAMME+=("$p"); done ;;
    *) abbruch "--nur: server oder umwandler" ;;
esac
if [ ${#PROGRAMME[@]} -eq 0 ] && [ -f "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-server)" ] && [ ! -L "$(ziel $BIN_ORDNER/$ALTE_KENNUNG-server)" ]; then
    abbruch "hier laeuft noch $ALTE_KENNUNG-server (vor der Umbenennung): einmal sudo ./installieren.sh aus dem neuen Archiv, es holt die Installation herueber (Daten, Zugaenge, Kopplungen bleiben)"
fi
[ ${#PROGRAMME[@]} -gt 0 ] || abbruch "nichts installiert unter $(ziel $BIN_ORDNER) (erst installieren.sh)"

dienst_aktiv() { [ -z "$WURZEL" ] && [ "$PROBE" = 0 ] && systemctl is-active --quiet "$1"; }

# Server gesund mit Version $2? GET /api/v1/server ueber localhost (ohne curl: nur is-active)
server_meldet() {
    local soll=$1 konf url antwort
    konf=$KONF_ORDNER/konfiguration.json
    url="$(tls_aus "$konf")://127.0.0.1:$(port_aus "$konf")/api/v1/server"
    for _ in $(seq 1 30); do
        sleep 1
        systemctl is-active --quiet "$SERVER_BIN" || continue
        command -v curl >/dev/null || return 0
        antwort=$(curl -sk -m 3 "$url" 2>/dev/null || true)
        case "$antwort" in *"\"version\":\"$soll\""*) return 0 ;; esac
    done
    return 1
}

neu_starten() { # neu_starten PROGRAMM VERSION
    local p=$1 v=$2
    if ! dienst_aktiv "$p"; then
        system_tu systemctl daemon-reload
        meldung "$p.service laeuft nicht, kein Neustart (systemctl start $p)"; return 0
    fi
    tu systemctl restart "$p.service"
    [ "$p" = "$SERVER_BIN" ] || return 0
    server_meldet "$v"
}

# ---------------------------------------------------------------- zurueck
if [ "$ZURUECK" = 1 ]; then
    for p in "${PROGRAMME[@]}"; do
        alt=$(ziel $BIN_ORDNER/$p.alt)
        [ -f "$alt" ] || { warnung "$alt fehlt, $p bleibt"; continue; }
        tu mv -f "$(ziel $BIN_ORDNER/$p)" "$(ziel $BIN_ORDNER/$p.zurueck)"
        tu mv -f "$alt" "$(ziel $BIN_ORDNER/$p)"
        tu mv -f "$(ziel $BIN_ORDNER/$p.zurueck)" "$alt"
        meldung "$p: vorige Fassung eingesetzt (die ersetzte liegt jetzt als $p.alt)"
        watchdog_einrichten "$p"; system_tu systemctl daemon-reload
        dienst_aktiv "$p" && tu systemctl restart "$p.service"
    done
    exit 0
fi

# ---------------------------------------------------------------- holen
ARBEIT=$(mktemp -d "${TMPDIR:-/tmp}/aktualisieren.XXXXXX")
trap 'rm -rf "$ARBEIT"' EXIT
if [ -n "$URL" ]; then
    command -v curl >/dev/null || abbruch "curl fehlt"
    for p in "${PROGRAMME[@]}"; do
        meldung "Lade $URL/$p-linux-$ARCH"
        curl -fsSL -o "$ARBEIT/$p-linux-$ARCH" "$URL/$p-linux-$ARCH"
        [ -n "$SHA" ] || curl -fsSL -o "$ARBEIT/$p-linux-$ARCH.sha256" "$URL/$p-linux-$ARCH.sha256"
    done
    QUELLE=$ARBEIT
else
    if [ -z "$VON" ]; then
        if [ -f "$SKRIPT_DIR/${PROGRAMME[0]}-linux-$ARCH" ]; then VON=$SKRIPT_DIR; else VON=$SKRIPT_DIR/../dist; fi
    fi
    QUELLE=$(cd "$VON" && pwd)
fi

# ---------------------------------------------------------------- pruefen
declare -a VERSIONEN=()
for p in "${PROGRAMME[@]}"; do
    pruefsumme "$QUELLE/$p-linux-$ARCH" "$SHA"
    v="?"
    if [ "$(uname -s)" = Linux ] && [ "$ARCH" = "$(architektur)" ]; then
        # Probestart neben dem Ziel (/tmp ist oft noexec)
        probe=$(ziel $BIN_ORDNER)/.$p.probe
        cp "$QUELLE/$p-linux-$ARCH" "$probe" && chmod 0755 "$probe"
        v=$("$probe" --version 2>/dev/null | tail -1) || { rm -f "$probe"; abbruch "$p-linux-$ARCH startet hier nicht"; }
        rm -f "$probe"
        [ -n "$v" ] || abbruch "$p-linux-$ARCH --version gibt nichts aus"
    fi
    alt="?"; [ -x "$(ziel $BIN_ORDNER/$p)" ] && [ "$(uname -s)" = Linux ] && alt=$("$(ziel $BIN_ORDNER/$p)" --version 2>/dev/null | tail -1 || echo "?")
    meldung "$p: $alt -> $v"
    VERSIONEN+=("$v")
done

# ---------------------------------------------------------------- einsetzen
for i in "${!PROGRAMME[@]}"; do
    p=${PROGRAMME[$i]} v=${VERSIONEN[$i]}
    bin=$(ziel $BIN_ORDNER/$p)
    [ -f "$bin" ] && tu cp -p "$bin" "$bin.alt"
    lege_ab "$QUELLE/$p-linux-$ARCH" "$bin" 0755
    if [ -f "$SKRIPT_DIR/linux/$p.service" ] && [ -f "$(ziel $UNIT_ORDNER/$p.service)" ]; then
        lege_ab "$SKRIPT_DIR/linux/$p.service" "$(ziel $UNIT_ORDNER/$p.service)" 0644
    fi
    watchdog_einrichten "$p"
    if [ "$p" = "$SERVER_BIN" ]; then sicherung_freigeben; fi
    system_tu systemctl daemon-reload
    if ! neu_starten "$p" "$v"; then
        warnung "$p meldet nach dem Neustart nicht $v, zurueck auf die vorige Fassung"
        tu mv -f "$bin.alt" "$bin"
        watchdog_einrichten "$p"; system_tu systemctl daemon-reload
        tu systemctl restart "$p.service" || true
        abbruch "Aktualisierung von $p fehlgeschlagen (journalctl -u $p -n 50)"
    fi
    meldung "$p: $v eingesetzt (vorige Fassung: $p.alt, zurueck mit --zurueck)"
done

# Helfer der Selbstaktualisierung (Units und Werkzeug) aus derselben Fassung
if [ "${PROGRAMME[0]}" = "$SERVER_BIN" ] && [ -z "$URL" ]; then helfer_einrichten "$SKRIPT_DIR"; fi

# ---------------------------------------------------------------- Browser-Client und Doku
if [ "${PROGRAMME[0]}" = "$SERVER_BIN" ] && [ -z "$URL" ] && [ -d "$QUELLE/web" ]; then
    pruefe_liste "$QUELLE" "$QUELLE/web.sha256"
    w=$(ziel "$TEILEN_ORDNER")
    tu rm -rf "$w/web.neu"
    tu cp -R "$QUELLE/web" "$w/web.neu"
    tu rm -rf "$w/web"
    tu mv "$w/web.neu" "$w/web"
    meldung "Browser-Client erneuert ($TEILEN_ORDNER/web)"
fi
for d in "$QUELLE/betrieb.md" "$SKRIPT_DIR/../docs/betrieb.md"; do
    [ -f "$d" ] && [ -d "$(ziel "$TEILEN_ORDNER")" ] && { lege_ab "$d" "$(ziel "$TEILEN_ORDNER/betrieb.md")" 0644; break; }
done
exit 0
