#!/usr/bin/env bash
# Approval probe (task 29 item 4, docs/operations.md "First approval in ten minutes"): demonstrates end to end
# what the first real approval needs, but only with THROWAWAY KEYS under /tmp. The probe never reads, uses or changes
# the real keys (in the owner's key folder, see below); it publishes nothing and talks to no other machine
# (channel and server only on 127.0.0.1).
#
#   scripts/time-limit 2400 scripts/approval-probe.sh [--report reports/approval-probe-YYYY-MM-DD]
#
# Steps:
#   1. Probe build of the server (-DAPPROVAL_PROBE, own build path): only it takes keys, platform and
#      version from the environment (Sources/cinevia-server/Update/Probe.swift). Not a release build.
#   2. Two throwaway key pairs with `cinevia-server update key` (A trusted, B foreign).
#   3. Sign the real Linux archives from dist/ (scripts/build-linux.sh) with A (`update list`) and
#      check them like the helper as root (`update check`): good, foreign key (exit 2),
#      changed archive (exit 3).
#   4. Local channel (python3 -m http.server on 127.0.0.1) and a test instance of the server in mode `self`
#      (binary writable, without TLS, Bonjour or lookup). One approval list per case:
#      foreign signature (nothing loaded), wrong checksum, archive larger than signed, new version does not start
#      after the swap (fallback), then the good approval: swapped, `.old` there, after the restart
#      the server reports the new version and `done`.
#   5. Consideration for viewers (server session 42): a second test instance "as under systemd" (INVOCATION_ID
#      set, restart after exit 75, waiting time 8 s instead of 10 min, announcement 6 s) and against it the check
#      S74 with --restart-probe (check/.build/debug/proto-check): waits for a stream, stream_running,
#      409, despite_stream, event server.restart_announced, restart not before the announcement, new version.
#   6. Report (Markdown) with every step.
#
# The "new version" in the archive is a small launcher that sets the probe version and starts the probe
# binary (a second build only for a different version number would be expensive and show nothing else).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
TL="$REPO/scripts/time-limit"
P=${APPROVAL_PROBE_FOLDER:-/tmp/cinevia-approval-probe}
BUILD=${APPROVAL_PROBE_BUILD:-/tmp/cinevia-probe-build}
REPORT="reports/approval-probe-$(date +%Y-%m-%d)"
while [ $# -gt 0 ]; do
    case $1 in
        --report) REPORT=${2:?}; shift ;;
        -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
        *) echo "unknown: $1" >&2; exit 64 ;;
    esac
    shift
done

case "$P" in /tmp/*|/private/tmp/*) ;; *) echo "probe folder must be under /tmp: $P" >&2; exit 64 ;; esac
# Never in the folder of the real keys (~/.filmhort-freigabe, named before the rename, or a cinevia one) # language-check: german-data
case "$P" in *filmhort-freigabe/*|*/.filmhort-freigabe*|*/.cinevia-approval*) echo "never in the folder of the real keys" >&2; exit 64 ;; esac # language-check: german-data

