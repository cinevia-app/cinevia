#!/bin/bash
# Checks the first installation for customers end to end without root, without systemd and without Docker (macOS
# or Linux, also in CI): install-server.sh without arguments below a root folder, with an attached disk from a
# fake lsblk output; then the real server started the way the unit starts it (own configuration, data below /var/lib,
# TLS with a self-generated certificate), and the setup the way the web client does it: state open, first access,
# drives with suggestions, adopt a source, catalog, pairing code, state done, a restart keeps the source. On Linux
# also the converter without ffmpeg: keeps running and says what is missing.
# Last "Pi broken" (server session 38): backup on the disk, new SD card (new root folder), disk moved over,
# install-server.sh --restore; afterwards access, pairing, source, progress, watchlist, settings and key as before
# (with proto-check S68 if built).
#
#   scripts/check-first-install.sh [SERVER [CONVERTER [CHECK]]]
#       default .build/debug/cinevia-server, .build/debug/cinevia-converter (swift build) and
#       check/.build/debug/proto-check (cd check && swift build; if missing, without S68)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
CONVERTER=${2:-.build/debug/cinevia-converter}
CHECK=${3:-check/.build/debug/proto-check}
[ -x "$SERVER" ] || { echo "server missing: $SERVER (swift build)" >&2; exit 2; }
W=$(mktemp -d "${TMPDIR:-/tmp}/check-first.XXXXXX")
PID="" UPID=""
cleanup() {
    [ -n "$UPID" ] && kill "$UPID" 2>/dev/null
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    wait 2>/dev/null || true
    [ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT
FAILED=0
ok() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; FAILED=1; }
check() { local text=$1; shift; if "$@"; then ok "$text"; else fail "$text"; fi; }
field() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }

