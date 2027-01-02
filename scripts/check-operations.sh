#!/bin/bash
# Checks install-server.sh, update.sh and install.sh without root and without systemd (macOS or Linux, also in CI):
# dry run, installation below a root folder, a second run keeps the configuration, start of the server
# with the generated configuration.json, update and rollback, uninstall, migration of older installations
# (former product name, German names of 1.x) and the old German option names.
#
#   scripts/check-operations.sh [SERVER]   SERVER: server executable for this machine
#                                          (default .build/debug/cinevia-server, otherwise without the start probe)
set -euo pipefail
cd "$(dirname "$0")/.."
SERVER=${1:-.build/debug/cinevia-server}
W=$(mktemp -d "${TMPDIR:-/tmp}/check-operations.XXXXXX")
PID=""
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
FAILED=0
ok() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; FAILED=1; }
check() { local text=$1; shift; if "$@"; then ok "$text"; else fail "$text"; fi; }
mode() { if stat -c %a "$1" >/dev/null 2>&1; then stat -c %a "$1"; else stat -f %Lp "$1"; fi; }

case "$(uname -m)" in arm64|aarch64) ARCH=aarch64 ;; *) ARCH=x86_64 ;; esac
if [ -f dist/cinevia-server-linux-$ARCH ] && [ -f dist/cinevia-converter-linux-$ARCH ]; then
    DIST=dist
else
    # without a built dist/: placeholders with checksums (the scripts only check files)
    DIST=$W/dist; mkdir -p "$DIST/web"
    for p in cinevia-server cinevia-converter; do
        printf '#!/bin/sh\necho 0.0.0-probe\n' > "$DIST/$p-linux-$ARCH"
        (cd "$DIST" && shasum -a 256 "$p-linux-$ARCH" > "$p-linux-$ARCH.sha256")
    done
    echo '<!doctype html>' > "$DIST/web/index.html"
    (cd "$DIST" && shasum -a 256 web/index.html > web.sha256)
fi
echo "dist: $DIST ($ARCH)"

if command -v shellcheck >/dev/null; then
    SCRIPTS=(install.sh scripts/install-server.sh scripts/update.sh scripts/linux/common.sh scripts/legacy-v1/options.sh)
    SCRIPTS+=(scripts/legacy-v1/migrate.sh scripts/legacy-v1/aktualisieren.sh)   # language-check: german-data
    SCRIPTS+=(scripts/inline-legacy-options.sh scripts/check-operations.sh scripts/approval-probe.sh)
    check "shellcheck" shellcheck -S warning -x -P SCRIPTDIR "${SCRIPTS[@]}"
fi

R=$W/root Q="$W/fil ms"
mkdir -p "$Q"
check "install-server --dry-run changes nothing" bash -c "scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --converter >/dev/null && [ ! -e '$R' ]"
check "install-server --dry-run: converter.env with --port" bash -c "scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --port 48443 --converter 2>&1 | grep -q 'SERVER=https://127.0.0.1:48443$'"
check "install-server --root" bash -c "scripts/install-server.sh --root '$R' --from '$DIST' --source '$Q' --port 48991 --converter --server https://pi:48991 --key abc= --source-mount /mnt/films >$W/log1 2>&1"
for f in usr/local/bin/cinevia-server usr/local/bin/cinevia-converter usr/local/share/cinevia/web/index.html \
         etc/cinevia/configuration.json etc/cinevia/converter.env etc/systemd/system/cinevia-server.service \
         etc/systemd/system/cinevia-converter.service etc/systemd/system/cinevia-server.service.d/sources.conf \
         etc/systemd/system/cinevia-converter.service.d/mounts.conf \
         etc/systemd/system/cinevia-update.path etc/systemd/system/cinevia-update.service \
         usr/local/share/cinevia/tools/update.sh usr/local/share/cinevia/tools/linux/common.sh \
         usr/local/share/cinevia/tools/legacy-v1/options.sh usr/local/share/cinevia/tools/legacy-v1/migrate.sh; do
    check "present: /$f" test -f "$R/$f"
done
check "server executable (755)" test "$(mode "$R/usr/local/bin/cinevia-server")" = 755
check "self-update helper executable (755)" test "$(mode "$R/usr/local/share/cinevia/tools/update.sh")" = 755
check "helper runs update.sh --job" grep -q '^ExecStart=/usr/local/share/cinevia/tools/update.sh --job /var/lib/cinevia/update$' "$R/etc/systemd/system/cinevia-update.service"
check "path unit waits for job.json" grep -q '^PathExists=/var/lib/cinevia/update/job.json$' "$R/etc/systemd/system/cinevia-update.path"
check "configuration.json 640" test "$(mode "$R/etc/cinevia/configuration.json")" = 640
check "/etc/cinevia 750" test "$(mode "$R/etc/cinevia")" = 750
check "converter.env 600" test "$(mode "$R/etc/cinevia/converter.env")" = 600
check "configuration is JSON with source and port" python3 -I -c '
import json,sys; k=json.load(open(sys.argv[1])); assert k["sources"]==[sys.argv[2]] and k["port"]==48991, k' "$R/etc/cinevia/configuration.json" "$Q"
check "drop-in names the source (with spaces in quotes)" grep -qx "ReadWritePaths=\"-$Q\"" "$R/etc/systemd/system/cinevia-server.service.d/sources.conf"
check "converter.env with server and key" grep -q '^OPTIONS=--key abc= --source-mount /mnt/films$' "$R/etc/cinevia/converter.env"
if grep -aq 'reports to the watchdog (sd_notify)' "$DIST/cinevia-server-linux-$ARCH"; then 
    check "watchdog drop-in for a binary with sd_notify" test -f "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
else
    check "no watchdog drop-in for a binary without sd_notify (older version)" test ! -e "$R/etc/systemd/system/cinevia-server.service.d/watchdog.conf"
fi
check "unit starts with the /etc configuration and /var/lib" grep -q '^ExecStart=/usr/local/bin/cinevia-server start --data /var/lib/cinevia --configuration /etc/cinevia/configuration.json$' "$R/etc/systemd/system/cinevia-server.service"
check "converter unit: serve with token file, work folder and OPTIONS" grep -q '^ExecStart=/usr/local/bin/cinevia-converter serve --server ${SERVER} --token-file %d/token --work-folder /var/lib/cinevia-converter $OPTIONS$' "$R/etc/systemd/system/cinevia-converter.service"

