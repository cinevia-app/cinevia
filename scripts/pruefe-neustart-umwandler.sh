#!/bin/bash
# Umwandler-Auftraege ueber einen Neustart (Server-Sitzung 41, Auftrag 35 Punkt 4), Ende zu Ende und lokal:
# echter Server (ohne TLS, eigener Port, Daten in einem Temp-Ordner) und echter Umwandler, dessen ffmpeg
# eine Attrappe ist (kein ffmpeg-Lauf: sie meldet Fortschritt und kopiert ein Testmedium mit E-AC-3 und
# AAC als Ergebnis). Am Pi nie: hier wird hart beendet (kill -9).
#
#   A  Echter Umwandler, Quelle ueber Mount: mitten im Auftrag kill -9 (Umwandler samt ffmpeg), dann
#      kill -9 Server und Neustart. Der Auftrag laeuft am Server noch (Frist). Der neue Umwandler liest
#      laufend.json, loescht sein halbes .teil in der Quelle, gibt den Auftrag frei, holt ihn wieder ab und
#      macht ihn fertig: genau eine Ergebnisdatei, Sidecar mit der Fassung, ein zweiter Scan legt keinen
#      Titel an, laufend.json weg.
#   B  Umwandler-Attrappe (curl): abholen mit kurzer Frist (30 s), Ergebnis hochladen, ohne `fertig` "abstuerzen",
#      Server kill -9 und Neustart. Nach Ablauf der Frist ist der Auftrag fertig (Ergebnis angenommen),
#      wird nicht noch einmal vergeben, keine zweite Ergebnisdatei.
#
#   scripts/pruefe-neustart-umwandler.sh   (vorher swift build; braucht pruefen/testmedien, siehe testmedien.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${SERVER:-.build/debug/cinevia-server}
UMWANDLER=${UMWANDLER:-.build/debug/cinevia-umwandler}
ORIGINAL=pruefen/testmedien/h264-576p25-pal.mkv          # AC-3, AC-3
ERGEBNIS=$PWD/pruefen/testmedien/h264-1080p23976-sdr.mkv  # AC-3, E-AC-3, AAC
for d in "$SERVER" "$UMWANDLER"; do [ -x "$d" ] || { echo "$d fehlt (swift build)"; exit 2; }; done
for d in "$ORIGINAL" "$ERGEBNIS"; do [ -f "$d" ] || { echo "$d fehlt (pruefen/testmedien.sh)"; exit 2; }; done
PORT=${PORT:-48994}
W=$(mktemp -d "${TMPDIR:-/tmp}/pruefe-neustart.XXXXXX")
SPID="" UPID=""
aufraeumen() {
    [ -n "$UPID" ] && kill -9 "$UPID" 2>/dev/null || true
    pkill -9 -f "$W/ffmpeg" 2>/dev/null || true
    [ -n "$SPID" ] && kill -9 "$SPID" 2>/dev/null || true
    if [ -n "${BEHALTEN:-}" ]; then echo "Ordner bleibt: $W"; else rm -rf "$W"; fi
}
trap aufraeumen EXIT
FEHLER=0
ok() { printf 'ok   %s\n' "$*"; }
falsch() { printf 'FEHL %s\n' "$*"; FEHLER=1; }
pruefe() { local text=$1; shift; if "$@"; then ok "$text"; else falsch "$text"; fi; }
json() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
API=http://127.0.0.1:$PORT/api/v1
anfrage() {   # METHODE PFAD [JSON] -> Koerper; Status in $W/status
    local m=$1 p=$2; shift 2
    curl -s -m 30 -o "$W/antwort" -w '%{http_code}' -X "$m" -H "Authorization: Bearer $ADMIN" \
        ${1:+-H 'Content-Type: application/json' --data "$1"} "$API$p" > "$W/status" || true
    cat "$W/antwort"
}
warte() {   # SEKUNDEN BEDINGUNG...
    local n=$1; shift
    for _ in $(seq 1 $((n * 4))); do if eval "$@"; then return 0; fi; sleep 0.25; done
    return 1
}
Q=$W/quelle; D=$W/daten; A=$W/arbeit
mkdir -p "$Q/Filme" "$D" "$A"
cp "$ORIGINAL" "$Q/Filme/Film (2020).mkv"

