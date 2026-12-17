#!/usr/bin/env bash
# Freigabe-Probe (Auftrag 29 Punkt 4, docs/betrieb.md "Erste Freigabe in zehn Minuten"): fuehrt Ende zu Ende vor,
# was die erste echte Freigabe braucht, aber nur mit WEGWERFSCHLUESSELN unter /tmp. Die echten Schluessel in
# ~/.filmhort-freigabe liest, nutzt und veraendert die Probe nie; sie veroeffentlicht nichts und spricht keinen
# fremden Rechner an (Kanal und Server nur auf 127.0.0.1).
#
#   scripts/zeitgrenze 2400 scripts/freigabe-probe.sh [--bericht pruefen/berichte/freigabe-probe-JJJJ-MM-TT]
#
# Schritte:
#   1. Probe-Bau des Servers (-DFREIGABE_PROBE, eigener Build-Pfad): nur er nimmt Schluessel, Plattform und
#      Version aus der Umgebung (Sources/filmhort-server/Aktualisierung/Probe.swift). Kein Auslieferungsbau.
#   2. Zwei Wegwerf-Schluesselpaare mit `cinevia-server aktualisierung schluessel` (A vertraut, B fremd).
#   3. Die echten Linux-Archive aus dist/ (scripts/baue-linux.sh) mit A signieren (`aktualisierung liste`) und
#      wie der Helfer als root pruefen (`aktualisierung pruefen`): gut, fremder Schluessel (Exit 2),
#      veraendertes Archiv (Exit 3).
#   4. Lokaler Kanal (python3 -m http.server auf 127.0.0.1) und eine Testinstanz des Servers im Weg `selbst`
#      (Binary beschreibbar, ohne TLS, ohne Bonjour, ohne Abgleich). Je Fall eine Freigabeliste:
#      fremde Signatur (nichts geladen), falsche Pruefsumme, Archiv groesser als signiert, neue Fassung startet
#      nach dem Tausch nicht (Rueckfall), dann die gute Freigabe: getauscht, `.alt` da, nach dem Neustart
#      meldet der Server die neue Version und `fertig`.
#   5. Ruecksicht auf Zuschauer (Server-Sitzung 42): eine zweite Testinstanz "wie unter systemd" (INVOCATION_ID
#      gesetzt, Neustart nach Exit 75, Wartefrist 8 s statt 10 min, Ankuendigung 6 s) und dagegen der Pruefpunkt
#      S74 mit --neustart-probe (pruefen/.build/debug/protokoll-pruefen): wartet auf einen Stream, stream_laeuft,
#      409, trotz_stream, Ereignis server.neustart_angekuendigt, Neustart nicht vor der Ansage, neue Fassung.
#   6. Bericht (Markdown) mit jedem Schritt.
#
# Die "neue Fassung" im Archiv ist ein kleines Startprogramm, das die Probe-Version setzt und das Probe-Binary
# startet (ein zweiter Bau nur fuer eine andere Versionsnummer waere teuer und zeigt nichts anderes).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
ZG="$REPO/scripts/zeitgrenze"
P=${FREIGABE_PROBE_ORDNER:-/tmp/filmhort-freigabe-probe}
BAU=${FREIGABE_PROBE_BAU:-/tmp/filmhort-probe-bau}
BERICHT="pruefen/berichte/freigabe-probe-$(date +%Y-%m-%d)"
while [ $# -gt 0 ]; do
    case $1 in
        --bericht) BERICHT=${2:?}; shift ;;
        -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
        *) echo "unbekannt: $1" >&2; exit 64 ;;
    esac
    shift
done

case "$P" in /tmp/*|/private/tmp/*) ;; *) echo "Probe-Ordner muss unter /tmp liegen: $P" >&2; exit 64 ;; esac
case "$P" in *filmhort-freigabe/*|*/.filmhort-freigabe*) echo "nie im Ordner der echten Schluessel" >&2; exit 64 ;; esac

