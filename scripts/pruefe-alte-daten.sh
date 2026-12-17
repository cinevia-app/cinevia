#!/bin/bash
# Datenverzeichnis aelterer Fassungen Ende zu Ende (Server-Sitzung 39, Pruefpunkt S70): der Server von 0.2.0
# (fdcab94) und der von 0.3.0 vor der Einrichtung (2a82413) legen ein Datenverzeichnis an wie im Alltag: Tokens,
# ein gekoppelter Fernseher, Fortschritt, Merkliste, Einstellungen, eine Sicherung. Dann startet der heutige Server
# auf demselben Verzeichnis, ohne Handarbeit. Erwartet: Migrationen laufen, `einrichtung` ist `fertig`, alle Tokens
# gelten, der Fernseher bleibt gekoppelt, Stand und Einstellungen wie vorher (neue Felder mit Vorgabe); ein zweiter
# Start aendert nichts; die alte Sicherung laesst sich mit dem heutigen `wiederherstellen` einspielen.
#
#   scripts/pruefe-alte-daten.sh [SERVER [PRUEFEN]]
#       Standard .build/debug/cinevia-server und pruefen/.build/debug/protokoll-pruefen (beide noetig).
#       Die alten Server baut das Skript aus der Git-Historie (git worktree, swift build); fertige Binaries
#       mit ALT_SERVER_020=... und ALT_SERVER_030=... (dann kein Bau, kein Git noetig).
#
# Zwei Wege zum Zugang, wie es sie gab: unter 0.2.0 koppelt der Fernseher zuerst (Erstkopplung ohne jedes Token:
# er bekommt `verwalten`), unter 0.3.0 vor der Einrichtung legt das Installationsskript das Umwandler-Token an und
# der Nutzer sein eigenes mit `token anlegen` (der Fernseher bekommt kein `verwalten`).
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
PRUEFEN=${2:-pruefen/.build/debug/protokoll-pruefen}
[ -x "$SERVER" ] || { echo "Server fehlt: $SERVER (swift build)" >&2; exit 2; }
[ -x "$PRUEFEN" ] || { echo "Pruefwerkzeug fehlt: $PRUEFEN (cd pruefen && swift build)" >&2; exit 2; }
SERVER=$(cd "$(dirname "$SERVER")" && pwd)/$(basename "$SERVER")
W=$(mktemp -d "${TMPDIR:-/tmp}/pruefe-alt.XXXXXX")
PID=""
aufraeumen() {
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    wait 2>/dev/null || true
    # die Baeume der alten Fassungen liegen in $W (alter_server laeuft in einer Subshell): Ordner weg, dann prune
    [ -n "${BEHALTEN:-}" ] && echo "Arbeitsordner: $W" || { rm -rf "$W"; git worktree prune 2>/dev/null || true; }
}
trap aufraeumen EXIT
FEHLER=0
ok() { printf 'ok   %s\n' "$*"; }
falsch() { printf 'FEHL %s\n' "$*"; FEHLER=1; }
pruefe() { local text=$1; shift; if "$@"; then ok "$text"; else falsch "$text"; fi; }
feld() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }

# Alter Server: fertiges Binary oder aus der Git-Historie gebaut
alter_server() { # alter_server REF VARIABLE -> Pfad
    local ref=$1 var=$2
    if [ -n "${!var:-}" ]; then echo "${!var}"; return; fi
    local baum=$W/baum-$ref
    # schon gebaut (zweiter Durchlauf mit derselben Fassung)
    [ -x "$baum/.build/debug/cinevia-server" ] && { echo "$baum/.build/debug/cinevia-server"; return; }
    # ein flacher Klon (CI) kennt die alten Staende nicht: einmal nachholen
    git cat-file -e "$ref^{commit}" 2>/dev/null || git fetch -q --unshallow 2>/dev/null || git fetch -q origin "$ref" 2>/dev/null || true
    git worktree add --detach "$baum" "$ref" >/dev/null 2>&1 || { echo "git worktree $ref: Stand nicht im Repo (git fetch --unshallow)" >&2; return 1; }
    (cd "$baum" && swift build --product cinevia-server > "$W/bau-$ref.log" 2>&1) || { tail -20 "$W/bau-$ref.log" >&2; return 1; }
    echo "$baum/.build/debug/cinevia-server"
}