echo '{"sources": [], "port": 48992}' > "$W/own.json"; cp "$W/own.json" "$R/etc/cinevia/configuration.json"
R3=$W/root3
check "install-server --root without --server: converter.env with --port" bash -c "scripts/install-server.sh --root '$R3' --from '$DIST' --source '$Q' --port 48443 --converter >/dev/null 2>&1 && grep -qx 'SERVER=https://127.0.0.1:48443' '$R3/etc/cinevia/converter.env'"
# Server session 59: backup to any folder; outside /srv, /mnt, /media a drop-in with ReadWritePaths
R4=$W/root4
check "install-server --backup-to /data/s --snapshots 14: configuration and drop-in" bash -c "scripts/install-server.sh --root '$R4' --from '$DIST' --source '$Q' --without-disks --without-converter --backup-to /data/s --snapshots 14 >/dev/null 2>&1 && grep -q '\"backupFolder\": \"/data/s\"' '$R4/etc/cinevia/configuration.json' && grep -q '\"backupKeep\": 14' '$R4/etc/cinevia/configuration.json' && grep -qx 'ReadWritePaths=\"-/data/s\"' '$R4/etc/systemd/system/cinevia-server.service.d/backup.conf' && [ -d '$R4/data/s' ]"
R5=$W/root5
check "install-server --backup-to below /mnt: no drop-in needed" bash -c "scripts/install-server.sh --root '$R5' --from '$DIST' --source '$Q' --without-disks --without-converter --backup-to /mnt/raid/film-backup/cinevia-backup >/dev/null 2>&1 && grep -q '/mnt/raid/film-backup/cinevia-backup' '$R5/etc/cinevia/configuration.json' && [ ! -f '$R5/etc/systemd/system/cinevia-server.service.d/backup.conf' ]"
check "install-server --snapshots 0 aborts" bash -c "! scripts/install-server.sh --dry-run --from '$DIST' --snapshots 0 >/dev/null 2>&1"
check "install-server --backup-to relative aborts" bash -c "! scripts/install-server.sh --dry-run --from '$DIST' --backup-to raid >/dev/null 2>&1"
# IDs as on the Pi (run 60, server session 67): /etc/passwd and /etc/group use 984 to 999 except 997 and 996;
# a container's redis runs as 997 (visible only as a process), postgres owns files as 996 (only below /mnt).
# useradd --system would have given 997/996; expected 983 and 982. Without looking at the files it would be 996.
ST=$W/ids; mkdir -p "$ST/bin" "$ST/mnt"
cat > "$ST/bin/getent" <<'STUB'
#!/bin/bash
case $1 in passwd|group) printf 'root:x:0:0\n'; for k in 984 985 986 987 988 989 990 991 992 993 994 995 998 999; do printf 'sys%s:x:%s:%s\n' "$k" "$k" "$k"; done; printf 'media:x:1000:1000\n' ;; *) exit 2 ;; esac
STUB
cat > "$ST/bin/ps" <<'STUB'
#!/bin/bash
[ "$*" = "-e -o uid= -o gid=" ] && { printf '    0     0\n  997   998\n'; exit 0; }
[ "$*" = "-e -o uid=,pid=,cgroup=,comm=" ] && { printf '  997  8030 0::/system.slice/docker-93b.scope redis-server\n  997  8100 0::/system.slice/cinevia-server.service cinevia-server\n'; exit 0; }
exec /bin/ps "$@"
STUB
cat > "$ST/bin/id" <<'STUB'
#!/bin/bash
if [ -n "${USER_EXISTS:-}" ]; then case $* in cinevia|cinevia-converter) exit 0 ;; "-u cinevia") echo 997; exit 0 ;; "-u cinevia-converter") echo 996; exit 0 ;; esac; fi
case $* in cinevia|cinevia-converter) exit 1 ;; esac
exec /usr/bin/id "$@"
STUB
cat > "$ST/bin/timeout" <<'STUB'
#!/bin/bash
shift; [ "$1" = find ] && { printf '996\n996\n1000\n1000\n'; exit 0; }
exec "$@"
STUB
chmod +x "$ST/bin/"*
check "install-server --dry-run: free IDs 983/982 next to a container (process 997, files 996)" bash -c "out=\$(PATH='$ST/bin':\$PATH CINEVIA_ID_FOLDERS='$ST/mnt' scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --converter 2>&1) && grep -q -- '--uid 983 --gid cinevia ' <<< \"\$out\" && grep -q -- '--uid 982 --gid cinevia-converter ' <<< \"\$out\" && grep -q -- 'groupadd --system --gid 983 cinevia\$' <<< \"\$out\""
check "install-server --dry-run: without looking at the files it would be 996 (counter-check)" bash -c "PATH='$ST/bin':\$PATH CINEVIA_ID_FOLDERS='$ST/does-not-exist' scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --without-converter 2>&1 | grep -q -- '--uid 996 --gid cinevia '"
check "install-server --dry-run: existing user with a foreign process under its ID warns (only redis, not cinevia-server)" bash -c "out=\$(USER_EXISTS=1 PATH='$ST/bin':\$PATH CINEVIA_ID_FOLDERS='$ST/mnt' scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --without-converter 2>&1) && grep -q 'Foreign processes also run under the ID 997 of cinevia (8030 redis-server)' <<< \"\$out\" && ! grep -q -- 'useradd' <<< \"\$out\""
# Server session 61: moving a manual start (--data-from): take over the state, old folder unchanged.
# Data folder of a 1.x manual start (German file names); the server renames them at startup.
H=$W/manual; R6=$W/root6
mkdir -p "$H/tls" "$H/bilder" "$H/untertitel/dat-1" "$H/aktualisierung" "$H/web" "$H/sicherungen/sicherung-x"   # language-check: german-data
OLD=(katalog.sqlite katalog.sqlite-wal zugang.sqlite abgleich.sqlite einstellungen.json audit.jsonl)   # language-check: german-data
OLD+=(tls/zertifikat.pem tls/schluessel.pem bilder/Q1.png untertitel/dat-1/3.vtt aktualisierung/kanal-vertrauen.json)   # language-check: german-data
OLD+=(aktualisierung/auftrag.json web/index.html sicherungen/sicherung-x/stand.json server.sperre katalog.sqlite-shm)   # language-check: german-data
OLD+=(konfiguration.json)   # language-check: german-data
for f in "${OLD[@]}"; do
    printf 'content of %s, source %s\n' "$f" "$Q" > "$H/$f"