ZEILEN=()
FEHLER=0
schritt() { # schritt "Was" "erwartet" "erhalten" ok|fehler
    ZEILEN+=("| $1 | $2 | $3 | $4 |")
    [ "$4" = ok ] || FEHLER=$((FEHLER + 1))
    printf '%-6s %s: %s\n' "$4" "$1" "$3"
}
pruefe() { # pruefe "Was" "erwartet" "erhalten" -> ok, wenn gleich
    if [ "$2" = "$3" ]; then schritt "$1" "$2" "$3" ok; else schritt "$1" "$2" "$3" fehler; fi
}
summe() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
json() { python3 -I -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d.get(k) if isinstance(d, dict) else None
print("" if d is None else (str(d).lower() if isinstance(d, bool) else d))' "$1"; }

SERVER_PID="" KANAL_PID="" DIENST_PID=""
dienst_stoppen() {
    [ -n "$DIENST_PID" ] || return 0
    kill "$DIENST_PID" 2>/dev/null; wait "$DIENST_PID" 2>/dev/null; DIENST_PID=""
    pkill -f -- "--daten $P/daten2 " 2>/dev/null
    return 0
}
aufraeumen() {
    dienst_stoppen
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
    [ -n "$KANAL_PID" ] && { kill "$KANAL_PID" 2>/dev/null; wait "$KANAL_PID" 2>/dev/null; }
    # Wegwerfschluessel nicht liegen lassen
    rm -rf "$P/schluessel"
}
trap aufraeumen EXIT

rm -rf "$P"
mkdir -p "$P"/{schluessel,kanal,inst/web,daten,quelle,bau,neu}
chmod 700 "$P/schluessel"
printf 'probe' > "$P/quelle/probe.mkv"

# ------------------------------------------------------------------ 1. Probe-Bau
echo "1. Probe-Bau nach $BAU"
"$ZG" 1500 swift build --build-path "$BAU" -Xswiftc -DFREIGABE_PROBE --product cinevia-server > "$P/bau.log" 2>&1
B="$(swift build --build-path "$BAU" -Xswiftc -DFREIGABE_PROBE --show-bin-path)/cinevia-server"
[ -x "$B" ] || { tail -20 "$P/bau.log"; echo "Probe-Bau fehlgeschlagen" >&2; exit 1; }
V_ALT=$("$B" --version)
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) PL=macos-aarch64 ;; Darwin-x86_64) PL=macos-x86_64 ;;
    Linux-aarch64) PL=linux-aarch64 ;; Linux-x86_64) PL=linux-x86_64 ;; *) echo "Plattform unbekannt" >&2; exit 1 ;;
esac
schritt "Probe-Bau" "cinevia-server mit -DFREIGABE_PROBE" "$V_ALT, $PL, $(summe "$B" | cut -c1-12)…" ok

# ------------------------------------------------------------------ 2. Wegwerfschluessel
PUB_A=$("$B" aktualisierung schluessel --ausgabe "$P/schluessel/geheim-a")
PUB_B=$("$B" aktualisierung schluessel --ausgabe "$P/schluessel/geheim-b")
m=$(stat -f %Lp "$P/schluessel/geheim-a" 2>/dev/null || stat -c %a "$P/schluessel/geheim-a")
pruefe "Wegwerfschluessel A und B (Modus)" "600" "$m"
"$B" aktualisierung schluessel --ausgabe "$P/schluessel/geheim-a" >/dev/null 2>&1 && x=ueberschrieben || x=abgelehnt
pruefe "Schluessel ueberschreibt keinen vorhandenen" "abgelehnt" "$x"

# ------------------------------------------------------------------ 3. echte Linux-Archive wie der Helfer
DIST_ARCHIVE=$(ls dist/filmhort-*-linux-*.tar.gz 2>/dev/null)
if [ -z "$DIST_ARCHIVE" ]; then
    schritt "Linux-Archive aus dist/" "vorhanden (scripts/baue-linux.sh)" "keine, Schritt 3 uebersprungen" fehler