ROWS=()
FAILED=0
step() { # step "what" "expected" "received" ok|failed
    ROWS+=("| $1 | $2 | $3 | $4 |")
    [ "$4" = ok ] || FAILED=$((FAILED + 1))
    printf '%-6s %s: %s\n' "$4" "$1" "$3"
}
check() { # check "what" "expected" "received" -> ok if equal
    if [ "$2" = "$3" ]; then step "$1" "$2" "$3" ok; else step "$1" "$2" "$3" failed; fi
}
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
json() { python3 -I -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d.get(k) if isinstance(d, dict) else None
print("" if d is None else (str(d).lower() if isinstance(d, bool) else d))' "$1"; }

SERVER_PID="" CHANNEL_PID="" SERVICE_PID=""
service_stop() {
    [ -n "$SERVICE_PID" ] || return 0
    kill "$SERVICE_PID" 2>/dev/null; wait "$SERVICE_PID" 2>/dev/null; SERVICE_PID=""
    pkill -f -- "--data $P/data2 " 2>/dev/null
    return 0
}
clean_up() {
    service_stop
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
    [ -n "$CHANNEL_PID" ] && { kill "$CHANNEL_PID" 2>/dev/null; wait "$CHANNEL_PID" 2>/dev/null; }
    # do not leave throwaway keys behind
    rm -rf "$P/keys"
}
trap clean_up EXIT

rm -rf "$P"
mkdir -p "$P"/{keys,channel,inst/web,data,source,build,new}
chmod 700 "$P/keys"
printf 'probe' > "$P/source/probe.mkv"

# ------------------------------------------------------------------ 1. Probe build
echo "1. Probe build into $BUILD"
"$TL" 1500 swift build --build-path "$BUILD" -Xswiftc -DAPPROVAL_PROBE --product cinevia-server > "$P/build.log" 2>&1
B="$(swift build --build-path "$BUILD" -Xswiftc -DAPPROVAL_PROBE --show-bin-path)/cinevia-server"
[ -x "$B" ] || { tail -20 "$P/build.log"; echo "probe build failed" >&2; exit 1; }
V_OLD=$("$B" --version)
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) PL=macos-aarch64 ;; Darwin-x86_64) PL=macos-x86_64 ;;
    Linux-aarch64) PL=linux-aarch64 ;; Linux-x86_64) PL=linux-x86_64 ;; *) echo "unknown platform" >&2; exit 1 ;;
esac
step "Probe build" "cinevia-server with -DAPPROVAL_PROBE" "$V_OLD, $PL, $(sum "$B" | cut -c1-12)…" ok

# ------------------------------------------------------------------ 2. Throwaway keys
PUB_A=$("$B" update key --output "$P/keys/secret-a")
PUB_B=$("$B" update key --output "$P/keys/secret-b")
m=$(stat -f %Lp "$P/keys/secret-a" 2>/dev/null || stat -c %a "$P/keys/secret-a")
check "Throwaway keys A and B (mode)" "600" "$m"
"$B" update key --output "$P/keys/secret-a" >/dev/null 2>&1 && x=overwritten || x=refused
check "Key does not overwrite an existing one" "refused" "$x"

# ------------------------------------------------------------------ 3. Real Linux archives like the helper
DIST_ARCHIVES=$(ls dist/cinevia-*-linux-*.tar.gz 2>/dev/null)
if [ -z "$DIST_ARCHIVES" ]; then
    step "Linux archives from dist/" "present (scripts/build-linux.sh)" "none, step 3 skipped" failed
else
    DV=$(basename "$(echo "$DIST_ARCHIVES" | head -1)" | sed -E 's/^cinevia-(.*)-linux-[a-z0-9_]+\.tar\.gz$/\1/')
    # shellcheck disable=SC2086
    CINEVIA_PROBE_KEY=$PUB_A "$B" update list --key "$P/keys/secret-a" --version "$DV" \
        --url-base "https://example.invalid/releases" --hint "Probe" $DIST_ARCHIVES > "$P/linux-approvals.json" 2> "$P/list.err"
    n=$(json approvals < "$P/linux-approvals.json" | grep -o "platform" | wc -l | tr -d ' ')
    check "Approval list for dist/ ($DV)" "$(echo "$DIST_ARCHIVES" | wc -l | tr -d ' ') archives signed" "$n archives signed"
    for a in $DIST_ARCHIVES; do
        apl=$(basename "$a" | sed -E 's/^cinevia-.*-(linux-[a-z0-9_]+)\.tar\.gz$/\1/')
        python3 -I - "$P/linux-approvals.json" "$apl" "$a" > "$P/job-$apl.json" <<'PY'
import json, sys
l = json.load(open(sys.argv[1])); e = l["approvals"][0]
a = next(x for x in e["archive"] if x["platform"] == sys.argv[2])
print(json.dumps({"version": e["version"], "platform": a["platform"], "archive": sys.argv[3], "sha256": a["sha256"],
                  "size": a["size"], "signature": a["signature"]}))