case "$(uname -m)" in arm64|aarch64) ARCH=aarch64 ;; *) ARCH=x86_64 ;; esac
DIST=$W/dist; mkdir -p "$DIST/web"
for p in cinevia-server cinevia-converter; do
    # the server placeholder "speaks" sd_notify like the real one (install-server.sh looks for the text of Systemd.ready)
    printf '#!/bin/sh\n# reports to the watchdog (sd_notify)\necho 0.0.0-probe\n' > "$DIST/$p-linux-$ARCH" 
    (cd "$DIST" && shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256")
done
echo '<!doctype html><title>Probe</title>' > "$DIST/web/index.html"
(cd "$DIST" && shasum -a 256 web/index.html > web.sha256)

# Pi with SD card (system), an attached disk "Films", a stick mounted by the desktop
# and a small FAT partition that does not qualify
cat > "$W/lsblk" <<'LSBLK'
NAME="mmcblk0" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="63864569856"
NAME="mmcblk0p1" TYPE="part" FSTYPE="vfat" UUID="4EF5-6F55" LABEL="bootfs" MOUNTPOINT="/boot/firmware" PKNAME="mmcblk0" SIZE="536870912"
NAME="mmcblk0p2" TYPE="part" FSTYPE="ext4" UUID="ce208fd3-38a8-424a-87a2-cd44114eb820" LABEL="rootfs" MOUNTPOINT="/" PKNAME="mmcblk0" SIZE="63327698944"
NAME="sda" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="2000398934016"
NAME="sda1" TYPE="part" FSTYPE="ext4" UUID="0b5c8a3e-1111-4a2b-9c3d-123456789abc" LABEL="Films" MOUNTPOINT="" PKNAME="sda" SIZE="2000397795328"
NAME="sdb" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="64023257088"
NAME="sdb1" TYPE="part" FSTYPE="exfat" UUID="1234-ABCD" LABEL="USB Stick" MOUNTPOINT="/media/pi/USB Stick" PKNAME="sdb" SIZE="64022208512"
NAME="sdc" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="1031798784"
NAME="sdc1" TYPE="part" FSTYPE="vfat" UUID="AAAA-0001" LABEL="SMALL" MOUNTPOINT="" PKNAME="sdc" SIZE="1030750208"
NAME="sdd" TYPE="disk" FSTYPE="" UUID="" LABEL="" MOUNTPOINT="" PKNAME="" SIZE="4000787030016"
NAME="sdd1" TYPE="part" FSTYPE="ntfs" UUID="5E1A2B3C4D5E6F70" LABEL="" MOUNTPOINT="" PKNAME="sdd" SIZE="4000785960960"
LSBLK

# ---------------------------------------------------------------- Installation without arguments
R=$W/root
scripts/install-server.sh --root "$R" --from "$DIST" --lsblk-file "$W/lsblk" > "$W/install.log" 2>&1 \
    && ok "install-server.sh without arguments" || { fail "install-server.sh without arguments"; cat "$W/install.log"; }
check "configuration without a source, port 8443, web folder" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["sources"]==[] and k["port"]==8443 and k["webFolder"].endswith("/web"), k' \
    "$R/etc/cinevia/configuration.json"
check "converter installed too (its binary was next to it)" test -f "$R/etc/systemd/system/cinevia-converter.service"
check "no sources.conf without --source" test ! -e "$R/etc/systemd/system/cinevia-server.service.d/sources.conf"
check "watchdog drop-in for a binary with sd_notify" grep -qx 'WatchdogSec=60' "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
check "unit allows the disk places" grep -qx 'ReadWritePaths=-/srv -/mnt -/media -/run/media' "$R/etc/systemd/system/cinevia-server.service"
check "fstab: disk Films to /srv/cinevia/Films" grep -qx 'UUID=0b5c8a3e-1111-4a2b-9c3d-123456789abc /srv/cinevia/Films ext4 defaults,nofail,noatime,x-systemd.device-timeout=10s 0 0' "$R/etc/fstab"
check "fstab: NTFS without a name with ntfs3 and permissions for cinevia" grep -qx 'UUID=5E1A2B3C4D5E6F70 /srv/cinevia/disk-5E1A2B3C ntfs3 defaults,nofail,noatime,x-systemd.device-timeout=10s,uid=cinevia,gid=cinevia,umask=0002 0 0' "$R/etc/fstab"
check "fstab: nothing from the system, the stick and the small partition" test "$(grep -c '^UUID=' "$R/etc/fstab")" = 2
check "note about the stick below /media" grep -q 'Note: /media/pi/USB Stick is mounted by the desktop' "$W/install.log"
check "daily backup at 03:30 to the disk, not to the SD card" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["backupFolder"]=="/srv/cinevia/Films/.cinevia-backup" and k["backupDaily"]=="03:30", k' \
    "$R/etc/cinevia/configuration.json"
check "backup folder created on the disk" test -d "$R/srv/cinevia/Films/.cinevia-backup"
check "the end names the address in the browser" grep -q "https://$(hostname).local:8443/web/" "$W/install.log"
scripts/install-server.sh --root "$R" --from "$DIST" --lsblk-file "$W/lsblk" > /dev/null 2>&1
check "second run does not enter a disk twice" test "$(grep -c '^UUID=' "$R/etc/fstab")" = 2
check "install-server --dry-run shows the disks" bash -c \
    "scripts/install-server.sh --dry-run --from '$DIST' --lsblk-file '$W/lsblk' 2>&1 | grep -q '/srv/cinevia/Films ext4'"

# ---------------------------------------------------------------- First start like the unit
# The disk: a folder with films, shown through setupSearchPlaces (on the Pi it would be the mount point)
DISK=$W/disk
mkdir -p "$DISK/Films/New" "$DISK/Music"
printf 'x' > "$DISK/Films/First Film (2001).mkv"
# a real small MP4 (24 KB), so that a title is created (progress and watchlist for "Pi broken")
cp CineviaCore/Tests/CineviaCoreTests/FuzzData/small.mp4 "$DISK/Films/New/Second Film (2002).mp4"
printf 'x' > "$DISK/Music/song.mp3"
python3 -I - "$R/etc/cinevia/configuration.json" "$DISK" "$R" <<'PY'
import json, sys
k = json.load(open(sys.argv[1])); k["setupSearchPlaces"] = [sys.argv[2]]; k["webFolder"] = sys.argv[3] + k["webFolder"]
k["backupFolder"] = sys.argv[3] + k["backupFolder"]
json.dump(k, open(sys.argv[1], "w"), indent=2)
PY
DATA=$R/var/lib/cinevia
CONFFILE=$R/etc/cinevia/configuration.json
PORT=48996
U="https://127.0.0.1:$PORT/api/v2"
# Like install-server.sh at the start: a token only for the converter
"$SERVER" token create --data "$DATA" --name "Converter probe" --permissions read,play,convert 2>/dev/null | sed -n 2p > "$W/converter.token"
start() {
    "$SERVER" start --data "$DATA" --configuration "$CONFFILE" \
        --port "$PORT" --address 127.0.0.1 --without-bonjour >>"$W/server.log" 2>&1 &
    PID=$!
    for _ in $(seq 1 80); do curl -ks -m 2 "$U/health" >/dev/null 2>&1 && return 0; sleep 0.25; done
    return 1
}
request() { # request METHOD PATH [JSON] -> body; status in $W/status
    local m=$1 p=$2 j=${3:-}
    local args=(-ks -m 10 -o "$W/body" -w '%{http_code}' -X "$m")
    [ -n "${TOKEN:-}" ] && args+=(-H "Authorization: Bearer $TOKEN")
    [ -n "$j" ] && args+=(-H 'Content-Type: application/json' --data "$j")
    curl "${args[@]}" "$U$p" > "$W/status" || echo 000 > "$W/status"
    cat "$W/body"
}
status() { cat "$W/status"; }

check "server starts with the generated configuration, TLS self-generated" start
check "certificate created in the data folder" test -n "$(find "$DATA" -name 'certificate*.pem' | head -1)"
check "log names the address for the setup" grep -q "/web/" "$W/server.log"
check "log: no source yet" grep -q "No source yet" "$W/server.log"
TOKEN=""
check "/health: setup open (the converter token does not count)" test "$(request GET /health | field 'd["setup"]')" = open
check "/server: setup open" test "$(request GET /server | field 'd["setup"]')" = open
check "/web/ delivers the web client" bash -c "curl -ks -m 5 https://127.0.0.1:$PORT/web/ | grep -q doctype"

RES=$(request POST /setup '{"name": "Browser"}')
check "POST /setup: 201 with token and manage" bash -c "[ '$(status)' = 201 ] && echo '$RES' | python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d[\"token\"] and \"manage\" in d[\"permissions\"]'"
TOKEN=$(echo "$RES" | field 'd["token"]' 2>/dev/null || true)
SAVED=$TOKEN; TOKEN=""
request POST /setup '{"name": "Second"}' >/dev/null
check "second POST /setup: 409 already_set_up" bash -c "[ '$(status)' = 409 ] && grep -q already_set_up '$W/body'"
check "/health: setup done" test "$(request GET /health | field 'd["setup"]')" = "done"
TOKEN=$SAVED

DR=$(request GET /setup/drives)
check "drives: the disk with the suggestion Films (2 videos)" bash -c "echo '$DR' | python3 -I -c '
import json,sys; d=json.load(sys.stdin); p=sys.argv[1]
w=[x for x in d[\"items\"] if x[\"path\"]==p]; assert w, d
v={x[\"path\"]: x[\"videos\"] for x in w[0][\"suggestions\"]}; assert v.get(p+\"/Films\")==2 and p+\"/Music\" not in v, v' '$DISK'"
request POST /sources '{"path": "Films"}' >/dev/null
check "POST /sources relative: 400" test "$(status)" = 400
SRC=$(request POST /sources "{\"path\": \"$DISK/Films\"}")
check "POST /sources: 201, removable" bash -c "[ '$(status)' = 201 ] && echo '$SRC' | grep -q '\"removable\":true'"
SID=$(echo "$SRC" | field 'd["id"]' 2>/dev/null || true)
FILES=0
for _ in $(seq 1 60); do
    FILES=$(request GET "/sources/$SID" | field 'd.get("files", 0)' 2>/dev/null || echo 0)
    [ "$FILES" = 2 ] && break; sleep 0.5
done
check "source read at once: 2 files" test "$FILES" = 2
check "sources.json in the data folder" grep -q "$DISK/Films" "$DATA/sources.json"

TOKEN=""
PAIRING=$(request POST /pairing '{"device_name": "TV", "device_kind": "tv", "platform": "tvos"}' | field 'd["id"]' 2>/dev/null || true)
TOKEN=$SAVED
check "GET /pairing shows the waiting pairing with a code" bash -c "[ \"\$(curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/pairing | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(len(d[\"items\"][0][\"code\"]))')\" = 6 ]"
# The TV confirms with the code that the page shows: now paired (for "Pi broken" below)
CODE=$(request GET /pairing | field 'd["items"][0]["code"]' 2>/dev/null || true)
TOKEN=""
TV=$(request POST "/pairing/$PAIRING/confirm" "{\"code\": \"$CODE\"}" | field 'd["token"]' 2>/dev/null || true)
TOKEN=$SAVED
check "TV paired (token from the code)" test -n "$TV"

kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""
check "restart" start
check "after the restart: source still there, setup done" bash -c "[ \"\$(curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/sources | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)[\"items\"]))')\" = 1 ] && curl -ks -m 5 $U/health | grep -q '\"setup\":\"done\"'"

# ---------------------------------------------------------------- Pi broken: new SD card, old disk
# Create a state as in daily use: progress, watchlist, a setting; then back up like the night at 03:30.
# Titles are created at the end of ingesting (after the restart it is still running): wait for it
TID=""
for _ in $(seq 1 120); do
    TID=$(request GET /titles | field 'd["items"][0]["id"]' 2>/dev/null || true)
    [ -n "$TID" ] && break; sleep 0.25
done
check "a title from the real MP4" test -n "$TID"
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
request PUT "/progress/$TID" "{\"position\": 1234.5, \"duration\": 6000, \"changed_at\": \"$NOW\"}" >/dev/null
check "progress set ($TID)" test "$(status)" = 200 || true
[ "$(status)" = 200 ] || echo "     status $(status): $(head -c 300 "$W/body")"
request PUT "/lists/watchlist/$TID" >/dev/null
check "watchlist set" grep -qE '^20[01]$' "$W/status"
grep -qE '^20[01]$' "$W/status" || echo "     status $(status): $(head -c 300 "$W/body")"
request PATCH /settings '{"conversion_night_window": "23:00-06:30"}' >/dev/null
check "setting set" test "$(status)" = 200
SPKI_BEFORE=$(curl -ks -m 5 "$U/server" | field 'd["key_fingerprint"]' 2>/dev/null || true)
S68=0
if [ -x "$CHECK" ]; then
    S68=1
    "$CHECK" --url "https://127.0.0.1:$PORT" --insecure --token "$SAVED" --only S68 --snapshot "$W/snapshot.json" --quiet > "$W/s68-before.log" 2>&1
    check "S68: state noted" test -s "$W/snapshot.json"
else
    echo "--   S68 skipped: $CHECK is missing (cd check && swift build)"
fi
BAK=$R/srv/cinevia/Films/.cinevia-backup
check "back up to the disk (like every day)" "$SERVER" backup --data "$DATA" --configuration "$CONFFILE" --after "$BAK" > "$W/backup.log" 2>&1
check "snapshot with sources.json, access.sqlite and tls" bash -c "S=\$(ls -d '$BAK'/backup-* | tail -1); test -f \"\$S/sources.json\" && test -f \"\$S/access.sqlite\" && test -d \"\$S/tls\""   # language-check: german-data
kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""

# New SD card: a fresh root folder; the disk is moved over (the folder moves along). The archive contains the
# real server of this machine here, so that install-server.sh can call it for the restore.
R2=$W/root-new
mkdir -p "$R2/srv/cinevia"
mv "$R/srv/cinevia/Films" "$R2/srv/cinevia/Films"
DIST2=$W/dist-real; mkdir -p "$DIST2/web"
cp "$SERVER" "$DIST2/cinevia-server-linux-$ARCH"
cp "$DIST/cinevia-converter-linux-$ARCH" "$DIST/web/index.html" "$DIST2/" 2>/dev/null; mv "$DIST2/index.html" "$DIST2/web/"
(cd "$DIST2" && for p in cinevia-server cinevia-converter; do shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256"; done && shasum -a 256 web/index.html > web.sha256)
scripts/install-server.sh --root "$R2" --from "$DIST2" --lsblk-file "$W/lsblk" > "$W/new1.log" 2>&1 \
    && ok "new SD card: install-server.sh without arguments" || { fail "new SD card: install-server.sh"; cat "$W/new1.log"; }
check "new SD card: note about the backup on the disk" grep -q "sudo ./install-server.sh --restore" "$W/new1.log"
scripts/install-server.sh --root "$R2" --from "$DIST2" --lsblk-file "$W/lsblk" --restore > "$W/new2.log" 2>&1 \
    && ok "install-server.sh --restore" || { fail "install-server.sh --restore"; cat "$W/new2.log"; }
check "restore: checksums OK, snapshot from the disk" grep -q "checksums OK" "$W/new2.log"
python3 -I - "$R2/etc/cinevia/configuration.json" "$DISK" "$R2" <<'PY'
import json, sys
k = json.load(open(sys.argv[1])); k["setupSearchPlaces"] = [sys.argv[2]]; k["webFolder"] = sys.argv[3] + k["webFolder"]
k["backupFolder"] = sys.argv[3] + k["backupFolder"]
json.dump(k, open(sys.argv[1], "w"), indent=2)
PY
DATA=$R2/var/lib/cinevia CONFFILE=$R2/etc/cinevia/configuration.json
check "new SD card: server starts" start
check "log: restored from the backup" grep -q "Restored on .* from the backup of" "$W/server.log"
check "setup done, no new access needed" bash -c "curl -ks -m 5 $U/health | grep -q '\"setup\":\"done\"'"
check "the same key: paired devices keep pinning" test "$(curl -ks -m 5 "$U/server" | field 'd["key_fingerprint"]' 2>/dev/null)" = "$SPKI_BEFORE"
check "the browser access still works" test "$(request GET /me | field 'd["name"]' 2>/dev/null)" = Browser
TOKEN=$TV
check "the TV stays paired (its token works)" test "$(request GET /me >/dev/null; status)" = 200
TOKEN=$SAVED
check "source from the browser back again" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/sources | grep -q '$DISK/Films'"
check "progress back again" test "$(request GET "/progress/$TID" | field 'd["position"]' 2>/dev/null)" = 1234.5
check "web client: backup_restored in /settings" bash -c "curl -ks -m 5 -H 'Authorization: Bearer $SAVED' $U/settings | python3 -I -c 'import json,sys; w=json.load(sys.stdin)[\"backup_restored\"]; assert w[\"snapshot\"] <= w[\"at\"] and w[\"version\"], w'"
if [ "$S68" = 1 ]; then
    "$CHECK" --url "https://127.0.0.1:$PORT" --insecure --token "$SAVED" --only S68 --snapshot "$W/snapshot.json" > "$W/s68.log" 2>&1
    check "S68: state as before the backup" grep -q "^ok   S68" "$W/s68.log"
    grep -q "^ok   S68" "$W/s68.log" || cat "$W/s68.log"
fi

# ---------------------------------------------------------------- Converter without ffmpeg (Linux only: macOS can smooth)
if [ "$(uname -s)" = Linux ] && [ -x "$CONVERTER" ] && [ -s "$W/converter.token" ]; then
    SPKI=$(sed -n 's/.*Key ID (SPKI SHA-256): //p' "$W/server.log" | tail -1)
    mkdir -p "$W/empty"
    PATH="$W/empty:/usr/bin:/bin" "$CONVERTER" serve --server "https://127.0.0.1:$PORT" --token-file "$W/converter.token" \
        ${SPKI:+--key "$SPKI"} --ffmpeg "$W/empty/ffmpeg" \
        --work-folder "$W/work" > "$W/converter.log" 2>&1 &
    UPID=$!
    for _ in $(seq 1 20); do grep -q "ffmpeg is missing" "$W/converter.log" && break; sleep 0.25; done
    sleep 1
    check "converter without ffmpeg: message with apt install" grep -q "sudo apt update && sudo apt install -y ffmpeg" "$W/converter.log"
    check "converter without ffmpeg keeps running" kill -0 "$UPID"
else
    echo "--   converter without ffmpeg: only on Linux (macOS can smooth)"
fi

if [ "$FAILED" != 0 ]; then echo "--- server.log"; tail -30 "$W/server.log"; fi
[ "$FAILED" = 0 ] && echo "First installation: all passed" || echo "First installation: failures"
exit "$FAILED"