else
    DV=$(basename "$(echo "$DIST_ARCHIVE" | head -1)" | sed -E 's/^filmhort-(.*)-linux-[a-z0-9_]+\.tar\.gz$/\1/')
    # shellcheck disable=SC2086
    FILMHORT_PROBE_SCHLUESSEL=$PUB_A "$B" aktualisierung liste --schluessel "$P/schluessel/geheim-a" --version "$DV" \
        --url-basis "https://beispiel.invalid/releases" --hinweis "Probe" $DIST_ARCHIVE > "$P/linux-freigaben.json" 2> "$P/liste.err"
    n=$(json freigaben < "$P/linux-freigaben.json" | grep -o "plattform" | wc -l | tr -d ' ')
    pruefe "Freigabeliste fuer dist/ ($DV)" "$(echo "$DIST_ARCHIVE" | wc -l | tr -d ' ') Archive signiert" "$n Archive signiert"
    for a in $DIST_ARCHIVE; do
        apl=$(basename "$a" | sed -E 's/^filmhort-.*-(linux-[a-z0-9_]+)\.tar\.gz$/\1/')
        python3 -I - "$P/linux-freigaben.json" "$apl" "$a" > "$P/auftrag-$apl.json" <<'PY'
import json, sys
l = json.load(open(sys.argv[1])); e = l["freigaben"][0]
a = next(x for x in e["archive"] if x["plattform"] == sys.argv[2])
print(json.dumps({"version": e["version"], "plattform": a["plattform"], "archiv": sys.argv[3], "sha256": a["sha256"],
                  "groesse": a["groesse"], "signatur": a["signatur"]}))
PY
        umg=(FILMHORT_PROBE_PLATTFORM="$apl" FILMHORT_PROBE_VERSION=0.0.1)
        aus=$(env "${umg[@]}" FILMHORT_PROBE_SCHLUESSEL="$PUB_A" "$B" aktualisierung pruefen --auftrag "$P/auftrag-$apl.json" 2>&1); st=$?
        pruefe "Helfer-Pruefung $apl, Schluessel A ($(echo "$aus" | tail -1 | cut -c1-50))" "Exit 0" "Exit $st"
        env "${umg[@]}" FILMHORT_PROBE_SCHLUESSEL="$PUB_B" "$B" aktualisierung pruefen --auftrag "$P/auftrag-$apl.json" >/dev/null 2>&1; st=$?
        pruefe "Helfer-Pruefung $apl, nur Schluessel B" "Exit 2 (Signatur)" "Exit $st$( [ $st = 2 ] && echo ' (Signatur)')"
        cp "$a" "$P/veraendert.tar.gz"; printf 'x' | dd of="$P/veraendert.tar.gz" bs=1 seek=100 conv=notrunc 2>/dev/null
        env "${umg[@]}" FILMHORT_PROBE_SCHLUESSEL="$PUB_A" "$B" aktualisierung pruefen --auftrag "$P/auftrag-$apl.json" --archiv "$P/veraendert.tar.gz" >/dev/null 2>&1; st=$?
        pruefe "Helfer-Pruefung $apl, ein Byte veraendert" "Exit 3 (Pruefsumme)" "Exit $st$( [ $st = 3 ] && echo ' (Pruefsumme)')"
        env FILMHORT_PROBE_PLATTFORM="$apl" FILMHORT_PROBE_VERSION="$DV" FILMHORT_PROBE_SCHLUESSEL="$PUB_A" "$B" aktualisierung pruefen --auftrag "$P/auftrag-$apl.json" >/dev/null 2>&1; st=$?
        pruefe "Helfer-Pruefung $apl, Fassung nicht neuer" "Exit 1" "Exit $st"
        rm -f "$P/veraendert.tar.gz"
    done
fi

# ------------------------------------------------------------------ 4. Kanal und Testinstanz (Weg selbst)
frei() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
KPORT=$(frei); SPORT=$(frei)
(cd "$P/kanal" && exec python3 -I -m http.server "$KPORT" --bind 127.0.0.1) > "$P/kanal.log" 2>&1 &
KANAL_PID=$!
KANAL="http://127.0.0.1:$KPORT"