PY
        envs=(CINEVIA_PROBE_PLATFORM="$apl" CINEVIA_PROBE_VERSION=0.0.1)
        out=$(env "${envs[@]}" CINEVIA_PROBE_KEY="$PUB_A" "$B" update check --job "$P/job-$apl.json" 2>&1); st=$?
        check "Helper check $apl, key A ($(echo "$out" | tail -1 | cut -c1-50))" "exit 0" "exit $st"
        env "${envs[@]}" CINEVIA_PROBE_KEY="$PUB_B" "$B" update check --job "$P/job-$apl.json" >/dev/null 2>&1; st=$?
        check "Helper check $apl, key B only" "exit 2 (signature)" "exit $st$( [ $st = 2 ] && echo ' (signature)')"
        cp "$a" "$P/changed.tar.gz"; printf 'x' | dd of="$P/changed.tar.gz" bs=1 seek=100 conv=notrunc 2>/dev/null
        env "${envs[@]}" CINEVIA_PROBE_KEY="$PUB_A" "$B" update check --job "$P/job-$apl.json" --archive "$P/changed.tar.gz" >/dev/null 2>&1; st=$?
        check "Helper check $apl, one byte changed" "exit 3 (checksum)" "exit $st$( [ $st = 3 ] && echo ' (checksum)')"
        env CINEVIA_PROBE_PLATFORM="$apl" CINEVIA_PROBE_VERSION="$DV" CINEVIA_PROBE_KEY="$PUB_A" "$B" update check --job "$P/job-$apl.json" >/dev/null 2>&1; st=$?
        check "Helper check $apl, version not newer" "exit 1" "exit $st"
        rm -f "$P/changed.tar.gz"
    done
fi

# ------------------------------------------------------------------ 4. Channel and test instance (mode self)
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
CPORT=$(free_port); SPORT=$(free_port)
(cd "$P/channel" && exec python3 -I -m http.server "$CPORT" --bind 127.0.0.1) > "$P/channel.log" 2>&1 &
CHANNEL_PID=$!
CHANNEL="http://127.0.0.1:$CPORT"

cp "$B" "$P/inst/cinevia-server"; chmod 755 "$P/inst/cinevia-server"
cp "$B" "$P/new/cinevia-server"
printf 'old' > "$P/inst/web/index.html"
printf '{"updateChannel": "%s/approvals.json", "lookup": false}\n' "$CHANNEL" > "$P/data/configuration.json"
TOKEN=$("$P/inst/cinevia-server" token create --data "$P/data" --name Probe --permissions manage 2>&1 | grep -o 'mh1_[A-Za-z0-9_-]*' | head -1)
[ -n "$TOKEN" ] || { echo "token for the test instance missing" >&2; exit 1; }
API="http://127.0.0.1:$SPORT/api/v2"
api() { curl -s --max-time 20 -H "Authorization: Bearer $TOKEN" "$@"; }

start() {
    (cd "$P" && CINEVIA_PROBE_KEY=$PUB_A exec "$P/inst/cinevia-server" start --source "$P/source" --data "$P/data" \
        --port "$SPORT" --address 127.0.0.1 --without-tls --without-bonjour --log-level info) >> "$P/server.log" 2>&1 &
    SERVER_PID=$!
    for _ in $(seq 1 60); do curl -s --max-time 2 "$API/health" >/dev/null 2>&1 && return 0; sleep 0.5; done
    echo "test instance does not answer" >&2; tail -20 "$P/server.log" >&2; exit 1
}
stop() { kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""; }

