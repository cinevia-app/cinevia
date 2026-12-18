#!/bin/bash
# Data directory of older versions end to end (server session 39, check item S70): the server of 0.2.0
# (fdcab94) and the one of 0.3.0 before setup (2a82413) create a data directory as in everyday use: tokens,
# a paired TV, progress, watchlist, settings, a backup. Then today's server starts on the same directory,
# without manual work. Expected: migrations run, `setup` is `done`, all tokens are valid, the TV stays paired,
# snapshot and settings as before (new fields with defaults); a second start changes nothing; the old backup can be
# restored with today's `restore`.
#
#   scripts/check-old-data.sh [SERVER [PROTO_CHECK]]
#       Default .build/debug/cinevia-server and check/.build/debug/proto-check (both needed).
#       The script builds the old servers from the Git history (git worktree, swift build); ready-made binaries
#       with OLD_SERVER_020=... and OLD_SERVER_030=... (then no build and no Git needed).
#
# The old servers only speak the German protocol 1 (/api/v1, German CLI); every literal for them is marked as
# German data. Today's server is addressed through /api/v2 and its English CLI.
#
# Two ways to access, as they existed: under 0.2.0 the TV pairs first (first pairing without any token: it gets
# `manage`), under 0.3.0 before setup the installation script creates the converter token and the user creates their
# own with `token create` (the TV does not get `manage`).
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
PROTO_CHECK=${2:-check/.build/debug/proto-check}
[ -x "$SERVER" ] || { echo "server missing: $SERVER (swift build)" >&2; exit 2; }
[ -x "$PROTO_CHECK" ] || { echo "check tool missing: $PROTO_CHECK (cd check && swift build)" >&2; exit 2; }
SERVER=$(cd "$(dirname "$SERVER")" && pwd)/$(basename "$SERVER")
W=$(mktemp -d "${TMPDIR:-/tmp}/check-old.XXXXXX")
PID=""
clean_up() {
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    wait 2>/dev/null || true
    # the trees of the old versions are in $W (old_server runs in a subshell): folder gone, then prune
    [ -n "${KEEP:-}" ] && echo "work folder: $W" || { rm -rf "$W"; git worktree prune 2>/dev/null || true; }
}
trap clean_up EXIT
FAILED=0
ok() { printf 'ok   %s\n' "$*"; }
wrong() { printf 'FAIL %s\n' "$*"; FAILED=1; }
check() { local text=$1; shift; if "$@"; then ok "$text"; else wrong "$text"; fi; }
field() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }

OLD_ID=$(. scripts/legacy-v1/migrate.sh >/dev/null 2>&1; printf %s "${LEGACY_V1_OLD_ID:?}")   # the former product name (LegacyV1)

# Old server: ready-made binary or built from the Git history
old_server() { # old_server REF VARIABLE -> path
    local ref=$1 var=$2
    if [ -n "${!var:-}" ]; then echo "${!var}"; return; fi
    local tree=$W/tree-$ref
    # already built (second pass with the same version); before the rename the binary carried the former product name
    for b in cinevia-server "$OLD_ID-server"; do
        [ -x "$tree/.build/debug/$b" ] && { echo "$tree/.build/debug/$b"; return; }
    done
    # a shallow clone (CI) does not know the old commits: fetch them once
    git cat-file -e "$ref^{commit}" 2>/dev/null || git fetch -q --unshallow 2>/dev/null || git fetch -q origin "$ref" 2>/dev/null || true
    git worktree add --detach "$tree" "$ref" >/dev/null 2>&1 || { echo "git worktree $ref: commit not in the repository (git fetch --unshallow)" >&2; return 1; }
    local product=cinevia-server
    grep -q "\"$OLD_ID-server\"" "$tree/Package.swift" && product=$OLD_ID-server
    (cd "$tree" && swift build --product "$product" > "$W/build-$ref.log" 2>&1) || { tail -20 "$W/build-$ref.log" >&2; return 1; }
    echo "$tree/.build/debug/$product"
}