cp "$B" "$P/inst/cinevia-server"; chmod 755 "$P/inst/cinevia-server"
cp "$B" "$P/neu/cinevia-server"
printf 'alt' > "$P/inst/web/index.html"
printf '{"aktualisierungKanal": "%s/freigaben.json", "abgleich": false}\n' "$KANAL" > "$P/daten/konfiguration.json"
TOKEN=$("$P/inst/cinevia-server" token anlegen --daten "$P/daten" --name Probe --rechte verwalten 2>&1 | grep -o 'mh1_[A-Za-z0-9_-]*' | head -1)
[ -n "$TOKEN" ] || { echo "Token fuer die Testinstanz fehlt" >&2; exit 1; }
API="http://127.0.0.1:$SPORT/api/v1"
api() { curl -s --max-time 20 -H "Authorization: Bearer $TOKEN" "$@"; }

starte() {
    (cd "$P" && FILMHORT_PROBE_SCHLUESSEL=$PUB_A exec "$P/inst/cinevia-server" starten --quelle "$P/quelle" --daten "$P/daten" \
        --port "$SPORT" --adresse 127.0.0.1 --ohne-tls --ohne-bonjour --log-stufe info) >> "$P/server.log" 2>&1 &
    SERVER_PID=$!
    for _ in $(seq 1 60); do curl -s --max-time 2 "$API/gesundheit" >/dev/null 2>&1 && return 0; sleep 0.5; done
    echo "Testinstanz antwortet nicht" >&2; tail -20 "$P/server.log" >&2; exit 1
}
stoppe() { kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""; }

# Archiv wie scripts/baue-linux.sh: Ordner filmhort-<v>-<pl> mit Server (hier Startprogramm), .sha256, web/.
# art: gut | startet_nicht (meldet die Version nur ausserhalb von inst/: die Probe vor dem Tausch besteht,
# die danach nicht -> Rueckfall)
baue_archiv() { # baue_archiv VERSION ART
    local v=$1 art=$2 o="$P/bau/filmhort-$1-$PL"
    rm -rf "$o"; mkdir -p "$o/web"
    if [ "$art" = startet_nicht ]; then
        printf '#!/bin/sh\ncase "$0" in */inst/*) echo "startet hier nicht" >&2; exit 3 ;; esac\n[ "$1" = --version ] && { echo %s; exit 0; }\nexit 3\n' "$v" > "$o/cinevia-server-$PL"
    else
        printf '#!/bin/sh\nFILMHORT_PROBE_VERSION=%s exec %s "$@"\n' "$v" "$P/neu/cinevia-server" > "$o/cinevia-server-$PL"
    fi
    chmod 755 "$o/cinevia-server-$PL"
    printf '%s  cinevia-server-%s\n' "$(summe "$o/cinevia-server-$PL")" "$PL" > "$o/cinevia-server-$PL.sha256"
    printf 'neu %s' "$v" > "$o/web/index.html"
    tar -czf "$P/kanal/filmhort-$v-$PL.tar.gz" -C "$P/bau" "filmhort-$v-$PL"
}
liste() { # liste VERSION SCHLUESSEL
    FILMHORT_PROBE_SCHLUESSEL=$PUB_A "$B" aktualisierung liste --schluessel "$P/schluessel/$2" --version "$1" --url-basis "$KANAL" \
        --hinweis "Probe $1" "$P/kanal/filmhort-$1-$PL.tar.gz" > "$P/kanal/freigaben.json" 2>> "$P/liste.err"
}
lauf() { # lauf VERSION -> Stand am Ende (JSON in $P/stand.json)
    api -X POST "$API/aktualisierung/pruefen" > "$P/geprueft.json"
    api -X POST -H 'Content-Type: application/json' -d "{\"version\":\"$1\"}" "$API/aktualisierung/einspielen" > "$P/einspielen.json"
    for _ in $(seq 1 240); do
        api "$API/aktualisierung" > "$P/stand.json"
        case $(json zustand < "$P/stand.json") in laeuft) sleep 0.5 ;; *) break ;; esac
    done
}
geladen() { grep -c "GET /filmhort-$1-$PL.tar.gz" "$P/kanal.log"; }