# Archive like scripts/build-linux.sh: folder cinevia-<v>-<pl> with the server (here a launcher), .sha256, web/.
# kind: good | fails_to_start (reports the version only outside of inst/: the probe before the swap passes,
# the one after it does not -> fallback)
build_archive() { # build_archive VERSION KIND
    local v=$1 kind=$2 o="$P/build/cinevia-$1-$PL"
    rm -rf "$o"; mkdir -p "$o/web"
    if [ "$kind" = fails_to_start ]; then
        printf '#!/bin/sh\ncase "$0" in */inst/*) echo "does not start here" >&2; exit 3 ;; esac\n[ "$1" = --version ] && { echo %s; exit 0; }\nexit 3\n' "$v" > "$o/cinevia-server-$PL"
    else
        printf '#!/bin/sh\nCINEVIA_PROBE_VERSION=%s exec %s "$@"\n' "$v" "$P/new/cinevia-server" > "$o/cinevia-server-$PL"
    fi
    chmod 755 "$o/cinevia-server-$PL"
    printf '%s  cinevia-server-%s\n' "$(sum "$o/cinevia-server-$PL")" "$PL" > "$o/cinevia-server-$PL.sha256"
    printf 'new %s' "$v" > "$o/web/index.html"
    tar -czf "$P/channel/cinevia-$v-$PL.tar.gz" -C "$P/build" "cinevia-$v-$PL"
}
list() { # list VERSION KEY
    CINEVIA_PROBE_KEY=$PUB_A "$B" update list --key "$P/keys/$2" --version "$1" --url-base "$CHANNEL" \
        --hint "Probe $1" "$P/channel/cinevia-$1-$PL.tar.gz" > "$P/channel/approvals.json" 2>> "$P/list.err"
}
run() { # run VERSION -> state at the end (JSON in $P/state.json)
    api -X POST "$API/update/check" > "$P/checked.json"
    api -X POST -H 'Content-Type: application/json' -d "{\"version\":\"$1\"}" "$API/update/install" > "$P/install.json"
    for _ in $(seq 1 240); do
        api "$API/update" > "$P/state.json"
        case $(json state < "$P/state.json") in running) sleep 0.5 ;; *) break ;; esac
    done
}
loaded() { grep -c "GET /cinevia-$1-$PL.tar.gz" "$P/channel.log"; }

start
check "Test instance: mode" "self" "$(api "$API/update" | json mode)"
check "Test instance: version" "$V_OLD" "$(curl -s --max-time 5 "$API/server" | json software.version)"
INST_BEFORE=$(sum "$P/inst/cinevia-server")

# a) foreign signature: detected before anything is loaded
build_archive 0.3.1-probe.1 good; list 0.3.1-probe.1 secret-b; run 0.3.1-probe.1
check "a) foreign signature: reported available" "0.3.1-probe.1" "$(json available.version < "$P/checked.json")"
check "a) foreign signature: result" "failed signature_wrong" "$(json state < "$P/state.json") $(json reason < "$P/state.json")"
check "a) foreign signature: archive loaded" "0 times" "$(loaded 0.3.1-probe.1) times"
check "a) foreign signature: program unchanged" "$INST_BEFORE" "$(sum "$P/inst/cinevia-server")"

# b) correct signature, but the archive in the channel was changed afterwards (same size)
build_archive 0.3.1-probe.2 good; list 0.3.1-probe.2 secret-a
printf 'x' | dd of="$P/channel/cinevia-0.3.1-probe.2-$PL.tar.gz" bs=1 seek=200 conv=notrunc 2>/dev/null
run 0.3.1-probe.2
check "b) archive changed: result" "failed checksum_wrong" "$(json state < "$P/state.json") $(json reason < "$P/state.json")"
check "b) archive changed: program unchanged" "$INST_BEFORE" "$(sum "$P/inst/cinevia-server")"

# c) channel delivers more than signed: aborted after the signed size
build_archive 0.3.1-probe.3 good; list 0.3.1-probe.3 secret-a
head -c 1048576 /dev/zero >> "$P/channel/cinevia-0.3.1-probe.3-$PL.tar.gz"
run 0.3.1-probe.3
check "c) archive larger than signed: result" "failed load_canceled" "$(json state < "$P/state.json") $(json reason < "$P/state.json")"
check "c) nothing left behind" "0 archives" "$(find "$P/data/update" -name '*.tar.gz' | wc -l | tr -d ' ') archives"