ADMIN=$("$SERVER" token anlegen --daten "$D" --name ich --rechte lesen,abspielen,pflegen,verwalten 2>/dev/null | sed -n 2p)
"$SERVER" token anlegen --daten "$D" --name Umwandler --rechte lesen,abspielen,umwandeln 2>/dev/null | sed -n 2p > "$W/umwandler.token"
ATTRAPPE=$("$SERVER" token anlegen --daten "$D" --name Attrappe --rechte lesen,abspielen,umwandeln 2>/dev/null | sed -n 2p)
[ -n "$ADMIN" ] && [ -s "$W/umwandler.token" ] && [ -n "$ATTRAPPE" ] || { echo "Tokens nicht angelegt"; exit 2; }

server() {
    "$SERVER" starten --daten "$D" --quelle "$Q" --port "$PORT" --adresse 127.0.0.1 --ohne-tls --ohne-bonjour >>"$W/server.log" 2>&1 &
    SPID=$!
    warte 30 'curl -s -m 2 -o /dev/null "$API/server"' || { echo "Server startet nicht"; tail -20 "$W/server.log"; exit 1; }
}
server_hart_neu() { kill -9 "$SPID"; wait "$SPID" 2>/dev/null || true; server; }

# ffmpeg-Attrappe: Faehigkeiten ohne libx264; Vorschaubilder lehnt sie ab; sonst Fortschritt ueber
# ATTRAPPE_SEKUNDEN, dann das Testmedium als Ergebnis (letztes Argument)
cat > "$W/ffmpeg" <<EOF
#!/bin/bash
case " \$* " in *" -encoders "*) echo " A..... eac3 attrappe"; exit 0 ;; esac
aus="\${@: -1}"
case "\$aus" in *.jpg|*.png) echo "Attrappe: kein Bild" >&2; exit 1 ;; esac
for a in "\$@"; do [ "\$a" = pipe:0 ] && cat >/dev/null; done
n=\$(( \${ATTRAPPE_SEKUNDEN:-2} * 4 ))
for i in \$(seq 1 \$n); do printf 'out_time_us=%d\nprogress=continue\n' \$(( i * 250000 )); head -c 4096 /dev/zero >> "\$aus"; sleep 0.25; done
cat "$ERGEBNIS" > "\$aus"
echo progress=end
EOF
chmod +x "$W/ffmpeg"
umwandler() {   # SEKUNDEN der ffmpeg-Attrappe
    ATTRAPPE_SEKUNDEN=$1 "$UMWANDLER" dienen --server "http://127.0.0.1:$PORT" --token-datei "$W/umwandler.token" \
        --quelle-mount "$Q" --arbeitsordner "$A" --ffmpeg "$W/ffmpeg" --frist 60 --platz-mindestens 0 >>"$W/umwandler.log" 2>&1 &
    UPID=$!
}

server
warte 60 '[ "$(anfrage GET /titel | json "d[\"gesamt\"]" 2>/dev/null)" = 1 ]' || { echo "Film nicht eingelesen"; exit 1; }
TITEL=$(anfrage GET /titel | json 'd["eintraege"][0]["id"]')
DAT=$(anfrage GET "/titel/$TITEL/fassungen" | json 'd["eintraege"][0]["id"]')
SPUR=$(anfrage GET "/dateien/$DAT" | json 'd["technik"]["audio"][0]["spur"]')
echo "Titel $TITEL, Original $DAT, Tonspur $SPUR, Daten $W"