starte
pruefe "Testinstanz: Weg" "selbst" "$(api "$API/aktualisierung" | json weg)"
pruefe "Testinstanz: Version" "$V_ALT" "$(curl -s --max-time 5 "$API/server" | json software.version)"
INST_VORHER=$(summe "$P/inst/cinevia-server")

# a) fremde Signatur: wird erkannt, bevor etwas geladen wird
baue_archiv 0.3.1-probe.1 gut; liste 0.3.1-probe.1 geheim-b; lauf 0.3.1-probe.1
pruefe "a) fremde Signatur: verfuegbar gemeldet" "0.3.1-probe.1" "$(json verfuegbar.version < "$P/geprueft.json")"
pruefe "a) fremde Signatur: Ergebnis" "fehlgeschlagen signatur_falsch" "$(json zustand < "$P/stand.json") $(json grund < "$P/stand.json")"
pruefe "a) fremde Signatur: Archiv geladen" "0 mal" "$(geladen 0.3.1-probe.1) mal"
pruefe "a) fremde Signatur: Programm unveraendert" "$INST_VORHER" "$(summe "$P/inst/cinevia-server")"

# b) richtige Signatur, aber das Archiv im Kanal wurde danach veraendert (gleiche Groesse)
baue_archiv 0.3.1-probe.2 gut; liste 0.3.1-probe.2 geheim-a
printf 'x' | dd of="$P/kanal/filmhort-0.3.1-probe.2-$PL.tar.gz" bs=1 seek=200 conv=notrunc 2>/dev/null
lauf 0.3.1-probe.2
pruefe "b) Archiv veraendert: Ergebnis" "fehlgeschlagen pruefsumme_falsch" "$(json zustand < "$P/stand.json") $(json grund < "$P/stand.json")"
pruefe "b) Archiv veraendert: Programm unveraendert" "$INST_VORHER" "$(summe "$P/inst/cinevia-server")"

# c) Kanal liefert mehr als signiert: Abbruch nach der signierten Groesse
baue_archiv 0.3.1-probe.3 gut; liste 0.3.1-probe.3 geheim-a
head -c 1048576 /dev/zero >> "$P/kanal/filmhort-0.3.1-probe.3-$PL.tar.gz"
lauf 0.3.1-probe.3
pruefe "c) Archiv groesser als signiert: Ergebnis" "fehlgeschlagen laden_abgebrochen" "$(json zustand < "$P/stand.json") $(json grund < "$P/stand.json")"
pruefe "c) nichts liegen geblieben" "0 Archive" "$(find "$P/daten/aktualisierung" -name '*.tar.gz' | wc -l | tr -d ' ') Archive"

# d) neue Fassung startet nach dem Tausch nicht: Rueckfall auf das Vorige
baue_archiv 0.3.1-probe.4 startet_nicht; liste 0.3.1-probe.4 geheim-a; lauf 0.3.1-probe.4
pruefe "d) startet nach dem Tausch nicht: Ergebnis" "fehlgeschlagen neue_fassung_startet_nicht" "$(json zustand < "$P/stand.json") $(json grund < "$P/stand.json")"
pruefe "d) Rueckfall: Programm wie vorher" "$INST_VORHER" "$(summe "$P/inst/cinevia-server")"
pruefe "d) Rueckfall: Web-Client wie vorher" "alt" "$(cat "$P/inst/web/index.html")"

