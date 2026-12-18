#!/bin/bash
# Converter jobs across a restart (server session 41, task 35 item 4), end to end and local:
# real server (without TLS, own port, data in a temp folder) and real converter whose ffmpeg is a
# dummy (no ffmpeg run: it reports progress and copies a test medium with E-AC-3 and AAC as the
# result). Never on the Pi: this kills hard (kill -9).
#
#   A  Real converter, source via mount: kill -9 in the middle of the job (converter with ffmpeg), then
#      kill -9 the server and restart. The job is still running on the server (deadline). The new converter reads
#      running.json, deletes its half .part in the source, releases the job, claims it again and
#      finishes it: exactly one result file, sidecar with the variant, a second scan creates no
#      title, running.json gone.
#   B  Converter dummy (curl): claim with a short deadline (30 s), upload the result, "crash" without `done`,
#      kill -9 the server and restart. After the deadline expires the job is done (result accepted),
#      is not assigned again, no second result file.
#
#   scripts/check-converter-restart.sh   (swift build first; needs check/test-media, see test-media.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${SERVER:-.build/debug/cinevia-server}
CONVERTER=${CONVERTER:-.build/debug/cinevia-converter}
ORIGINAL=check/test-media/h264-576p25-pal.mkv          # AC-3, AC-3
RESULT=$PWD/check/test-media/h264-1080p23976-sdr.mkv    # AC-3, E-AC-3, AAC
for d in "$SERVER" "$CONVERTER"; do [ -x "$d" ] || { echo "$d missing (swift build)"; exit 2; }; done
for d in "$ORIGINAL" "$RESULT"; do [ -f "$d" ] || { echo "$d missing (check/test-media.sh)"; exit 2; }; done
PORT=${PORT:-48994}
W=$(mktemp -d "${TMPDIR:-/tmp}/check-restart.XXXXXX")
SPID="" UPID=""
clean_up() {
    [ -n "$UPID" ] && kill -9 "$UPID" 2>/dev/null || true
    pkill -9 -f "$W/ffmpeg" 2>/dev/null || true
    [ -n "$SPID" ] && kill -9 "$SPID" 2>/dev/null || true
    if [ -n "${KEEP:-}" ]; then echo "folder stays: $W"; else rm -rf "$W"; fi
}
trap clean_up EXIT
FAILED=0
ok() { printf 'ok   %s\n' "$*"; }
wrong() { printf 'FAIL %s\n' "$*"; FAILED=1; }
check() { local text=$1; shift; if "$@"; then ok "$text"; else wrong "$text"; fi; }
json() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
API=http://127.0.0.1:$PORT/api/v2
request() {   # METHOD PATH [JSON] -> body; status in $W/status
    local m=$1 p=$2; shift 2
    curl -s -m 30 -o "$W/response" -w '%{http_code}' -X "$m" -H "Authorization: Bearer $ADMIN" \
        ${1:+-H 'Content-Type: application/json' --data "$1"} "$API$p" > "$W/status" || true
    cat "$W/response"
}
wait_for() {   # SECONDS CONDITION...
    local n=$1; shift
    for _ in $(seq 1 $((n * 4))); do if eval "$@"; then return 0; fi; sleep 0.25; done
    return 1
}
Q=$W/source; D=$W/data; A=$W/work
mkdir -p "$Q/Films" "$D" "$A"
cp "$ORIGINAL" "$Q/Films/Film (2020).mkv"

ADMIN=$("$SERVER" token create --data "$D" --name me --permissions read,play,maintain,manage 2>/dev/null | sed -n 2p)
"$SERVER" token create --data "$D" --name Converter --permissions read,play,convert 2>/dev/null | sed -n 2p > "$W/converter.token"
DUMMY=$("$SERVER" token create --data "$D" --name Dummy --permissions read,play,convert 2>/dev/null | sed -n 2p)
[ -n "$ADMIN" ] && [ -s "$W/converter.token" ] && [ -n "$DUMMY" ] || { echo "tokens not created"; exit 2; }

server() {
    "$SERVER" start --data "$D" --source "$Q" --port "$PORT" --address 127.0.0.1 --without-tls --without-bonjour >>"$W/server.log" 2>&1 &
    SPID=$!
    wait_for 30 'curl -s -m 2 -o /dev/null "$API/server"' || { echo "server does not start"; tail -20 "$W/server.log"; exit 1; }
}
server_hard_restart() { kill -9 "$SPID"; wait "$SPID" 2>/dev/null || true; server; }

# ffmpeg dummy: capabilities without libx264; it refuses thumbnails; otherwise progress over
# DUMMY_SECONDS, then the test medium as the result (last argument)
cat > "$W/ffmpeg" <<EOF
#!/bin/bash
case " \$* " in *" -encoders "*) echo " A..... eac3 dummy"; exit 0 ;; esac
out="\${@: -1}"
case "\$out" in *.jpg|*.png) echo "dummy: no image" >&2; exit 1 ;; esac
for a in "\$@"; do [ "\$a" = pipe:0 ] && cat >/dev/null; done
n=\$(( \${DUMMY_SECONDS:-2} * 4 ))
for i in \$(seq 1 \$n); do printf 'out_time_us=%d\nprogress=continue\n' \$(( i * 250000 )); head -c 4096 /dev/zero >> "\$out"; sleep 0.25; done
cat "$RESULT" > "\$out"
echo progress=end
EOF
chmod +x "$W/ffmpeg"
converter() {   # SECONDS of the ffmpeg dummy
    DUMMY_SECONDS=$1 "$CONVERTER" serve --server "http://127.0.0.1:$PORT" --token-file "$W/converter.token" \
        --source-mount "$Q" --work-folder "$A" --ffmpeg "$W/ffmpeg" --deadline 60 --space-at-least 0 >>"$W/converter.log" 2>&1 &
    UPID=$!
}