done
printf 'start=2026-11-14T16:07:15Z pid=%s\n' 999999 > "$H/laeuft"   # language-check: german-data
chmod 600 "$H/tls/schluessel.pem" "$H/zugang.sqlite"   # language-check: german-data
printf 'old\nmh1_probe_converter\n' > "$W/converter-token.txt"
sums() { (cd "$1" && find . -type f -exec shasum -a 256 {} + | sort -k2); }
sums "$H" > "$W/manual.before"
check "install-server --data-from --dry-run changes nothing and shows no token" bash -c "out=\$(scripts/install-server.sh --dry-run --from '$DIST' --source '$Q' --converter --data-from '$H' --converter-token-from '$W/converter-token.txt' 2>&1) && [ ! -e '$R6' ] && grep -q 'katalog.sqlite' <<< \"\$out\" && ! grep -q mh1_probe <<< \"\$out\""   # language-check: german-data
check "install-server --root --data-from (old file names)" bash -c "scripts/install-server.sh --root '$R6' --from '$DIST' --source '$Q' --port 48994 --converter --data-from '$H' --converter-token-from '$W/converter-token.txt' >$W/move.log 2>&1"
D6=$R6/var/lib/cinevia
taken() { local f; for f in "$@"; do cmp -s "$H/$f" "$D6/$f" || { echo "     missing or different: $f"; return 1; }; done; }
check "move: catalog with WAL, accesses, lookup, settings, audit" taken katalog.sqlite katalog.sqlite-wal zugang.sqlite abgleich.sqlite einstellungen.json audit.jsonl   # language-check: german-data
check "move: certificate, images, recognized subtitles, channel trust" taken tls/zertifikat.pem tls/schluessel.pem bilder/Q1.png untertitel/dat-1/3.vtt aktualisierung/kanal-vertrauen.json   # language-check: german-data
check "move: marker, lock, -shm, web, backups, update job and configuration stay behind" bash -c "for f in laeuft server.sperre katalog.sqlite-shm web sicherungen aktualisierung/auftrag.json konfiguration.json; do [ ! -e '$D6'/\$f ] || exit 1; done"   # language-check: german-data
check "move: key and accesses keep their permissions (600), tls 700" bash -c "[ \"\$(stat -c %a '$D6/tls/schluessel.pem' 2>/dev/null || stat -f %Lp '$D6/tls/schluessel.pem')\" = 600 ] && [ \"\$(stat -c %a '$D6/zugang.sqlite' 2>/dev/null || stat -f %Lp '$D6/zugang.sqlite')\" = 600 ] && [ \"\$(stat -c %a '$D6/tls' 2>/dev/null || stat -f %Lp '$D6/tls')\" = 700 ]"   # language-check: german-data
check "move: new configuration.json with source and port, the old one next to it for reference (640)" bash -c "grep -q '\"port\": 48994' '$R6/etc/cinevia/configuration.json' && cmp -s '$H/konfiguration.json' '$R6/etc/cinevia/configuration.manual-start.json' && [ \"\$(stat -c %a '$R6/etc/cinevia/configuration.manual-start.json' 2>/dev/null || stat -f %Lp '$R6/etc/cinevia/configuration.manual-start.json')\" = 640 ]"   # language-check: german-data
check "move: converter token is the last line, mode 600" bash -c "[ \"\$(cat '$R6/etc/cinevia/converter.token')\" = mh1_probe_converter ] && [ \"\$(stat -c %a '$R6/etc/cinevia/converter.token' 2>/dev/null || stat -f %Lp '$R6/etc/cinevia/converter.token')\" = 600 ]"
check "move: token is not in the output" bash -c "! grep -q mh1_probe '$W/move.log'"
check "move: old marker without a process only a warning, source found in the catalog" bash -c "grep -q 'did not end cleanly' '$W/move.log' && ! grep -q 'does not occur in the catalog taken over' '$W/move.log'"
check "move: old folder unchanged" bash -c "$(declare -f sums); sums '$H' | cmp -s - '$W/manual.before'"
check "moving a second time aborts and leaves the state" bash -c "printf newer > '$D6/audit.jsonl'; ! scripts/install-server.sh --root '$R6' --from '$DIST' --source '$Q' --data-from '$H' >$W/move2.log 2>&1 && grep -q 'Move only into an empty data directory' '$W/move2.log' && [ \"\$(cat '$D6/audit.jsonl')\" = newer ]"
# a process that looks like the manual start (called with "start"), and its marker
printf '#!/bin/sh\nsleep 300\n' > "$W/manual-server"; chmod 755 "$W/manual-server"
"$W/manual-server" start --data "$H" 2>/dev/null & SLEEPER=$!
printf 'start=2026-11-14T16:07:15Z pid=%s\n' "$SLEEPER" > "$H/laeuft"   # language-check: german-data
check "move aborts while the old server is running (nothing created)" bash -c "! scripts/install-server.sh --root '$W/root7' --from '$DIST' --source '$Q' --data-from '$H' >$W/move3.log 2>&1 && grep -q 'still running (PID $SLEEPER' '$W/move3.log' && [ ! -e '$W/root7/var/lib/cinevia/katalog.sqlite' ] && [ ! -e '$W/root7/usr' ]"   # language-check: german-data
# if the sh with its sleep already ends after pkill, kill fails: under set -e no reason to abort (CI 31880)
pkill -P "$SLEEPER" 2>/dev/null || true; kill "$SLEEPER" 2>/dev/null || true; wait "$SLEEPER" 2>/dev/null || true
rm -f "$H/laeuft"   # language-check: german-data
check "move: a foreign source is reported" bash -c "scripts/install-server.sh --root '$W/root8' --from '$DIST' --source /somewhere/else --without-converter --data-from '$H' 2>&1 | grep -q 'Source /somewhere/else does not occur in the catalog taken over'"
check "--data-from without a catalog, relative, with --restore or --without-server aborts" bash -c "! scripts/install-server.sh --dry-run --from '$DIST' --data-from '$W' >/dev/null 2>&1 && ! scripts/install-server.sh --dry-run --from '$DIST' --data-from manual >/dev/null 2>&1 && ! scripts/install-server.sh --dry-run --from '$DIST' --data-from '$H' --restore >/dev/null 2>&1 && ! scripts/install-server.sh --dry-run --from '$DIST' --data-from '$H' --without-server --converter --server https://pi:8443 >/dev/null 2>&1"
check "--converter-token-from without a file or with an empty last line aborts" bash -c "printf 'mh1_x\n\n' > '$W/empty.txt'; ! scripts/install-server.sh --dry-run --from '$DIST' --converter-token-from '$W/missing.txt' >/dev/null 2>&1 && ! scripts/install-server.sh --dry-run --from '$DIST' --converter-token-from '$W/empty.txt' >/dev/null 2>&1"
# --data-from with the current names (a 2.x manual start)
HN=$W/manual-new; R10=$W/root10
mkdir -p "$HN/tls" "$HN/images" "$HN/update"
for f in catalog.sqlite access.sqlite lookup.sqlite settings.json sources.json tls/certificate.pem tls/key.pem images/Q1.png update/channel-trust.json configuration.json; do
    printf 'content of %s, source %s\n' "$f" "$Q" > "$HN/$f"