# e) gute Freigabe: laden, pruefen, tauschen, .alt, Neustart
baue_archiv 0.3.1-probe.5 gut; liste 0.3.1-probe.5 geheim-a; lauf 0.3.1-probe.5
pruefe "e) gute Freigabe: Ergebnis" "fertig, Neustart noetig" "$(json zustand < "$P/stand.json"), Neustart $( [ "$(json neustart_noetig < "$P/stand.json")" = true ] && echo noetig || echo nicht)"
pruefe "e) Programm meldet" "0.3.1-probe.5" "$("$P/inst/cinevia-server" --version 2>&1)"
pruefe "e) Vorige Fassung als .alt" "$INST_VORHER" "$(summe "$P/inst/cinevia-server.alt" 2>/dev/null)"
pruefe "e) Web-Client getauscht, voriger als web.alt" "neu 0.3.1-probe.5 / alt" "$(cat "$P/inst/web/index.html") / $(cat "$P/inst/web.alt/index.html" 2>/dev/null)"
pruefe "e) Archiv aufgeraeumt" "0 Archive" "$(find "$P/daten/aktualisierung" -name '*.tar.gz' | wc -l | tr -d ' ') Archive"
stoppe
starte
pruefe "e) nach dem Neustart: Version" "0.3.1-probe.5" "$(curl -s --max-time 5 "$API/server" | json software.version)"
pruefe "e) nach dem Neustart: Stand" "fertig" "$(api "$API/aktualisierung" | json zustand)"
a=$(api "$API/audit?limit=50" | python3 -I -c 'import json,sys; print(",".join(e.get("art","") for e in json.load(sys.stdin).get("eintraege",[]) if e.get("art","").startswith("aktualisierung")))')
pruefe "e) Audit" "aktualisierung (5), _fehlgeschlagen (4), _fertig (2)" \
    "aktualisierung ($(echo "$a" | tr ',' '\n' | grep -cx aktualisierung)), _fehlgeschlagen ($(echo "$a" | tr ',' '\n' | grep -cx aktualisierung_fehlgeschlagen)), _fertig ($(echo "$a" | tr ',' '\n' | grep -cx aktualisierung_fertig))"
stoppe

# ------------------------------------------------------------------ 5. Ruecksicht auf Zuschauer (S74)
# Eigene Instanz: frisches Programm und Datenverzeichnis, gestartet wie von systemd mit Restart=on-failure
# (INVOCATION_ID gesetzt -> Weg selbst mit Neustart; nach Exit 75 startet die Schleife neu).
PRUEF=${FREIGABE_PROBE_PRUEFEN:-$REPO/pruefen/.build/debug/protokoll-pruefen}
if [ ! -x "$PRUEF" ]; then
    schritt "f) S74 mit --neustart-probe" "protokoll-pruefen gebaut (cd pruefen && swift build)" "fehlt: $PRUEF" fehler