PORT=48997
U1="https://127.0.0.1:$PORT/api/v1"
U2="https://127.0.0.1:$PORT/api/v2"
U=$U1
start_old() { # start_old BINARY DATA CONFIG LOG
    U=$U1
    "$1" starten --daten "$2" --konfiguration "$3" --port "$PORT" --adresse 127.0.0.1 --ohne-bonjour >>"$4" 2>&1 & # language-check: german-data
    PID=$!
    for _ in $(seq 1 120); do curl -ks -m 2 "$U/server" >/dev/null 2>&1 && return 0; sleep 0.25; done
    return 1
}
start_new() { # start_new BINARY DATA CONFIG LOG
    U=$U2
    "$1" start --data "$2" --configuration "$3" --port "$PORT" --address 127.0.0.1 --without-bonjour >>"$4" 2>&1 &
    PID=$!
    for _ in $(seq 1 120); do curl -ks -m 2 "$U/server" >/dev/null 2>&1 && return 0; sleep 0.25; done
    return 1
}
halt() { [ -n "$PID" ] && { kill "$PID"; wait "$PID" 2>/dev/null || true; }; PID=""; }
request() { # request METHOD PATH [JSON] -> body; status in $W/status
    local m=$1 p=$2 j=${3:-}
    local args=(-ks -m 10 -o "$W/body" -w '%{http_code}' -X "$m")
    [ -n "${TOKEN:-}" ] && args+=(-H "Authorization: Bearer $TOKEN")
    [ -n "$j" ] && args+=(-H 'Content-Type: application/json' --data "$j")
    curl "${args[@]}" "$U$p" > "$W/status" || echo 000 > "$W/status"
    cat "$W/body"
}
status() { cat "$W/status"; }
s70() { # s70 TOKEN FILE LOG
    "$PROTO_CHECK" --url "https://127.0.0.1:$PORT" --insecure --token "$1" --only S70 --old-snapshot "$2" > "$3" 2>&1 || true
    grep -q "^ok   S70" "$3"
}
# Pair a TV with an old server (code from its German log line); prints the token
pair_old_tv() { # pair_old_tv LOG
    local P CODE=""
    P=$(request POST /pairing '{"geraet_name": "Fernseher", "geraet_art": "tv", "plattform": "tvos"}' | field 'd["id"]' 2>/dev/null || true) # language-check: german-data
    for _ in $(seq 1 20); do
        CODE=$(sed -n "s/.*Kopplung $P: .*Code \([0-9]*\),.*/\1/p" "$1" | tail -1) # language-check: german-data
        [ -n "$CODE" ] && break; sleep 0.25
    done
    request POST "/pairing/$P/bestaetigen" "{\"code\": \"$CODE\"}" | field 'd["token"]' 2>/dev/null || true # language-check: german-data
}