done
printf 'start=2026-11-14T16:07:15Z pid=%s\n' 999999 > "$HN/running"
check "install-server --root --data-from (current file names)" bash -c "scripts/install-server.sh --root '$R10' --from '$DIST' --source '$Q' --without-converter --data-from '$HN' >$W/move-new.log 2>&1 && for f in catalog.sqlite access.sqlite lookup.sqlite settings.json sources.json tls/key.pem images/Q1.png update/channel-trust.json; do cmp -s '$HN'/\$f '$R10/var/lib/cinevia'/\$f || exit 1; done && [ ! -e '$R10/var/lib/cinevia/running' ] && cmp -s '$HN/configuration.json' '$R10/etc/cinevia/configuration.manual-start.json' && grep -q 'did not end cleanly' '$W/move-new.log'"
check "second run keeps the configuration" bash -c "scripts/install-server.sh --root '$R' --from '$DIST' --source /other >/dev/null && cmp -s '$W/own.json' '$R/etc/cinevia/configuration.json'"

if [ -x "$SERVER" ]; then
    # load the generated configuration with the real server (new root, so that the file is as generated)
    R2=$W/root2
    scripts/install-server.sh --root "$R2" --from "$DIST" --source "$Q" --port 48993 >/dev/null 2>&1
    "$SERVER" start --data "$R2/var/lib/cinevia" --configuration "$R2/etc/cinevia/configuration.json" \
        --without-tls --without-bonjour --address 127.0.0.1 >"$W/server.log" 2>&1 &
    PID=$!
    ANSWER=""
    for _ in $(seq 1 40); do
        ANSWER=$(curl -s -m 2 http://127.0.0.1:48993/api/v2/server 2>/dev/null || true)
        [ -n "$ANSWER" ] && break; sleep 0.25
    done
    check "server starts with the generated configuration.json (port 48993)" grep -q software <<< "$ANSWER"
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    check "server observes the source (log)" grep -q "Observer: 1 folders" "$W/server.log"
    # move end to end (server session 61): manual start with the real server, then start as the service directory;
    # the token stays valid and the certificate key is the same (devices stay paired)
    HE=$W/manual-real; R9=$W/root9; QE=$W/source-real; mkdir -p "$HE" "$QE"
    # a file so that the catalog knows the source path; no film, so no title and no lookup on the network
    printf 'not a film\n' > "$QE/note.txt"
    wait_for() { for _ in $(seq 1 80); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.25; done; return 1; }
    "$SERVER" start --source "$QE" --data "$HE" --port 48995 --without-bonjour --address 127.0.0.1 >"$W/manual.log" 2>&1 &
    PID=$!
    wait_for " running: " "$W/manual.log" || true
    wait_for "Catalog: 1 files" "$W/manual.log" || true
    MOVE_TOKEN=$("$SERVER" token create --data "$HE" --name Move --permissions read 2>/dev/null | sed -n 2p)
    SPKI_OLD=$(sed -n 's/^Key ID (SPKI SHA-256): //p' "$W/manual.log" | tail -1)
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    check "move real: manual start ran, token and key ID there, marker gone after the end" bash -c "[ -n '$MOVE_TOKEN' ] && [ -n '$SPKI_OLD' ] && [ ! -e '$HE/running' ]"
    check "move real: install-server --data-from" bash -c "scripts/install-server.sh --root '$R9' --from '$DIST' --source '$QE' --port 48996 --without-converter --data-from '$HE' >$W/move-real.log 2>&1 && ! grep -q '^Warning' '$W/move-real.log' || { cat '$W/move-real.log'; exit 1; }"
    "$SERVER" start --data "$R9/var/lib/cinevia" --configuration "$R9/etc/cinevia/configuration.json" \
        --without-bonjour --address 127.0.0.1 >"$W/move-server.log" 2>&1 &
    PID=$!
    wait_for " running: " "$W/move-server.log" || true
    wait_for "Catalog: 1 files" "$W/move-server.log" || true
    STATUS=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $MOVE_TOKEN" https://127.0.0.1:48996/api/v2/titles 2>/dev/null || true)
    WITHOUT=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' https://127.0.0.1:48996/api/v2/titles 2>/dev/null || true)
    SPKI_NEW=$(sed -n 's/^Key ID (SPKI SHA-256): //p' "$W/move-server.log" | tail -1)
    kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true; PID=""
    check "move real: the token of the manual start works on the moved server (200, without token 401)" test "$STATUS/$WITHOUT" = 200/401
    check "move real: same key ID, no new certificate" test -n "$SPKI_NEW" -a "$SPKI_NEW" = "$SPKI_OLD"
    check "move real: catalog taken over, not created again" grep -q 'Catalog: 1 files (0 new' "$W/move-server.log"
else
    echo "--   start probe skipped: $SERVER is missing (swift build)"
fi

check "update --dry-run" bash -c "scripts/update.sh --dry-run --root '$R' --from '$DIST' >/dev/null"
check "update --root creates .previous" bash -c "scripts/update.sh --root '$R' --from '$DIST' >/dev/null && test -f '$R/usr/local/bin/cinevia-server.previous' && test -f '$R/usr/local/bin/cinevia-converter.previous' && test -f '$R/etc/systemd/system/cinevia-server.service.previous'"
cp "$DIST/cinevia-server-linux-$ARCH" "$W/wrong"; echo x >> "$W/wrong"
mkdir -p "$W/wrong-dist"; cp "$W/wrong" "$W/wrong-dist/cinevia-server-linux-$ARCH"; cp "$DIST/cinevia-server-linux-$ARCH.sha256" "$W/wrong-dist/"
check "update rejects a wrong checksum" bash -c "! scripts/update.sh --root '$R' --from '$W/wrong-dist' --only server >/dev/null 2>&1 && cmp -s '$DIST/cinevia-server-linux-$ARCH' '$R/usr/local/bin/cinevia-server'"
mkdir -p "$W/job-link" && ln -sf /etc/hosts "$W/job-link/job.json"
check "helper follows no link as job.json" bash -c "out=\$(scripts/update.sh --root '$R' --job '$W/job-link' 2>&1) && exit 1; grep -q 'is missing or a link' <<< \"\$out\""
check "update --sha256 without --only rejected" bash -c "! scripts/update.sh --root '$R' --from '$DIST' --sha256 00 >/dev/null 2>&1"
echo new > "$R/usr/local/bin/cinevia-server.previous"
check "update --rollback swaps in .previous" bash -c "scripts/update.sh --root '$R' --rollback --only server >/dev/null && grep -qx new '$R/usr/local/bin/cinevia-server' && cmp -s '$DIST/cinevia-server-linux-$ARCH' '$R/usr/local/bin/cinevia-server.previous'"
echo new > "$R/usr/local/bin/cinevia-converter.previous"
check "update --nur umwandler (old option and value) rolls back the converter" bash -c "scripts/update.sh --wurzel '$R' --zurueck --nur umwandler >/dev/null && grep -qx new '$R/usr/local/bin/cinevia-converter'"   # language-check: german-data

check "uninstall keeps configuration and data" bash -c "scripts/install-server.sh --root '$R' --uninstall >/dev/null && [ ! -e '$R/usr/local/bin/cinevia-server' ] && [ ! -e '$R/etc/systemd/system/cinevia-server.service' ] && [ ! -e '$R/usr/local/share/cinevia' ] && [ -f '$R/etc/cinevia/configuration.json' ] && [ -d '$R/var/lib/cinevia' ]"
check "uninstall --delete-data removes everything" bash -c "scripts/install-server.sh --root '$R' --uninstall --delete-data >/dev/null && [ ! -e '$R/etc/cinevia' ] && [ ! -e '$R/var/lib/cinevia' ] && [ ! -e '$R/var/lib/cinevia-converter' ]"
check "source untouched" test -d "$Q"

# Archive as scripts/build-linux.sh builds it: binaries, web/, scripts, linux/, legacy-v1/, the 1.x helper shim,
# install.sh with legacy-v1/options.sh inlined
REL=$W/release; BUILD=$W/archive-build/cinevia-0.0.0-linux-$ARCH
mkdir -p "$REL" "$BUILD/linux" "$BUILD/legacy-v1"
cp -R "$DIST"/cinevia-server-linux-$ARCH* "$DIST"/cinevia-converter-linux-$ARCH* "$DIST/web" "$DIST/web.sha256" "$BUILD/"
scripts/inline-legacy-options.sh install.sh scripts/legacy-v1/options.sh > "$BUILD/install.sh"; chmod 755 "$BUILD/install.sh"
cp scripts/install-server.sh scripts/update.sh scripts/legacy-v1/aktualisieren.sh "$BUILD/"   # language-check: german-data
cp scripts/linux/common.sh scripts/linux/*.service scripts/linux/*.path "$BUILD/linux/"
cp scripts/legacy-v1/options.sh scripts/legacy-v1/migrate.sh "$BUILD/legacy-v1/"
cp docs/operations.md "$BUILD/" 2>/dev/null || true
(cd "$W/archive-build" && COPYFILE_DISABLE=1 tar -czf "$REL/cinevia-0.0.0-linux-$ARCH.tar.gz" "cinevia-0.0.0-linux-$ARCH")
(cd "$REL" && shasum -a 256 "cinevia-0.0.0-linux-$ARCH.tar.gz" > SHA256SUMS)
# install.sh as published on its own (options inlined): copied alone into an empty folder. Downloads are checked with it: in the
# source tree install.sh takes a leftover dist/ (the CI runner keeps it between jobs) instead of downloading
ALONE=$W/alone; mkdir -p "$ALONE"; cp "$BUILD/install.sh" "$ALONE/"
check "install.sh: downloads, checks the sum and runs install-server.sh from the archive" bash -c "out=\$('$ALONE/install.sh' --dry-run --non-interactive --url 'file://$REL' --source '$Q' 2>&1) && grep -q 'Checksum ok: cinevia-0.0.0-linux-$ARCH.tar.gz' <<< \"\$out\" && grep -q 'cinevia-0.0.0-linux-$ARCH/install-server.sh' <<< \"\$out\" && grep -q 'ReadWritePaths' <<< \"\$out\" && grep -q 'Dry run: nothing changed' <<< \"\$out\""
cp -R "$REL" "$W/wrong-rel"; echo x >> "$W/wrong-rel/cinevia-0.0.0-linux-$ARCH.tar.gz"
check "install.sh: a wrong checksum aborts before install-server.sh" bash -c "out=\$('$ALONE/install.sh' --dry-run --non-interactive --url 'file://$W/wrong-rel' 2>&1) && exit 1; grep -q 'checksum of cinevia-0.0.0-linux-$ARCH.tar.gz is wrong' <<< \"\$out\" && ! grep -q '== Installing' <<< \"\$out\""
check "install.sh --archive with SHA256SUMS next to it" bash -c "./install.sh --dry-run --non-interactive --archive '$REL/cinevia-0.0.0-linux-$ARCH.tar.gz' 2>&1 | grep -q 'Dry run: nothing changed'"
check "install.sh --from dist from the source tree" bash -c "./install.sh --dry-run --non-interactive --from '$DIST' --source '$Q' 2>&1 | grep -q 'Dry run: nothing changed'"
# Old German option names (before 2.0.0) as hidden aliases (scripts/legacy-v1/options.sh)
check "install.sh with old options (--probe --ohne-fragen --quelle --kopplung --von --ohne-umwandler)" bash -c "out=\$(./install.sh --probe --ohne-fragen --kopplung 5 --quelle '$Q' --von '$DIST' --ohne-umwandler 2>&1) && grep -q 'Dry run: nothing changed' <<< \"\$out\" && grep -q 'ReadWritePaths' <<< \"\$out\" && ! grep -q '== Converter' <<< \"\$out\""   # language-check: german-data
check "install-server.sh with old options (--probe --quelle --umwandler --schluessel --quelle-mount)" bash -c "scripts/install-server.sh --probe --von '$DIST' --quelle '$Q' --umwandler --server https://pi:8443 --schluessel abc= --quelle-mount /mnt/x 2>&1 | grep -q '^|   OPTIONS=--key abc= --source-mount /mnt/x$'"   # language-check: german-data
check "install.sh alone: options file inlined" bash -c "grep -q '^legacy_v1_option() {\$' '$ALONE/install.sh' && ! grep -q '^# @legacy-v1-options@\$' '$ALONE/install.sh'"
check "install.sh alone: old options" bash -c "cd '$ALONE' && out=\$(bash ./install.sh --ohne-fragen --kopplung 5 --quelle '$Q' --probe --url 'file://$REL' --ohne-umwandler 2>&1) && grep -q 'Dry run: nothing changed' <<< \"\$out\" && grep -q 'ReadWritePaths=\"-$Q\"' <<< \"\$out\""   # language-check: german-data
check "install.sh alone: options of the setup tool (--non-interactive --pairing-wait --source --url --dry-run --port --from)" bash -c "cd '$ALONE' && out=\$(bash ./install.sh --non-interactive --pairing-wait 5 --source '$Q' --url 'file:///nowhere' --dry-run --port 9443 --from '$BUILD' 2>&1) && grep -q 'Dry run: nothing changed' <<< \"\$out\" && grep -q '\"port\": 9443' <<< \"\$out\" && grep -q 'SERVER=https://127.0.0.1:9443' <<< \"\$out\""

# Debian package from the same archive (scripts/linux/build-deb.py): structure, control file, content, scripts
check "build-deb.py: package from the archive" bash -c "python3 -I scripts/linux/build-deb.py '$REL/cinevia-0.0.0-linux-$ARCH.tar.gz' >/dev/null"
DEB=$REL/cinevia_0.0.0_$([ "$ARCH" = aarch64 ] && echo arm64 || echo amd64).deb
check "build-deb.py: ar with debian-binary 2.0, control and data; postinst runs install-server.sh/update.sh" python3 -I - "$DEB" "$ARCH" <<'PY'
import io, sys, tarfile
d = open(sys.argv[1], "rb").read()
assert d[:8] == b"!<arch>\n", "not ar"
i, parts = 8, {}
while i < len(d):
    header = d[i:i + 60]; name = header[:16].decode().strip(); n = int(header[48:58])
    parts[name] = d[i + 60:i + 60 + n]; i += 60 + n + (n % 2)
assert list(parts) == ["debian-binary", "control.tar.gz", "data.tar.gz"], list(parts)
assert parts["debian-binary"] == b"2.0\n"
c = tarfile.open(fileobj=io.BytesIO(parts["control.tar.gz"]))
control = c.extractfile("./control").read().decode()
assert "Package: cinevia\n" in control and "Version: 0.0.0\n" in control, control
assert ("Architecture: arm64" if sys.argv[2] == "aarch64" else "Architecture: amd64") in control
post = c.extractfile("./postinst").read().decode()
assert "install-server.sh\" --from \"$B\" --without-disks" in post and "update.sh\" --from \"$B\"" in post, post
assert c.getmember("./postinst").mode == 0o755
t = tarfile.open(fileobj=io.BytesIO(parts["data.tar.gz"]))
names = {m.name: m for m in t.getmembers()}
for p in ["./usr/lib/cinevia/install-server.sh", "./usr/lib/cinevia/update.sh", "./usr/lib/cinevia/linux/cinevia-server.service",
          "./usr/lib/cinevia/legacy-v1/migrate.sh", "./usr/share/doc/cinevia/copyright", f"./usr/lib/cinevia/cinevia-server-linux-{sys.argv[2]}"]:
    assert p in names, p
assert names["./usr/lib/cinevia/install-server.sh"].mode == 0o755 and all(m.uid == 0 and m.gid == 0 for m in names.values())
assert not any(m.issym() or m.islnk() for m in names.values())
PY
if command -v dpkg-deb >/dev/null; then
    check "dpkg-deb reads the package" bash -c "dpkg-deb --info '$DEB' >/dev/null && dpkg-deb --contents '$DEB' | grep -q './usr/lib/cinevia/install-server.sh'"
fi

# Rename (server session 77): an installation under the former product name moves over on installing
O=$(. scripts/legacy-v1/migrate.sh >/dev/null 2>&1; printf %s "${LEGACY_V1_OLD_ID:?}")   # the former product name (LegacyV1)
RA=$W/root-old
mkdir -p "$RA/etc/systemd/system/$O-server.service.d" "$RA/var/lib/$O/tls" "$RA/etc/$O" "$RA/usr/local/bin" "$RA/usr/local/share/$O/web"   # language-check: german-data
echo old > "$RA/var/lib/$O/katalog.sqlite"; echo secret > "$RA/var/lib/$O/tls/schluessel.pem"   # language-check: german-data
printf '[Unit]\n' > "$RA/etc/systemd/system/$O-server.service"   # language-check: german-data
printf '[Service]\nReadWritePaths="-/mnt/films"\n' > "$RA/etc/systemd/system/$O-server.service.d/quellen.conf"   # language-check: german-data
printf '{\n  "quellen": ["/mnt/films"],\n  "port": 48997,\n  "webOrdner": "/usr/local/share/%s/web",\n  "sicherungOrdner": "/srv/%s/Films/.%s-sicherung"\n}\n' "$O" "$O" "$O" > "$RA/etc/$O/konfiguration.json"   # language-check: german-data
echo old > "$RA/usr/local/bin/$O-server"   # language-check: german-data
check "rename: the old installation moves over" bash -c "scripts/install-server.sh --root '$RA' --from '$DIST' --without-disks --without-converter > '$W/rename.log' 2>&1"
check "rename: catalog and key in /var/lib/cinevia, old place is a link" bash -c "grep -qx old '$RA/var/lib/cinevia/katalog.sqlite' && grep -qx secret '$RA/var/lib/cinevia/tls/schluessel.pem' && [ -L '$RA/var/lib/$O' ]"   # language-check: german-data
check "rename: configuration stays (port) as configuration.json, web folder points to cinevia, backup on the disk stays" bash -c "grep -q '\"port\": 48997' '$RA/etc/cinevia/configuration.json' && grep -q '\"webOrdner\": \"/usr/local/share/cinevia/web\"' '$RA/etc/cinevia/configuration.json' && grep -q '/srv/$O/Films/.$O-sicherung' '$RA/etc/cinevia/configuration.json' && [ -L '$RA/etc/$O' ]"   # language-check: german-data
check "rename: drop-in sources.conf at cinevia-server, old unit and binary gone, link for own scripts" bash -c "grep -q 'ReadWritePaths=\"-/mnt/films\"' '$RA/etc/systemd/system/cinevia-server.service.d/sources.conf' && [ ! -e '$RA/etc/systemd/system/$O-server.service' ] && [ ! -e '$RA/etc/systemd/system/$O-server.service.d' ] && [ -L '$RA/usr/local/bin/$O-server' ] && [ ! -e '$RA/usr/local/share/$O' ] && [ -f '$RA/etc/systemd/system/cinevia-server.service' ]"   # language-check: german-data
check "rename: a second run has nothing left to move" bash -c "scripts/install-server.sh --root '$RA' --from '$DIST' --without-disks --without-converter 2>&1 | { ! grep -q -e 'Moving the installation' -e 'Moving files and units'; }"
mkdir -p "$W/root-old2/usr/local/bin"; echo old > "$W/root-old2/usr/local/bin/$O-server"   # language-check: german-data
check "rename: update.sh points to install-server.sh" bash -c "out=\$(scripts/update.sh --root '$W/root-old2' --from '$DIST' 2>&1) && exit 1; grep -q 'run sudo ./install-server.sh from the new archive once' <<< \"\$out\""

# German names of 1.x (2.0.0): a 1.x layout, migrated by what the 1.x self-update helper runs from the new archive
# (the shim in the archive with the old options --root/--from in German) and by install-server.sh
old_layout() { # old_layout ROOT
    local r=$1 u=$1/etc/systemd/system
    mkdir -p "$u/cinevia-server.service.d" "$u/cinevia-umwandler.service.d" "$r/etc/cinevia" "$r/var/lib/cinevia-umwandler"   # language-check: german-data
    mkdir -p "$r/var/lib/cinevia" "$r/usr/local/bin" "$r/usr/local/share/cinevia/werkzeug/linux"   # language-check: german-data
    printf '[Unit]\n' > "$u/cinevia-server.service"
    printf '[Service]\nExecStart=/usr/local/bin/cinevia-umwandler dienen\n' > "$u/cinevia-umwandler.service"   # language-check: german-data
    printf '[Service]\nReadWritePaths="-/mnt/x"\n' > "$u/cinevia-umwandler.service.d/mounts.conf"   # language-check: german-data
    printf '[Path]\n' > "$u/cinevia-aktualisieren.path"; printf '[Service]\n' > "$u/cinevia-aktualisieren.service"   # language-check: german-data
    printf '[Service]\nReadWritePaths="-/mnt/films"\n' > "$u/cinevia-server.service.d/quellen.conf"   # language-check: german-data
    printf '[Service]\nReadWritePaths="-/data/backup"\n' > "$u/cinevia-server.service.d/sicherung.conf"   # language-check: german-data
    printf '{\n  "quellen": ["/mnt/films"],\n  "port": 48998,\n  "sicherungOrdner": "/data/backup"\n}\n' > "$r/etc/cinevia/konfiguration.json"   # language-check: german-data
    printf '# Umwandler: x\n# --schluessel: y\nSERVER=https://127.0.0.1:48998\nOPTIONEN=--schluessel ABC= --quelle-mount /mnt/x\n' > "$r/etc/cinevia/umwandler.env"   # language-check: german-data
    echo mh1_old > "$r/etc/cinevia/umwandler.token"   # language-check: german-data
    echo work > "$r/var/lib/cinevia-umwandler/part.mka"   # language-check: german-data
    echo old > "$r/usr/local/bin/cinevia-umwandler"; echo old > "$r/usr/local/bin/cinevia-server"   # language-check: german-data
    echo older > "$r/usr/local/bin/cinevia-server.alt"   # language-check: german-data
    echo old > "$r/usr/local/share/cinevia/werkzeug/aktualisieren.sh"   # language-check: german-data
}
migrated() { # migrated ROOT: new names present, old ones gone, data kept, env translated
    local r=$1 u=$1/etc/systemd/system f
    for f in "$u/cinevia-converter.service" "$u/cinevia-update.path" "$u/cinevia-update.service" "$u/cinevia-converter.service.d/mounts.conf" \
        "$u/cinevia-server.service.d/sources.conf" "$u/cinevia-server.service.d/backup.conf" "$r/etc/cinevia/configuration.json" \
        "$r/etc/cinevia/converter.env" "$r/etc/cinevia/converter.token" "$r/var/lib/cinevia-converter/part.mka" "$r/usr/local/bin/cinevia-converter" \
        "$r/usr/local/share/cinevia/tools/update.sh"; do
        [ -f "$f" ] || { echo "     missing: ${f#"$r"}"; return 1; }
    done
    local gone=("$u/cinevia-umwandler.service" "$u/cinevia-umwandler.service.d" "$u/cinevia-aktualisieren.path")   # language-check: german-data
    gone+=("$u/cinevia-aktualisieren.service" "$u/cinevia-server.service.d/quellen.conf" "$u/cinevia-server.service.d/sicherung.conf")   # language-check: german-data
    gone+=("$r/etc/cinevia/konfiguration.json" "$r/etc/cinevia/umwandler.env" "$r/etc/cinevia/umwandler.token")   # language-check: german-data
    gone+=("$r/usr/local/bin/cinevia-server.alt" "$r/usr/local/share/cinevia/werkzeug")   # language-check: german-data
    for f in "${gone[@]}"; do
        [ ! -e "$f" ] || { echo "     still there: ${f#"$r"}"; return 1; }
    done
    grep -qx work "$r/var/lib/cinevia-converter/part.mka" && grep -qx mh1_old "$r/etc/cinevia/converter.token" \
        && grep -q '"port": 48998' "$r/etc/cinevia/configuration.json" \
        && grep -qx 'OPTIONS=--key ABC= --source-mount /mnt/x' "$r/etc/cinevia/converter.env" && ! grep -q '^OPTIONEN=' "$r/etc/cinevia/converter.env" \
        && grep -qx 'ReadWritePaths="-/mnt/films"' "$u/cinevia-server.service.d/sources.conf" \
        && grep -q 'cinevia-converter serve' "$u/cinevia-converter.service" \
        && [ -L "$r/var/lib/cinevia-umwandler" ] && [ -L "$r/usr/local/bin/cinevia-umwandler" ] || { echo "     content wrong"; return 1; }   # language-check: german-data
}
R11=$W/root-v1; old_layout "$R11"
check "1.x names: the old helper's call (aktualisieren.sh --wurzel --von) runs update.sh from the archive" bash -c "bash '$BUILD/aktualisieren.sh' --wurzel '$R11' --von '$BUILD' > '$W/v1-update.log' 2>&1 || { cat '$W/v1-update.log'; exit 1; }"   # language-check: german-data
check "1.x names: migrated by update.sh (units, drop-ins, /etc files, converter user folder and binary)" migrated "$R11"
check "1.x names: the old binary backup became .previous" bash -c "[ -f '$R11/usr/local/bin/cinevia-server.previous' ] && grep -q 'English names in place' '$W/v1-update.log'"
check "1.x names: a second update has nothing left to migrate" bash -c "! scripts/update.sh --root '$R11' --from '$BUILD' 2>&1 | grep -q 'Moving files and units'"
U11=$R11/etc/systemd/system/cinevia-converter.service.d/mounts.conf
rm -f "$U11"; printf 'OPTIONS=--key ABC= --source-mount /mnt/x --source-mount qu-2=/mnt/y\n' > "$R11/etc/cinevia/converter.env"
check "update.sh restores a missing mounts.conf from converter.env" bash -c "scripts/update.sh --root '$R11' --from '$BUILD' > '$W/mounts.log' 2>&1 && grep -qx 'ReadWritePaths=\"-/mnt/x\"' '$U11' && grep -qx 'ReadWritePaths=\"-/mnt/y\"' '$U11'"
echo '# own' > "$U11"
check "update.sh leaves an existing mounts.conf alone" bash -c "scripts/update.sh --root '$R11' --from '$BUILD' > '$W/mounts.log' 2>&1 && grep -qx '# own' '$U11'"
rm -f "$U11"
check "install-server.sh restores a missing mounts.conf too" bash -c "scripts/install-server.sh --root '$R11' --from '$BUILD' --without-disks --converter > '$W/mounts.log' 2>&1 && grep -qx 'ReadWritePaths=\"-/mnt/y\"' '$U11'"
# Way back from 2.x to 1.x: after a failure in the middle of the update, and with --rollback after a successful one
state_v1() { (cd "$1" && find . \( -type f -o -type l \) ! -name audit.jsonl ! -path './var/lib/cinevia/from-2.x-*' -print | sort | while IFS= read -r f; do
    printf '%s %s\n' "$f" "$(if [ -L "$f" ]; then readlink "$f"; else shasum -a 256 < "$f"; fi)"; done); }
old_data() { # old_data ROOT: data folder of a 1.x server
    local d=$1/var/lib/cinevia
    mkdir -p "$d/tls" "$d/bilder" "$d/untertitel/dat-1" "$d/aktualisierung"   # language-check: german-data
    echo catalog > "$d/katalog.sqlite"; echo access > "$d/zugang.sqlite"; echo key > "$d/tls/schluessel.pem"   # language-check: german-data
    echo poster > "$d/bilder/1.jpg"; echo cues > "$d/untertitel/dat-1/3.vtt"; echo '{}' > "$d/aktualisierung/kanal-vertrauen.json"   # language-check: german-data
    echo line > "$d/audit.jsonl"; : > "$d/server.sperre"   # language-check: german-data
}
ran_v2() { # ran_v2 ROOT: what a 2.x server does to the data folder at its first start
    local d=$1/var/lib/cinevia
    mv "$d/katalog.sqlite" "$d/catalog.sqlite"; mv "$d/zugang.sqlite" "$d/access.sqlite"; mv "$d/tls/schluessel.pem" "$d/tls/key.pem"   # language-check: german-data
    mv "$d/bilder" "$d/images"; mv "$d/untertitel" "$d/subtitles"; mv "$d/aktualisierung" "$d/update"   # language-check: german-data
    echo converted > "$d/catalog.sqlite"; echo converted > "$d/access.sqlite"; echo more >> "$d/audit.jsonl"
}
R13=$W/root-v1d; old_layout "$R13"; old_data "$R13"; state_v1 "$R13" > "$W/v1.before"
check "1.x: a wrong checksum leaves the installation as it is" bash -c "! scripts/update.sh --root '$R13' --from '$W/wrong-dist' >'$W/v1-sum.log' 2>&1 && grep -q 'checksum of' '$W/v1-sum.log'"
state_v1 "$R13" > "$W/v1.after"
check "1.x: configuration and units still under their old names after it" diff "$W/v1.before" "$W/v1.after"
# A failure in the middle, after the migration: the new server binary cannot be written
BROKEN=$W/broken-build; cp -R "$BUILD" "$BROKEN"; printf '%s\n' 'install_file() { case "$2" in */cinevia-server) return 1 ;; esac; cp "$1" "$2"; chmod "$3" "$2"; }' >> "$BROKEN/linux/common.sh"
check "1.x: a failure while installing puts everything back" bash -c "! '$BROKEN/update.sh' --root '$R13' --from '$BROKEN' >'$W/v1-fail.log' 2>&1 && grep -q 'Moving files and units' '$W/v1-fail.log' && grep -q 'The 1.x installation is back' '$W/v1-fail.log'"
state_v1 "$R13" > "$W/v1.after"
check "1.x: same files with the same content after the failure" diff "$W/v1.before" "$W/v1.after"
check "1.x: update, then the 2.x server converts the data" bash -c "scripts/update.sh --root '$R13' --from '$BUILD' >'$W/v1-ok.log' 2>&1 && test -f '$R13/etc/cinevia/configuration.json' && test -d '$R13/var/lib/cinevia-before-2.0'"
ran_v2 "$R13"
check "1.x: --rollback brings back programs, configuration and data" bash -c "scripts/update.sh --root '$R13' --rollback >'$W/v1-back.log' 2>&1 && grep -q 'The 1.x installation is back' '$W/v1-back.log'"
state_v1 "$R13" > "$W/v1.after"
check "1.x: same files with the same content after --rollback" diff "$W/v1.before" "$W/v1.after"
check "1.x: what the 2.x server wrote is kept aside, the audit log goes on" bash -c "grep -qx converted '$R13'/var/lib/cinevia/from-2.x-*/catalog.sqlite && grep -qx more '$R13/var/lib/cinevia/audit.jsonl'"
check "1.x: the update works again afterwards, the one after it removes the copy" bash -c "scripts/update.sh --root '$R13' --from '$BUILD' >/dev/null 2>&1 && test -d '$R13/var/lib/cinevia-before-2.0' && scripts/update.sh --root '$R13' --from '$BUILD' >/dev/null 2>&1 && test ! -e '$R13/var/lib/cinevia-before-2.0'"
R12=$W/root-v1b; old_layout "$R12"
check "1.x names: install-server.sh --root over the old layout" bash -c "scripts/install-server.sh --root '$R12' --from '$BUILD' --without-disks --converter > '$W/v1-install.log' 2>&1 || { cat '$W/v1-install.log'; exit 1; }"
check "1.x names: migrated by install-server.sh, converter.env and configuration kept" migrated "$R12"
check "1.x names: dry run over the old layout changes nothing" bash -c "R=$W/root-v1c; $(declare -f old_layout); old_layout \$R; before=\$(cd \$R && find . | sort); scripts/update.sh --dry-run --root \$R --from '$BUILD' >/dev/null 2>&1 && [ \"\$(cd \$R && find . | sort)\" = \"\$before\" ]"

check "converter unit keeps the thread priority lines out of the journal (run 63)" grep -qx 'LogFilterPatterns=~Failed to set thread priority for worker thread' scripts/linux/cinevia-converter.service
check "unit allows chown after ~@privileged (group of the media file for sidecars, run 62)" awk '/^SystemCallFilter=~@privileged/ { p = NR } /^SystemCallFilter=@chown$/ && p { c = NR } END { exit !(c > p) }' scripts/linux/cinevia-server.service
if command -v systemd-analyze >/dev/null; then
    check "systemd-analyze verify" systemd-analyze verify scripts/linux/cinevia-server.service
fi
[ "$FAILED" = 0 ] && echo "Operations: all passed" || echo "Operations: failures"
exit "$FAILED"