server
wait_for 60 '[ "$(request GET /titles | json "d[\"total\"]" 2>/dev/null)" = 1 ]' || { echo "film not ingested"; exit 1; }
TITLE=$(request GET /titles | json 'd["items"][0]["id"]')
FILE=$(request GET "/titles/$TITLE/variants" | json 'd["items"][0]["id"]')
TRACK=$(request GET "/files/$FILE" | json 'd["tech"]["audio"][0]["track"]')
echo "title $TITLE, original $FILE, audio track $TRACK, data $W"

# --- A: real converter, kill -9 in the middle of the job ---------------------------------------------
JOB=$(request POST /jobs "{\"kind\": \"convert_audio\", \"file_id\": \"$FILE\", \"target\": {\"audio\": \"eac3\"}, \"parameter\": {\"tracks\": [$TRACK]}}" | json 'd["id"]')
check "A: job $JOB created" test "$(cat "$W/status")" = 201
PART="$Q/Films/Film (2020).eac3.mkv.part"
converter 60
check "A: running, half result in the source" wait_for 30 '[ -s "$PART" ] && [ "$(request GET /jobs/$JOB | json "d[\"status\"]")" = running ]'
check "A: running.json names the job and the .part" wait_for 5 'grep -q "\"$JOB\"" "$A/running.json" && grep -q "eac3.mkv.part" "$A/running.json"'
kill -9 "$UPID"; pkill -9 -f "$W/ffmpeg" || true; wait "$UPID" 2>/dev/null || true; UPID=""
server_hard_restart
check "A: after the server restart the job is still running (deadline)" test "$(request GET "/jobs/$JOB" | json 'd["status"]')" = running
converter 1
check "A: new converter releases, claims again, done" wait_for 60 '[ "$(request GET /jobs/$JOB | json "d[\"status\"]")" = done ]'
check "A: log names the deletion of the .part and the release" bash -c "grep -q 'partial result .*eac3.mkv.part deleted' '$W/converter.log' && grep -q 'was running when the last converter ended, released on the server' '$W/converter.log'"
RES=$(request GET "/jobs/$JOB" | json 'd.get("result_file_id")')
check "A: exactly one result file, no .part" test "$(cd "$Q/Films" && ls | grep -v '\.cinevia\.json$' | sort | tr '\n' '|')" = "Film (2020).eac3.mkv|Film (2020).mkv|"
check "A: sidecar of the result names the title and origin converter" python3 -I -c '
import json,sys; d=json.load(open(sys.argv[1])); s=json.dumps(d)
assert sys.argv[2] in s and "converter" in s, s[:400]' "$Q/Films/Film (2020).eac3.mkv.cinevia.json" "$TITLE"
check "A: title has the original and the result $RES" test "$(request GET "/titles/$TITLE/variants" | json '",".join(sorted(f["role"] for f in d["items"]))')" = "conversion,original"
check "A: running.json gone" wait_for 5 '[ ! -e "$A/running.json" ]'
kill "$UPID"; wait "$UPID" 2>/dev/null || true; UPID=""

# --- B: converter dummy, crash after the upload ------------------------------------------------------
JOB2=$(request POST /jobs "{\"kind\": \"convert_audio\", \"file_id\": \"$FILE\", \"target\": {\"audio\": \"aac\"}, \"parameter\": {\"tracks\": [$TRACK]}}" | json 'd["id"]')
check "B: job $JOB2 created" test "$(cat "$W/status")" = 201
claim() {
    curl -s -m 8 -o "$W/claimed" -w '%{http_code}' -X POST -H "Authorization: Bearer $DUMMY" -H 'Content-Type: application/json' \
        --data '{"supports": {"audio": ["aac"], "kinds": ["convert_audio"]}, "deadline": 30}' "$API/jobs/claim" || true
}
check "B: dummy claims $JOB2" bash -c "[ \"\$1\" = 200 ] && grep -q '\"$JOB2\"' '$W/claimed'" _ "$(claim)"
UPLOAD=$(curl -s -m 60 -o "$W/upload" -w '%{http_code}' -T "$RESULT" -H "Authorization: Bearer $DUMMY" "$API/jobs/$JOB2/result" || true)
check "B: result uploaded (201)" test "$UPLOAD" = 201
server_hard_restart
status2() { request GET "/jobs?limit=20" | json "[a['status'] for a in d['items'] if a['id'] == '$JOB2'][0]"; }
check "B: done after the deadline expires (result accepted), not waiting" wait_for 50 '[ "$(status2)" = done ]'
check "B: is not assigned again" test "$(claim)" != 200
check "B: one result file per job" test "$(find "$Q" -name '*.mkv' | wc -l | tr -d ' ')" = 3
request POST "/sources/$(request GET /sources | json 'd["items"][0]["id"]')/scan" '{}' >/dev/null
sleep 3
check "scan afterwards: one title, three variants" bash -c "[ \"\$(curl -s -H 'Authorization: Bearer $ADMIN' '$API/titles' | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[\"total\"])')\" = 1 ] && [ \"\$(curl -s -H 'Authorization: Bearer $ADMIN' '$API/titles/$TITLE/variants' | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)[\"items\"]))')\" = 3 ]"

if [ "$FAILED" != 0 ]; then
    echo "--- server.log (end)"; tail -30 "$W/server.log"; echo "--- converter.log (end)"; tail -30 "$W/converter.log"
    exit 1
fi
echo "all ok"