pass() { # pass NAME REF VARIABLE WAY(first-pairing|token)
    local name=$1 ref=$2 var=$3 way=$4
    echo "== $name ($ref)"
    local old; old=$(old_server "$ref" "$var") || { wrong "$name: old server ($ref) not built"; return; }
    local A=$W/$name; mkdir -p "$A/films/New" "$A/backup"
    local DATA=$A/data CONF=$A/configuration.json LOG=$A/server.log
    printf 'x' > "$A/films/First Film (2001).mkv"
    cp CineviaCore/Tests/CineviaCoreTests/FuzzData/small.mp4 "$A/films/New/Second Film (2002).mp4"
    # old key name: the old servers only know it, today's server translates it
    printf '{"quellen": ["%s"]}\n' "$A/films" > "$CONF" # language-check: german-data
    local ADMIN="" TV="" CONV=""
    if [ "$way" = token ]; then
        # like the install script back then: converter token; then the own token from the instructions
        CONV=$("$old" token anlegen --daten "$DATA" --name Umwandler --rechte lesen,abspielen,umwandeln 2>/dev/null | sed -n 2p) # language-check: german-data
        ADMIN=$("$old" token anlegen --daten "$DATA" --name ich --rechte lesen,abspielen,pflegen,verwalten 2>/dev/null | sed -n 2p) # language-check: german-data
        check "$name: tokens created with the old server" test -n "$CONV" -a -n "$ADMIN"
    fi
    check "$name: old server starts" start_old "$old" "$DATA" "$CONF" "$LOG"
    TOKEN=""
    TV=$(pair_old_tv "$LOG")
    check "$name: TV paired with the code from the log" test -n "$TV"
    [ "$way" = first-pairing ] && ADMIN=$TV
    check "$name: access with manage" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $ADMIN' $U/ich | grep -q verwalten" # language-check: german-data
    TOKEN=$ADMIN
    local TID=""
    for _ in $(seq 1 120); do
        TID=$(request GET /titel | field '[e["id"] for e in d["eintraege"] if e["titel"].startswith("Second")][0]' 2>/dev/null || true) # language-check: german-data
        [ -n "$TID" ] && break; sleep 0.25
    done
    check "$name: title from the MP4" test -n "$TID"
    local NOW; NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    TOKEN=$TV; request PUT "/fortschritt/$TID" "{\"position\": 812.5, \"dauer\": 6000, \"geaendert_am\": \"$NOW\"}" >/dev/null # language-check: german-data
    check "$name: progress of the TV" test "$(status)" = 200
    TOKEN=$ADMIN
    # Progress is per profile; both tokens are in the profile "Standard", the later value counts (under 0.2.0
    # the TV itself is the manager, then its value stays)
    local POS=812.5
    [ "$ADMIN" != "$TV" ] && POS=1234.5 && request PUT "/fortschritt/$TID" "{\"position\": 1234.5, \"dauer\": 6000, \"geaendert_am\": \"$NOW\"}" >/dev/null # language-check: german-data
    request PUT "/listen/merkliste/$TID" >/dev/null # language-check: german-data
    check "$name: watchlist" grep -qE '^20[01]$' "$W/status"
    request PATCH /einstellungen '{"umwandlung_nachtfenster": "23:00-06:30", "umwandlungen_je_tag": 3, "sicherung_taeglich": "04:15"}' >/dev/null # language-check: german-data
    check "$name: settings" test "$(status)" = 200
    check "$name: S70 records the snapshot on the old server" s70 "$ADMIN" "$A/snapshot.json" "$A/s70-old.log"
    "$old" sichern --daten "$DATA" --konfiguration "$CONF" --nach "$A/backup" > "$A/backup.log" 2>&1 # language-check: german-data
    check "$name: backup with the old server" test -n "$(ls -d "$A"/backup/sicherung-* 2>/dev/null)" # language-check: german-data
    local SPKI; SPKI=$(curl -ks -m 5 "$U/server" | field 'd["schluessel_fingerabdruck"]') # language-check: german-data
    halt

    # ------------------------------------------------ today's server on the same data directory
    : > "$A/new.log"
    check "$name: today's server starts without manual work" start_new "$SERVER" "$DATA" "$CONF" "$A/new.log"
    TOKEN=""
    check "$name: setup done" test "$(request GET /health | field 'd["setup"]' 2>/dev/null)" = "done"
    check "$name: the same key (devices keep pinning)" test "$(curl -ks -m 5 "$U/server" | field 'd["key_fingerprint"]')" = "$SPKI"
    TOKEN=$TV
    check "$name: the TV's token is valid" test "$(request GET /me >/dev/null; status)" = 200
    check "$name: progress in the TV's profile is there" test "$(request GET "/progress/$TID" | field 'd["position"]' 2>/dev/null)" = "$POS"
    if [ -n "$CONV" ]; then
        TOKEN=$CONV
        check "$name: the converter's token is valid" test "$(request GET /jobs/claim >/dev/null; status)" != 401
    fi
    TOKEN=$ADMIN
    check "$name: S70 on today's server" s70 "$ADMIN" "$A/snapshot.json" "$A/s70-new.log"
    grep -q "^ok   S70" "$A/s70-new.log" || cat "$A/s70-new.log"
    grep "S70:" "$A/s70-new.log" | sed 's/^/     /' || true
    check "$name: settings as before, new ones with defaults" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $ADMIN' $U/settings | python3 -I -c '
import json,sys; d=json.load(sys.stdin)
assert d[\"conversion_night_window\"]==\"23:00-06:30\" and d[\"conversion_per_day\"]==3 and d[\"backup_daily\"]==\"04:15\", d
assert \"backup_restored\" not in d, d'"
    check "$name: log without errors" bash -c "! grep -E ' (error|critical) ' '$A/new.log'"
    grep -E ' (error|critical) ' "$A/new.log" | head -5 | sed 's/^/     /' || true
    halt
    : > "$A/new2.log"
    check "$name: second start" start_new "$SERVER" "$DATA" "$CONF" "$A/new2.log"
    check "$name: S70 after the second start" s70 "$ADMIN" "$A/snapshot.json" "$A/s70-new2.log"
    halt

    # ------------------------------------------------ restore the backup from back then with today's server
    local D2=$A/data-new-card
    "$SERVER" restore --data "$D2" --from "$A/backup" --without-configuration > "$A/restore.log" 2>&1 \
        && ok "$name: old backup restored with today's restore" || { wrong "$name: restore"; cat "$A/restore.log"; }
    : > "$A/new3.log"
    check "$name: server on the restored backup" start_new "$SERVER" "$D2" "$CONF" "$A/new3.log"
    TOKEN=$TV
    check "$name: after restoring: TV paired" test "$(request GET /me >/dev/null; status)" = 200
    check "$name: S70 after restoring" s70 "$ADMIN" "$A/snapshot.json" "$A/s70-new3.log"
    grep -q "^ok   S70" "$A/s70-new3.log" || cat "$A/s70-new3.log"
    halt
    if [ "$FAILED" != 0 ]; then echo "--- $name: new.log"; tail -20 "$A/new.log"; fi
}

pass v020 fdcab94 OLD_SERVER_020 first-pairing

# 0.2.0 as after the install script, without an own token: the converter token took the first pairing away from the
# TV, there is no access with manage. Today the setup is then open; the TV stays paired, and the setup in the
# browser gives the first access without unpairing it.
without_manager() {
    echo "== v020-without-manager (fdcab94)"
    local old; old=$(old_server fdcab94 OLD_SERVER_020) || { wrong "without manager: old server not built"; return; }
    local A=$W/without; mkdir -p "$A/films"
    local DATA=$A/data CONF=$A/configuration.json LOG=$A/server.log
    printf 'x' > "$A/films/First Film (2001).mkv"
    printf '{"quellen": ["%s"]}\n' "$A/films" > "$CONF" # language-check: german-data
    "$old" token anlegen --daten "$DATA" --name Umwandler --rechte lesen,abspielen,umwandeln >/dev/null 2>&1 # language-check: german-data
    check "without manager: old server starts" start_old "$old" "$DATA" "$CONF" "$LOG"
    TOKEN=""
    local TV; TV=$(pair_old_tv "$LOG")
    check "without manager: TV paired, without manage" bash -c "[ -n '$TV' ] && ! curl -ks -m 5 -H 'Authorization: Bearer $TV' $U/ich | grep -q verwalten" # language-check: german-data
    halt
    : > "$A/new.log"
    check "without manager: today's server starts" start_new "$SERVER" "$DATA" "$CONF" "$A/new.log"
    TOKEN=""
    check "without manager: setup open" test "$(request GET /health | field 'd["setup"]' 2>/dev/null)" = open
    TOKEN=$TV
    check "without manager: TV stays paired" test "$(request GET /me >/dev/null; status)" = 200
    TOKEN=""
    local E; E=$(request POST /setup '{"name": "Browser"}' | field 'd["token"]' 2>/dev/null || true)
    check "without manager: setup in the browser gives the first access" bash -c "[ -n '$E' ] && curl -ks -m 5 $U/health | grep -q '\"setup\":\"done\"'"
    TOKEN=$TV
    check "without manager: TV still paired after the setup" test "$(request GET /me >/dev/null; status)" = 200
    TOKEN=$E
    check "without manager: TV paired in /devices" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $E' $U/devices | grep -q '\"status\":\"paired\"'"
    halt
}
without_manager
pass v030 2a82413 OLD_SERVER_030 token

[ "$FAILED" = 0 ] && echo "Old data directories: all passed" || echo "Old data directories: failures"
exit "$FAILED"