# d) new version does not start after the swap: fallback to the previous one
build_archive 0.3.1-probe.4 fails_to_start; list 0.3.1-probe.4 secret-a; run 0.3.1-probe.4
check "d) does not start after the swap: result" "failed new_version_fails_to_start" "$(json state < "$P/state.json") $(json reason < "$P/state.json")"
check "d) fallback: program as before" "$INST_BEFORE" "$(sum "$P/inst/cinevia-server")"
check "d) fallback: web client as before" "old" "$(cat "$P/inst/web/index.html")"

# e) good approval: load, check, swap, .old, restart
build_archive 0.3.1-probe.5 good; list 0.3.1-probe.5 secret-a; run 0.3.1-probe.5
check "e) good approval: result" "done, restart needed" "$(json state < "$P/state.json"), restart $( [ "$(json restart_needed < "$P/state.json")" = true ] && echo needed || echo "not needed")"
check "e) program reports" "0.3.1-probe.5" "$("$P/inst/cinevia-server" --version 2>&1)"
check "e) previous version as .old" "$INST_BEFORE" "$(sum "$P/inst/cinevia-server.old" 2>/dev/null)"
check "e) web client swapped, previous one as web.old" "new 0.3.1-probe.5 / old" "$(cat "$P/inst/web/index.html") / $(cat "$P/inst/web.old/index.html" 2>/dev/null)"
check "e) archive cleaned up" "0 archives" "$(find "$P/data/update" -name '*.tar.gz' | wc -l | tr -d ' ') archives"
stop
start
check "e) after the restart: version" "0.3.1-probe.5" "$(curl -s --max-time 5 "$API/server" | json software.version)"
check "e) after the restart: state" "done" "$(api "$API/update" | json state)"
a=$(api "$API/audit?limit=50" | python3 -I -c 'import json,sys; print(",".join(e.get("kind","") for e in json.load(sys.stdin).get("items",[]) if e.get("kind","").startswith("update")))')
check "e) audit" "update (5), _failed (4), _done (2)" \
    "update ($(echo "$a" | tr ',' '\n' | grep -cx update)), _failed ($(echo "$a" | tr ',' '\n' | grep -cx update_failed)), _done ($(echo "$a" | tr ',' '\n' | grep -cx update_done))"
stop

# ------------------------------------------------------------------ 5. Consideration for viewers (S74)
# Own instance: fresh program and data directory, started as by systemd with Restart=on-failure
# (INVOCATION_ID set -> mode self with restart; after exit 75 the loop starts it again).
PROTO_CHECK=${APPROVAL_PROBE_CHECK:-$REPO/check/.build/debug/proto-check}
if [ ! -x "$PROTO_CHECK" ]; then
    step "f) S74 with --restart-probe" "proto-check built (cd check && swift build)" "missing: $PROTO_CHECK" failed