else
    mkdir -p "$P/inst2/web" "$P/daten2"
    cp "$B" "$P/inst2/cinevia-server"; chmod 755 "$P/inst2/cinevia-server"
    printf 'alt' > "$P/inst2/web/index.html"
    printf '{"aktualisierungKanal": "%s/freigaben.json", "abgleich": false}\n' "$KANAL" > "$P/daten2/konfiguration.json"
    TOKEN2=$("$P/inst2/cinevia-server" token anlegen --daten "$P/daten2" --name S74 --rechte lesen,abspielen,verwalten 2>&1 | grep -o 'mh1_[A-Za-z0-9_-]*' | head -1)
    SPORT2=$(frei)
    API2="http://127.0.0.1:$SPORT2/api/v1"
    dienst() {
        while :; do
            (cd "$P" && INVOCATION_ID=freigabe-probe FILMHORT_PROBE_SCHLUESSEL=$PUB_A FILMHORT_PROBE_WARTEN=8 FILMHORT_PROBE_ANKUENDIGUNG=6 \
                exec "$P/inst2/cinevia-server" starten --quelle "$P/quelle" --daten "$P/daten2" --port "$SPORT2" --adresse 127.0.0.1 \
                --ohne-tls --ohne-bonjour --log-stufe info) >> "$P/server2.log" 2>&1
            st=$?
            [ $st = 75 ] || { echo "Dienst endet mit $st" >> "$P/server2.log"; break; }
            echo "Dienst: Neustart nach Exit 75" >> "$P/server2.log"
        done
    }
    dienst &
    DIENST_PID=$!
    for _ in $(seq 1 60); do curl -s --max-time 2 "$API2/gesundheit" >/dev/null 2>&1 && break; sleep 0.5; done
    baue_archiv 0.3.1-probe.6 gut; liste 0.3.1-probe.6 geheim-a
    curl -s --max-time 20 -H "Authorization: Bearer $TOKEN2" -X POST "$API2/aktualisierung/pruefen" > "$P/geprueft2.json"
    pruefe "f) Instanz wie unter systemd: Weg, angeboten" "selbst 0.3.1-probe.6" "$(json weg < "$P/geprueft2.json") $(json verfuegbar.version < "$P/geprueft2.json")"
    "$ZG" 420 "$PRUEF" --url "http://127.0.0.1:$SPORT2" --token "$TOKEN2" --nur S74 --neustart-probe --bericht "$BERICHT-s74" > "$P/s74.log" 2>&1; st=$?
    pruefe "f) S74 mit --neustart-probe ($(grep '^S74:\|S74: ' "$BERICHT-s74.md" 2>/dev/null | tail -1 | sed 's/^- //' | cut -c1-200))" "Exit 0, 1 bestanden" \
        "Exit $st, $(tail -1 "$P/s74.log" | sed -E 's/.*: ([0-9]+) ok.*/\1 bestanden/')"
    [ $st = 0 ] || sed 's/^/    /' "$P/s74.log" | tail -8
    pruefe "f) nach dem angesagten Neustart: Version, Stand" "0.3.1-probe.6 fertig" \
        "$(curl -s --max-time 5 "$API2/server" | json software.version) $(curl -s --max-time 5 -H "Authorization: Bearer $TOKEN2" "$API2/aktualisierung" | json zustand)"
    pruefe "f) Neustarts durch den Dienst" "1" "$(grep -c 'Dienst: Neustart nach Exit 75' "$P/server2.log")"
    pruefe "f) Log: gewartet, angesagt" "1 mal gewartet, 1 mal angesagt" \
        "$(grep -c 'wartet, ein Stream laeuft' "$P/server2.log") mal gewartet, $(grep -c 'Neustart in 6 s angekuendigt' "$P/server2.log") mal angesagt"
    pruefe "f) der angesagte Neustart gilt nicht als Absturz" "0 Zeilen" "$(grep -c 'ohne sauberes Herunterfahren' "$P/server2.log") Zeilen"
    dienst_stoppen
fi

# ------------------------------------------------------------------ 6. Bericht
mkdir -p "$(dirname "$BERICHT")"
{
    echo "# Freigabe-Probe"
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| Datum | $(date -u +%Y-%m-%dT%H:%M:%SZ) |"
    echo "| Stand | $(git rev-parse --short HEAD) |"
    echo "| Rechner | $PL, Probe-Bau (\`-DFREIGABE_PROBE\`) in \`$BAU\` |"
    echo "| Schluessel | zwei Wegwerfpaare unter \`$P/schluessel\` (am Ende geloescht); \`~/.filmhort-freigabe\` nicht angefasst |"
    echo "| Kanal | \`$KANAL/freigaben.json\` (python3 http.server, nur 127.0.0.1) |"
    echo "| Ergebnis | **$( [ $FEHLER = 0 ] && echo bestanden || echo "$FEHLER Abweichungen")**, ${#ZEILEN[@]} Schritte |"
    echo
    echo "| Schritt | erwartet | erhalten | |"
    echo "|---|---|---|---|"
    printf '%s\n' "${ZEILEN[@]}"
    echo
    echo "Erzeugt von \`scripts/freigabe-probe.sh\`. Die neue Fassung in den Faellen a bis f ist ein Startprogramm, das"
    echo "die Probe-Version setzt und das Probe-Binary startet; die Linux-Archive in Schritt 3 sind die echten aus \`dist/\`."
} > "$BERICHT.md"
echo "Bericht: $BERICHT.md ($FEHLER Abweichungen)"
[ $FEHLER = 0 ]