PORT=48997
U="https://127.0.0.1:$PORT/api/v1"
starte() { # starte BINARY DATEN KONF LOG
    "$1" starten --daten "$2" --konfiguration "$3" --port "$PORT" --adresse 127.0.0.1 --ohne-bonjour >>"$4" 2>&1 &
    PID=$!
    for _ in $(seq 1 120); do curl -ks -m 2 "$U/server" >/dev/null 2>&1 && return 0; sleep 0.25; done
    return 1
}
halte() { [ -n "$PID" ] && { kill "$PID"; wait "$PID" 2>/dev/null || true; }; PID=""; }
anfrage() { # anfrage METHODE PFAD [JSON] -> Koerper; Status in $W/status
    local m=$1 p=$2 j=${3:-}
    local args=(-ks -m 10 -o "$W/koerper" -w '%{http_code}' -X "$m")
    [ -n "${TOKEN:-}" ] && args+=(-H "Authorization: Bearer $TOKEN")
    [ -n "$j" ] && args+=(-H 'Content-Type: application/json' --data "$j")
    curl "${args[@]}" "$U$p" > "$W/status" || echo 000 > "$W/status"
    cat "$W/koerper"
}
status() { cat "$W/status"; }
s70() { # s70 TOKEN DATEI LOG
    "$PRUEFEN" --url "https://127.0.0.1:$PORT" --unsicher --token "$1" --nur S70 --alt-stand "$2" > "$3" 2>&1 || true
    grep -q "^ok   S70" "$3"
}