# --- A: echter Umwandler, kill -9 mitten im Auftrag --------------------------------------------------
AUF=$(anfrage POST /auftraege "{\"art\": \"ton_umwandeln\", \"datei_id\": \"$DAT\", \"ziel\": {\"audio\": \"eac3\"}, \"parameter\": {\"spuren\": [$SPUR]}}" | json 'd["id"]')
pruefe "A: Auftrag $AUF angelegt" test "$(cat "$W/status")" = 201
TEIL="$Q/Filme/Film (2020).eac3.mkv.teil"
umwandler 60
pruefe "A: laeuft, halbes Ergebnis in der Quelle" warte 30 '[ -s "$TEIL" ] && [ "$(anfrage GET /auftraege/$AUF | json "d[\"status\"]")" = laeuft ]'
pruefe "A: laufend.json nennt Auftrag und .teil" warte 5 'grep -q "\"$AUF\"" "$A/laufend.json" && grep -q "eac3.mkv.teil" "$A/laufend.json"'
kill -9 "$UPID"; pkill -9 -f "$W/ffmpeg" || true; wait "$UPID" 2>/dev/null || true; UPID=""
server_hart_neu
pruefe "A: nach Server-Neustart laeuft der Auftrag noch (Frist)" test "$(anfrage GET "/auftraege/$AUF" | json 'd["status"]')" = laeuft
umwandler 1
pruefe "A: neuer Umwandler gibt frei, holt wieder ab, fertig" warte 60 '[ "$(anfrage GET /auftraege/$AUF | json "d[\"status\"]")" = fertig ]'
pruefe "A: Log nennt Loeschen des .teil und die Freigabe" bash -c "grep -q 'halbes Ergebnis .*eac3.mkv.teil geloescht' '$W/umwandler.log' && grep -q 'lief beim Ende des letzten Umwandlers, am Server freigegeben' '$W/umwandler.log'"
ERG=$(anfrage GET "/auftraege/$AUF" | json 'd.get("ergebnis_datei_id")')
pruefe "A: genau eine Ergebnisdatei, kein .teil" test "$(cd "$Q/Filme" && ls | grep -v mediathek.json | sort | tr '\n' '|')" = "Film (2020).eac3.mkv|Film (2020).mkv|"
pruefe "A: Sidecar des Ergebnisses nennt Titel und Herkunft umwandler" python3 -I -c '
import json,sys; d=json.load(open(sys.argv[1])); s=json.dumps(d)
assert sys.argv[2] in s and "umwandler" in s, s[:400]' "$Q/Filme/Film (2020).eac3.mkv.mediathek.json" "$TITEL"
pruefe "A: Titel hat Original und Ergebnis $ERG" test "$(anfrage GET "/titel/$TITEL/fassungen" | json '",".join(sorted(f["rolle"] for f in d["eintraege"]))')" = "original,umwandlung"
pruefe "A: laufend.json weg" warte 5 '[ ! -e "$A/laufend.json" ]'
kill "$UPID"; wait "$UPID" 2>/dev/null || true; UPID=""

# --- B: Umwandler-Attrappe, Absturz nach dem Hochladen ---------------------------------------------
AUF2=$(anfrage POST /auftraege "{\"art\": \"ton_umwandeln\", \"datei_id\": \"$DAT\", \"ziel\": {\"audio\": \"aac\"}, \"parameter\": {\"spuren\": [$SPUR]}}" | json 'd["id"]')
pruefe "B: Auftrag $AUF2 angelegt" test "$(cat "$W/status")" = 201
abholen() {
    curl -s -m 8 -o "$W/geholt" -w '%{http_code}' -X POST -H "Authorization: Bearer $ATTRAPPE" -H 'Content-Type: application/json' \
        --data '{"kann": {"audio": ["aac"], "arten": ["ton_umwandeln"]}, "frist": 30}' "$API/auftraege/abholen" || true
}
pruefe "B: Attrappe holt $AUF2 ab" bash -c "[ \"\$1\" = 200 ] && grep -q '\"$AUF2\"' '$W/geholt'" _ "$(abholen)"
HOCH=$(curl -s -m 60 -o "$W/hoch" -w '%{http_code}' -T "$ERGEBNIS" -H "Authorization: Bearer $ATTRAPPE" "$API/auftraege/$AUF2/ergebnis" || true)
pruefe "B: Ergebnis hochgeladen (201)" test "$HOCH" = 201
server_hart_neu
status2() { anfrage GET "/auftraege?limit=20" | json "[a['status'] for a in d['eintraege'] if a['id'] == '$AUF2'][0]"; }
pruefe "B: nach Ablauf der Frist fertig (Ergebnis angenommen), nicht wartet" warte 50 '[ "$(status2)" = fertig ]'
pruefe "B: wird nicht noch einmal vergeben" test "$(abholen)" != 200
pruefe "B: eine Ergebnisdatei je Auftrag" test "$(find "$Q" -name '*.mkv' ! -name '*.mediathek.json' | wc -l | tr -d ' ')" = 3
anfrage POST "/quellen/$(anfrage GET /quellen | json 'd["eintraege"][0]["id"]')/scannen" '{}' >/dev/null
sleep 3
pruefe "Scan danach: ein Titel, drei Fassungen" bash -c "[ \"\$(curl -s -H 'Authorization: Bearer $ADMIN' '$API/titel' | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[\"gesamt\"])')\" = 1 ] && [ \"\$(curl -s -H 'Authorization: Bearer $ADMIN' '$API/titel/$TITEL/fassungen' | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)[\"eintraege\"]))')\" = 3 ]"

if [ "$FEHLER" != 0 ]; then
    echo "--- server.log (Ende)"; tail -30 "$W/server.log"; echo "--- umwandler.log (Ende)"; tail -30 "$W/umwandler.log"
    exit 1
fi
echo "alles ok"