else
    mkdir -p "$P/inst2/web" "$P/data2"
    cp "$B" "$P/inst2/cinevia-server"; chmod 755 "$P/inst2/cinevia-server"
    printf 'old' > "$P/inst2/web/index.html"
    printf '{"updateChannel": "%s/approvals.json", "lookup": false}\n' "$CHANNEL" > "$P/data2/configuration.json"
    TOKEN2=$("$P/inst2/cinevia-server" token create --data "$P/data2" --name S74 --permissions read,play,manage 2>&1 | grep -o 'mh1_[A-Za-z0-9_-]*' | head -1)
    SPORT2=$(free_port)
    API2="http://127.0.0.1:$SPORT2/api/v2"
    run_service() {
        while :; do
            (cd "$P" && INVOCATION_ID=approval-probe CINEVIA_PROBE_KEY=$PUB_A CINEVIA_PROBE_WAIT=8 CINEVIA_PROBE_ANNOUNCEMENT=6 \
                exec "$P/inst2/cinevia-server" start --source "$P/source" --data "$P/data2" --port "$SPORT2" --address 127.0.0.1 \
                --without-tls --without-bonjour --log-level info) >> "$P/server2.log" 2>&1
            st=$?
            [ $st = 75 ] || { echo "service ends with $st" >> "$P/server2.log"; break; }
            echo "service: restart after exit 75" >> "$P/server2.log"
        done
    }
    run_service &
    SERVICE_PID=$!
    for _ in $(seq 1 60); do curl -s --max-time 2 "$API2/health" >/dev/null 2>&1 && break; sleep 0.5; done
    build_archive 0.3.1-probe.6 good; list 0.3.1-probe.6 secret-a
    curl -s --max-time 20 -H "Authorization: Bearer $TOKEN2" -X POST "$API2/update/check" > "$P/checked2.json"
    check "f) instance as under systemd: mode, offered" "self 0.3.1-probe.6" "$(json mode < "$P/checked2.json") $(json available.version < "$P/checked2.json")"
    "$TL" 420 "$PROTO_CHECK" --url "http://127.0.0.1:$SPORT2" --token "$TOKEN2" --only S74 --restart-probe --report "$REPORT-s74" > "$P/s74.log" 2>&1; st=$?
    check "f) S74 with --restart-probe ($(grep '^S74:\|S74: ' "$REPORT-s74.md" 2>/dev/null | tail -1 | sed 's/^- //' | cut -c1-200))" "exit 0, 1 passed" \
        "exit $st, $(tail -1 "$P/s74.log" | sed -E 's/.*: ([0-9]+) ok.*/\1 passed/')"
    [ $st = 0 ] || sed 's/^/    /' "$P/s74.log" | tail -8
    check "f) after the announced restart: version, state" "0.3.1-probe.6 done" \
        "$(curl -s --max-time 5 "$API2/server" | json software.version) $(curl -s --max-time 5 -H "Authorization: Bearer $TOKEN2" "$API2/update" | json state)"
    check "f) restarts by the service" "1" "$(grep -c 'service: restart after exit 75' "$P/server2.log")"
    check "f) log: waited, announced" "waited 1 time, announced 1 time" \
        "waited $(grep -c 'waiting, a stream is running' "$P/server2.log") time, announced $(grep -c 'restart announced in 6 s' "$P/server2.log") time"
    check "f) the announced restart does not count as a crash" "0 lines" "$(grep -c 'without a clean shutdown' "$P/server2.log") lines"
    service_stop
fi

# ------------------------------------------------------------------ 6. Report
mkdir -p "$(dirname "$REPORT")"
{
    echo "# Approval probe"
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| Date | $(date -u +%Y-%m-%dT%H:%M:%SZ) |"
    echo "| Commit | $(git rev-parse --short HEAD) |"
    echo "| Machine | $PL, probe build (\`-DAPPROVAL_PROBE\`) in \`$BUILD\` |"
    echo "| Keys | two throwaway pairs under \`$P/keys\` (deleted at the end); the real keys were not touched |"
    echo "| Channel | \`$CHANNEL/approvals.json\` (python3 http.server, 127.0.0.1 only) |"
    echo "| Result | **$( [ $FAILED = 0 ] && echo passed || echo "$FAILED differences")**, ${#ROWS[@]} steps |"
    echo
    echo "| Step | expected | received | |"
    echo "|---|---|---|---|"
    printf '%s\n' "${ROWS[@]}"
    echo
    echo "Generated by \`scripts/approval-probe.sh\`. The new version in cases a to f is a launcher that"
    echo "sets the probe version and starts the probe binary; the Linux archives in step 3 are the real ones from \`dist/\`."
} > "$REPORT.md"
echo "Report: $REPORT.md ($FAILED differences)"
[ $FAILED = 0 ]