durchlauf() { # durchlauf NAME REF VARIABLE WEG(erstkopplung|token)
    local name=$1 ref=$2 var=$3 weg=$4
    echo "== $name ($ref)"
    local alt; alt=$(alter_server "$ref" "$var") || { falsch "$name: alter Server ($ref) nicht gebaut"; return; }
    local A=$W/$name; mkdir -p "$A/filme/Neu" "$A/sicherung"
    local DATEN=$A/daten KONF=$A/konfiguration.json LOG=$A/server.log
    printf 'x' > "$A/filme/Erster Film (2001).mkv"
    cp FilmhortKern/Tests/FilmhortKernTests/Fuzzdaten/klein.mp4 "$A/filme/Neu/Zweiter Film (2002).mp4"
    printf '{"quellen": ["%s"]}\n' "$A/filme" > "$KONF"
    local ADMIN="" TV="" UMW=""
    if [ "$weg" = token ]; then
        # wie installieren.sh von damals: Umwandler-Token; dann das eigene Token aus der Anleitung
        UMW=$("$alt" token anlegen --daten "$DATEN" --name Umwandler --rechte lesen,abspielen,umwandeln 2>/dev/null | sed -n 2p)
        ADMIN=$("$alt" token anlegen --daten "$DATEN" --name ich --rechte lesen,abspielen,pflegen,verwalten 2>/dev/null | sed -n 2p)
        pruefe "$name: Tokens mit dem alten Server angelegt" test -n "$UMW" -a -n "$ADMIN"
    fi
    pruefe "$name: alter Server startet" starte "$alt" "$DATEN" "$KONF" "$LOG"
    TOKEN=""
    local P; P=$(anfrage POST /pairing '{"geraet_name": "Fernseher", "geraet_art": "tv", "plattform": "tvos"}' | feld 'd["id"]' 2>/dev/null || true)
    local CODE=""
    for _ in $(seq 1 20); do
        CODE=$(sed -n "s/.*Kopplung $P: .*Code \([0-9]*\),.*/\1/p" "$LOG" | tail -1)
        [ -n "$CODE" ] && break; sleep 0.25
    done
    TV=$(anfrage POST "/pairing/$P/bestaetigen" "{\"code\": \"$CODE\"}" | feld 'd["token"]' 2>/dev/null || true)
    pruefe "$name: Fernseher mit dem Code aus dem Log gekoppelt" test -n "$TV"
    [ "$weg" = erstkopplung ] && ADMIN=$TV
    pruefe "$name: Zugang mit verwalten" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $ADMIN' $U/ich | grep -q verwalten"
    TOKEN=$ADMIN
    local TID=""
    for _ in $(seq 1 120); do
        TID=$(anfrage GET /titel | feld '[e["id"] for e in d["eintraege"] if e["titel"].startswith("Zweiter")][0]' 2>/dev/null || true)
        [ -n "$TID" ] && break; sleep 0.25
    done
    pruefe "$name: Titel aus der MP4" test -n "$TID"
    local JETZT; JETZT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    TOKEN=$TV; anfrage PUT "/fortschritt/$TID" "{\"position\": 812.5, \"dauer\": 6000, \"geaendert_am\": \"$JETZT\"}" >/dev/null
    pruefe "$name: Fortschritt des Fernsehers" test "$(status)" = 200
    TOKEN=$ADMIN
    # Fortschritt gilt je Profil; beide Tokens stehen im Profil "Standard", der spaetere Wert gilt (unter 0.2.0 ist
    # der Fernseher selbst der Verwalter, dann bleibt es bei seinem)
    local POS=812.5
    [ "$ADMIN" != "$TV" ] && POS=1234.5 && anfrage PUT "/fortschritt/$TID" "{\"position\": 1234.5, \"dauer\": 6000, \"geaendert_am\": \"$JETZT\"}" >/dev/null
    anfrage PUT "/listen/merkliste/$TID" >/dev/null
    pruefe "$name: Merkliste" grep -qE '^20[01]$' "$W/status"
    anfrage PATCH /einstellungen '{"umwandlung_nachtfenster": "23:00-06:30", "umwandlungen_je_tag": 3, "sicherung_taeglich": "04:15"}' >/dev/null
    pruefe "$name: Einstellungen" test "$(status)" = 200
    pruefe "$name: S70 merkt den Stand am alten Server" s70 "$ADMIN" "$A/stand.json" "$A/s70-alt.log"
    "$alt" sichern --daten "$DATEN" --konfiguration "$KONF" --nach "$A/sicherung" > "$A/sichern.log" 2>&1
    pruefe "$name: Sicherung mit dem alten Server" test -n "$(ls -d "$A"/sicherung/sicherung-* 2>/dev/null)"
    local SPKI; SPKI=$(curl -ks -m 5 "$U/server" | feld 'd["schluessel_fingerabdruck"]')
    halte

    # ------------------------------------------------ der heutige Server auf demselben Datenverzeichnis
    : > "$A/neu.log"
    pruefe "$name: heutiger Server startet ohne Handarbeit" starte "$SERVER" "$DATEN" "$KONF" "$A/neu.log"
    TOKEN=""
    pruefe "$name: einrichtung fertig" test "$(anfrage GET /gesundheit | feld 'd["einrichtung"]' 2>/dev/null)" = fertig
    pruefe "$name: derselbe Schluessel (Geraete pinnen weiter)" test "$(curl -ks -m 5 "$U/server" | feld 'd["schluessel_fingerabdruck"]')" = "$SPKI"
    TOKEN=$TV
    pruefe "$name: Token des Fernsehers gilt" test "$(anfrage GET /ich >/dev/null; status)" = 200
    pruefe "$name: Fortschritt im Profil des Fernsehers da" test "$(anfrage GET "/fortschritt/$TID" | feld 'd["position"]' 2>/dev/null)" = "$POS"
    if [ -n "$UMW" ]; then
        TOKEN=$UMW
        pruefe "$name: Token des Umwandlers gilt" test "$(anfrage GET /auftraege/abholen >/dev/null; status)" != 401
    fi
    TOKEN=$ADMIN
    pruefe "$name: S70 am heutigen Server" s70 "$ADMIN" "$A/stand.json" "$A/s70-neu.log"
    grep -q "^ok   S70" "$A/s70-neu.log" || cat "$A/s70-neu.log"
    grep "S70:" "$A/s70-neu.log" | sed 's/^/     /' || true
    pruefe "$name: Einstellung wie vorher, neue mit Vorgabe" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $ADMIN' $U/einstellungen | python3 -I -c '
import json,sys; d=json.load(sys.stdin)
assert d[\"umwandlung_nachtfenster\"]==\"23:00-06:30\" and d[\"umwandlungen_je_tag\"]==3 and d[\"sicherung_taeglich\"]==\"04:15\", d
assert \"sicherung_wiederhergestellt\" not in d, d'"
    pruefe "$name: Log ohne Fehler" bash -c "! grep -E ' (error|critical) ' '$A/neu.log'"
    grep -E ' (error|critical) ' "$A/neu.log" | head -5 | sed 's/^/     /' || true
    halte
    : > "$A/neu2.log"
    pruefe "$name: zweiter Start" starte "$SERVER" "$DATEN" "$KONF" "$A/neu2.log"
    pruefe "$name: S70 nach dem zweiten Start" s70 "$ADMIN" "$A/stand.json" "$A/s70-neu2.log"
    halte

    # ------------------------------------------------ die Sicherung von damals mit dem heutigen Server einspielen
    local D2=$A/daten-neue-karte
    "$SERVER" wiederherstellen --daten "$D2" --von "$A/sicherung" --ohne-konfiguration > "$A/wieder.log" 2>&1 \
        && ok "$name: alte Sicherung mit dem heutigen wiederherstellen" || { falsch "$name: wiederherstellen"; cat "$A/wieder.log"; }
    : > "$A/neu3.log"
    pruefe "$name: Server auf der eingespielten Sicherung" starte "$SERVER" "$D2" "$KONF" "$A/neu3.log"
    TOKEN=$TV
    pruefe "$name: nach dem Einspielen: Fernseher gekoppelt" test "$(anfrage GET /ich >/dev/null; status)" = 200
    pruefe "$name: S70 nach dem Einspielen" s70 "$ADMIN" "$A/stand.json" "$A/s70-neu3.log"
    grep -q "^ok   S70" "$A/s70-neu3.log" || cat "$A/s70-neu3.log"
    halte
    if [ "$FEHLER" != 0 ]; then echo "--- $name: neu.log"; tail -20 "$A/neu.log"; fi
}

durchlauf v020 fdcab94 ALT_SERVER_020 erstkopplung

# 0.2.0 wie nach installieren.sh, ohne eigenes Token: das Umwandler-Token nahm dem Fernseher die Erstkopplung, es
# gibt keinen Zugang mit verwalten. Heute ist die Einrichtung dann offen; der Fernseher bleibt gekoppelt, und die
# Einrichtung im Browser gibt den ersten Zugang, ohne ihn zu entkoppeln.
ohne_verwalter() {
    echo "== v020-ohne-verwalter (fdcab94)"
    local alt; alt=$(alter_server fdcab94 ALT_SERVER_020) || { falsch "ohne Verwalter: alter Server nicht gebaut"; return; }
    local A=$W/ohne; mkdir -p "$A/filme"
    local DATEN=$A/daten KONF=$A/konfiguration.json LOG=$A/server.log
    printf 'x' > "$A/filme/Erster Film (2001).mkv"
    printf '{"quellen": ["%s"]}\n' "$A/filme" > "$KONF"
    "$alt" token anlegen --daten "$DATEN" --name Umwandler --rechte lesen,abspielen,umwandeln >/dev/null 2>&1
    pruefe "ohne Verwalter: alter Server startet" starte "$alt" "$DATEN" "$KONF" "$LOG"
    TOKEN=""
    local P; P=$(anfrage POST /pairing '{"geraet_name": "Fernseher", "geraet_art": "tv", "plattform": "tvos"}' | feld 'd["id"]' 2>/dev/null || true)
    local CODE=""
    for _ in $(seq 1 20); do
        CODE=$(sed -n "s/.*Kopplung $P: .*Code \([0-9]*\),.*/\1/p" "$LOG" | tail -1)
        [ -n "$CODE" ] && break; sleep 0.25
    done
    local TV; TV=$(anfrage POST "/pairing/$P/bestaetigen" "{\"code\": \"$CODE\"}" | feld 'd["token"]' 2>/dev/null || true)
    pruefe "ohne Verwalter: Fernseher gekoppelt, ohne verwalten" bash -c "[ -n '$TV' ] && ! curl -ks -m 5 -H 'Authorization: Bearer $TV' $U/ich | grep -q verwalten"
    halte
    : > "$A/neu.log"
    pruefe "ohne Verwalter: heutiger Server startet" starte "$SERVER" "$DATEN" "$KONF" "$A/neu.log"
    TOKEN=""
    pruefe "ohne Verwalter: einrichtung offen" test "$(anfrage GET /gesundheit | feld 'd["einrichtung"]' 2>/dev/null)" = offen
    TOKEN=$TV
    pruefe "ohne Verwalter: Fernseher bleibt gekoppelt" test "$(anfrage GET /ich >/dev/null; status)" = 200
    TOKEN=""
    local E; E=$(anfrage POST /einrichtung '{"name": "Browser"}' | feld 'd["token"]' 2>/dev/null || true)
    pruefe "ohne Verwalter: Einrichtung im Browser gibt den ersten Zugang" bash -c "[ -n '$E' ] && curl -ks -m 5 $U/gesundheit | grep -q '\"einrichtung\":\"fertig\"'"
    TOKEN=$TV
    pruefe "ohne Verwalter: Fernseher nach der Einrichtung weiter gekoppelt" test "$(anfrage GET /ich >/dev/null; status)" = 200
    TOKEN=$E
    pruefe "ohne Verwalter: Fernseher in /geraete gekoppelt" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $E' $U/geraete | grep -q '\"status\":\"gekoppelt\"'"
    halte
}
ohne_verwalter
durchlauf v030 2a82413 ALT_SERVER_030 token

[ "$FEHLER" = 0 ] && echo "Alte Datenverzeichnisse: alles bestanden" || echo "Alte Datenverzeichnisse: Fehler"
exit "$FEHLER"
