#!/bin/bash
# Updates a server and converter set up with install-server.sh. Description: docs/operations.md.
#
#   sudo scripts/update.sh                       # from ../dist or next to the script
#   sudo scripts/update.sh --from /tmp/new       # folder with binaries, *.sha256, web/, web.sha256
#   sudo scripts/update.sh --url https://example.org/cinevia/1.0.0 --sha256 <hex> --only server
#   sudo scripts/update.sh --rollback            # put the previous version (<program>.previous) back
#   update.sh --job /var/lib/cinevia/update      # self-update helper (systemd)
#
#   --dry-run / --root DIR   dry run as with install-server.sh
#   --only server|converter  only this program (default: what is installed)
#   --sha256 HEX             expected checksum (with --only); otherwise <file>.sha256 from the same source
#   --arch A                 aarch64 or x86_64 (default: this machine)
#
# Per program: checksum, --version of the new binary, old version to <program>.previous (and its unit to
# <unit>.previous), the new one atomically into place, restart the service, for the server wait until
# GET /api/v2/server reports the new version; otherwise back to .previous. Configuration, catalog and tokens stay
# untouched. Installations under older names (German units and files before 2.0.0) are migrated first
# (legacy-v1/migrate.sh), also when the 1.x self-update helper runs this script under its old name.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=linux/common.sh
source "$SCRIPT_DIR/linux/common.sh"

FROM="" URL="" SHA="" ONLY="" ARCH="" ROLLBACK=0 JOB=""
usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
legacy_v1_arguments "$@"
set -- "${ARGUMENTS[@]+"${ARGUMENTS[@]}"}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --root) ROOT_DIR=${2:?}; shift ;;
        --from) FROM=${2:?}; shift ;;
        --url) URL=${2%/}; shift ;;
        --sha256) SHA=${2:?}; shift ;;
        --only) ONLY=$(legacy_v1_value "${2:?}"); shift ;;
        --arch) ARCH=${2:?}; shift ;;
        --rollback) ROLLBACK=1 ;;
        --job) JOB=${2:?}; shift ;;
        -h|--help) usage ;;
        *) echo "Unknown option: $1" >&2; usage 2 ;;
    esac
    shift
done
[ -n "$ROOT_DIR" ] && ROOT_DIR=$(cd "$ROOT_DIR" && pwd)
require_root
[ -n "$ARCH" ] || ARCH=$(architecture)
[ -n "$SHA" ] && [ -z "$ONLY" ] && die "--sha256 applies to one program: --only server or --only converter"
[ -n "$FROM" ] && [ -n "$URL" ] && die "--from or --url, not both"

# ---------------------------------------------------------------- Self-update helper
# The server (user cinevia) has put the archive and job.json into $JOB. None of it is trustworthy: job and
# archive are copied into a folder for root only, where the INSTALLED binary checks signature (keys in the binary),
# checksum, size and that the version is newer. Only then is it unpacked and the update.sh from the archive
# installs it (swap, web, restart, fallback). Result for the server in $JOB/result.json.
if [ -n "$JOB" ]; then
    J=$JOB
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/update.XXXXXX")
    trap 'rm -rf "$WORK"' EXIT
    result() { # result OK VERSION REASON DETAIL
        local d; d=$(printf '%s' "$4" | tr -d '\000-\037' | cut -c1-400); d=${d//\\/\\\\}; d=${d//\"/\\\"}
        printf '{"version":"%s","ok":%s,"reason":"%s","detail":"%s"}\n' "$2" "$1" "$3" "$d" > "$WORK/result.json"
        run install -m 0640 -o root -g "$SERVICE_USER" "$WORK/result.json" "$J/result.json.new"
        run mv -f "$J/result.json.new" "$J/result.json"
        say "Result: ok=$1 $2 $3 $4"
    }
    # Copy without following links (-P) and check the copy in the folder for root only: the user cinevia
    # could swap the file for a link to a root-only file between the check and the copy.
    copy() { rm -f "$2"; cp -P "$1" "$2" 2>/dev/null && [ -f "$2" ] && [ ! -L "$2" ]; }
    copy "$J/job.json" "$WORK/job.json" || die "$J/job.json is missing or a link"
    rm -f "$J/job.json"
    BIN=$(target $BIN_DIR/$SERVER_BIN)
    V=$("$BIN" update check --job "$WORK/job.json" --only-version 2>&1 | tail -1) || {
        result false "?" signature_wrong "job rejected: $V"; exit 1; }
    case "$V" in [0-9]*.[0-9]*.[0-9]*) ;; *) result false "?" approval_invalid "version: $V"; exit 1 ;; esac
    case "$V" in *[!0-9A-Za-z.-]*) result false "?" approval_invalid "version: $V"; exit 1 ;; esac
    NAME=$ID-$V-linux-$ARCH
    copy "$J/$NAME.tar.gz" "$WORK/archive.tar.gz" || { result false "$V" install_failed "$NAME.tar.gz is missing or a link"; exit 1; }
    rm -f "$J/$NAME.tar.gz"
    status=0; out=$("$BIN" update check --job "$WORK/job.json" --archive "$WORK/archive.tar.gz" 2>&1) || status=$?
    case $status in
        0) ;;
        2) result false "$V" signature_wrong "$out"; exit 1 ;;
        3) result false "$V" checksum_wrong "$out"; exit 1 ;;
        *) result false "$V" approval_invalid "$out"; exit 1 ;;
    esac
    tar -xzf "$WORK/archive.tar.gz" -C "$WORK" || { result false "$V" approval_invalid "the archive cannot be unpacked"; exit 1; }
    [ -x "$WORK/$NAME/update.sh" ] || { result false "$V" approval_invalid "update.sh is missing from the archive"; exit 1; }
    status=0; "$WORK/$NAME/update.sh" --from "$WORK/$NAME" > "$WORK/run.log" 2>&1 || status=$?
    cat "$WORK/run.log"
    if [ $status = 0 ]; then result true "$V" "" ""; exit 0; fi
    last=$(grep -v '^$' "$WORK/run.log" | tail -1)
    if grep -q 'does not report .* after the restart' "$WORK/run.log"; then
        result false "$V" new_version_fails_to_start "$last"
    else
        result false "$V" install_failed "$last"
    fi
    exit 1
fi

# At the end, however it ends: remove the work folder; after a failure in the middle of the way from 1.x to 2.x put the 1.x
# installation back (its server knows neither the new file names nor the converted databases)
WORK=""
finish() {
    local status=$?
    trap - EXIT
    [ -n "$WORK" ] && rm -rf "$WORK"
    if [ "$status" != 0 ] && [ "${LEGACY_V1_SAVED_NOW:-0}" = 1 ]; then
        legacy_v1_put_back || warn "the 1.x installation is not completely back; the copy is in ${LEGACY_V1_SAVED:-}"
        printf 'Error: %s\n' "${FAILED_BECAUSE:-the update failed; the previous version is back}" >&2
    fi
    exit "$status"
}
trap finish EXIT

# The converter of a 1.x installation still has its old name here
old_converter() { declare -F legacy_v1_old_converter >/dev/null && legacy_v1_old_converter; }

PROGRAMS=()
case "$ONLY" in
    server) PROGRAMS=("$SERVER_BIN") ;;
    converter) PROGRAMS=("$CONVERTER_BIN") ;;
    "") for p in $SERVER_BIN $CONVERTER_BIN; do
            if [ -f "$(target $BIN_DIR/$p)" ] || { [ "$p" = "$CONVERTER_BIN" ] && old_converter; }; then
                PROGRAMS+=("$p")
            fi
        done ;;
    *) die "--only: server or converter" ;;
esac
OLD_ID=${LEGACY_V1_OLD_ID:-}
if [ ${#PROGRAMS[@]} -eq 0 ] && [ -n "$OLD_ID" ] && [ -f "$(target "$BIN_DIR/$OLD_ID-server")" ] && [ ! -L "$(target "$BIN_DIR/$OLD_ID-server")" ]; then
    die "$OLD_ID-server (before the rename) is still running here: run sudo ./install-server.sh from the new archive once, it moves the installation over (data, accesses, pairings stay)"
fi
[ ${#PROGRAMS[@]} -gt 0 ] || die "nothing installed below $(target $BIN_DIR) (run install-server.sh first)"

service_active() { [ -z "$ROOT_DIR" ] && [ "$DRY_RUN" = 0 ] && systemctl is-active --quiet "$1"; }

# Server healthy with version $1? GET /api/v2/server via localhost (without curl: only is-active). A service that is
# still starting (first ingest, database conversion) gets time as long as its process lives, at most START_AT_MOST
# seconds; one that has ended for good, starts for the fourth time or answers wrongly for 30 s has failed.
START_AT_MOST=${CINEVIA_START_AT_MOST:-900}
server_reports() {
    local expected=$1 url answer state restarts first="" ready=0 end=$((SECONDS + START_AT_MOST))
    url="$(scheme_from "$CONF")://127.0.0.1:$(port_from "$CONF")/api/v2/server"
    while [ "$SECONDS" -lt "$end" ] && [ "$ready" -lt 30 ]; do
        sleep 1
        state=$(systemctl show -p ActiveState --value "$SERVER_BIN" 2>/dev/null || true)
        restarts=$(systemctl show -p NRestarts --value "$SERVER_BIN" 2>/dev/null || true)
        [ -n "$first" ] || first=${restarts:-0}
        [ $((${restarts:-0} - first)) -lt 3 ] || return 1
        case "$state" in failed|inactive) return 1 ;; active) ;; *) continue ;; esac
        command -v curl >/dev/null || return 0
        answer=$(curl -sk -m 3 "$url" 2>/dev/null || true)
        case "$answer" in *"\"version\":\"$expected\""*|*"\"version\" : \"$expected\""*) return 0 ;; esac
        # With Type=notify "active" means that the server listens; without it only an answer says so
        if [ -n "$answer" ] || [ "$(systemctl show -p Type --value "$SERVER_BIN" 2>/dev/null)" = notify ]; then ready=$((ready + 1)); fi
    done
    return 1
}

# A converter whose old unit was replaced by the migration was stopped there: start the new one if the old one was enabled
start_migrated() {
    [ "$1" = "$CONVERTER_BIN" ] && [ "${LEGACY_V1_CONVERTER_ACTIVE:-0}" = 1 ] || return 1
    [ -s "$(target "$CONVERTER_TOKEN")" ] || { warn "$CONVERTER_TOKEN is missing; $1 stays stopped"; return 1; }
    run_system systemctl daemon-reload
    run_system systemctl enable "$1.service"
    return 0
}

restart_program() { # restart_program PROGRAM VERSION
    local p=$1 v=$2
    if ! service_active "$p" && ! start_migrated "$p" && ! { [ "$p" = "$SERVER_BIN" ] && [ "${LEGACY_V1_SERVER_ACTIVE:-0}" = 1 ]; }; then
        run_system systemctl daemon-reload
        say "$p.service is not running, no restart (systemctl start $p)"; return 0
    fi
    run_system systemctl restart "$p.service"
    [ "$p" = "$SERVER_BIN" ] || return 0
    [ -z "$ROOT_DIR" ] && [ "$DRY_RUN" = 0 ] || return 0
    server_reports "$v"
}

# ---------------------------------------------------------------- rollback
if [ "$ROLLBACK" = 1 ]; then
    # From 2.x to the 1.x it was updated from: names and data as well, not only the program
    if [ "${PROGRAMS[0]}" = "$SERVER_BIN" ] && declare -F legacy_v1_is_saved_server >/dev/null && legacy_v1_is_saved_server "$(target "$BIN_DIR/$SERVER_BIN.previous")"; then
        legacy_v1_put_back
        exit 0
    fi
    for p in "${PROGRAMS[@]}"; do
        prev=$(target $BIN_DIR/$p.previous)
        [ -f "$prev" ] || { warn "$prev is missing, $p stays"; continue; }
        run mv -f "$(target $BIN_DIR/$p)" "$(target $BIN_DIR/$p.swap)"
        run mv -f "$prev" "$(target $BIN_DIR/$p)"
        run mv -f "$(target $BIN_DIR/$p.swap)" "$prev"
        unit=$(target "$UNIT_DIR/$p.service")
        if [ -f "$unit.previous" ]; then
            run mv -f "$unit" "$unit.swap"; run mv -f "$unit.previous" "$unit"; run mv -f "$unit.swap" "$unit.previous"
        fi
        say "$p: previous version put back (the replaced one is now $p.previous)"
        setup_watchdog "$p"; run_system systemctl daemon-reload
        service_active "$p" && run systemctl restart "$p.service"
    done
    exit 0
fi

# ---------------------------------------------------------------- fetch
WORK=$(mktemp -d "${TMPDIR:-/tmp}/update.XXXXXX")
if [ -n "$URL" ]; then
    command -v curl >/dev/null || die "curl is missing"
    for p in "${PROGRAMS[@]}"; do
        say "Loading $URL/$p-linux-$ARCH"
        curl -fsSL -o "$WORK/$p-linux-$ARCH" "$URL/$p-linux-$ARCH"
        [ -n "$SHA" ] || curl -fsSL -o "$WORK/$p-linux-$ARCH.sha256" "$URL/$p-linux-$ARCH.sha256"
    done
    SOURCE=$WORK
else
    if [ -z "$FROM" ]; then
        if [ -f "$SCRIPT_DIR/${PROGRAMS[0]}-linux-$ARCH" ]; then FROM=$SCRIPT_DIR; else FROM=$SCRIPT_DIR/../dist; fi
    fi
    SOURCE=$(cd "$FROM" && pwd)
fi

# ---------------------------------------------------------------- check
declare -a VERSIONS=()
for p in "${PROGRAMS[@]}"; do
    verify_checksum "$SOURCE/$p-linux-$ARCH" "$SHA"
    v="?"
    if [ "$(uname -s)" = Linux ] && [ "$ARCH" = "$(architecture)" ]; then
        # Probe start next to the target (/tmp is often noexec)
        probe=$(target $BIN_DIR)/.$p.probe
        cp "$SOURCE/$p-linux-$ARCH" "$probe" && chmod 0755 "$probe"
        v=$("$probe" --version 2>/dev/null | tail -1) || { rm -f "$probe"; die "$p-linux-$ARCH does not start here"; }
        rm -f "$probe"
        [ -n "$v" ] || die "$p-linux-$ARCH --version prints nothing"
    fi
    old="?"; [ -x "$(target $BIN_DIR/$p)" ] && [ "$(uname -s)" = Linux ] && old=$("$(target $BIN_DIR/$p)" --version 2>/dev/null | tail -1 || echo "?")
    say "$p: $old -> $v"
    VERSIONS+=("$v")
done

# ---------------------------------------------------------------- install
# Older names (German units and files, the converter under its old name): copy for the way back, then migrate, only now
# that the new files are there and checked (the former product name: install-server.sh, see above)
if declare -F legacy_v1_save >/dev/null; then legacy_v1_save; fi
migrate_old_installation names
for i in "${!PROGRAMS[@]}"; do
    p=${PROGRAMS[$i]} v=${VERSIONS[$i]}
    bin=$(target $BIN_DIR/$p) unit=$(target "$UNIT_DIR/$p.service")
    [ -f "$bin" ] && run cp -p "$bin" "$bin.previous"
    install_file "$SOURCE/$p-linux-$ARCH" "$bin" 0755
    # The unit from the same version (its command line belongs to the binary); a converter unit replaced by the
    # migration is installed again here
    if [ -f "$SCRIPT_DIR/linux/$p.service" ] && { [ -f "$unit" ] || { [ "$p" = "$CONVERTER_BIN" ] && [ "${LEGACY_V1_CONVERTER_UNIT:-0}" = 1 ]; }; }; then
        [ -f "$unit" ] && run cp -p "$unit" "$unit.previous"
        install_file "$SCRIPT_DIR/linux/$p.service" "$unit" 0644
    fi
    setup_watchdog "$p"
    if [ "$p" = "$SERVER_BIN" ]; then allow_backup_folder; fi
    if [ "$p" = "$CONVERTER_BIN" ]; then allow_converter_mounts; fi
    run_system systemctl daemon-reload
    if ! restart_program "$p" "$v"; then
        if [ "${LEGACY_V1_SAVED_NOW:-0}" = 1 ]; then
            FAILED_BECAUSE="$p does not report $v after the restart; the previous version is back with its configuration and data"
            die "$FAILED_BECAUSE"
        fi
        warn "$p does not report $v after the restart, back to the previous version"
        run mv -f "$bin.previous" "$bin"
        [ -f "$unit.previous" ] && run cp -p "$unit.previous" "$unit"
        setup_watchdog "$p"; run_system systemctl daemon-reload
        run systemctl restart "$p.service" || true
        die "Update of $p failed (journalctl -u $p -n 50)"
    fi
    # The new version runs: a later failure (converter, web client) no longer takes the server back. The copy stays for
    # --rollback until the next update
    if [ "$p" = "$SERVER_BIN" ]; then
        if [ "${LEGACY_V1_SAVED_NOW:-0}" = 1 ]; then LEGACY_V1_SAVED_NOW=0
        elif [ -n "${LEGACY_V1_SAVED:-}" ]; then run rm -rf "$(target "$LEGACY_V1_SAVED")"; fi
    fi
    say "$p: $v installed (previous version: $p.previous, back with --rollback)"
done

# Self-update helper (units and tools) from the same version
if [ "${PROGRAMS[0]}" = "$SERVER_BIN" ] && [ -z "$URL" ]; then setup_helper "$SCRIPT_DIR"; fi

# ---------------------------------------------------------------- Browser client and documentation
if [ "${PROGRAMS[0]}" = "$SERVER_BIN" ] && [ -z "$URL" ] && [ -d "$SOURCE/web" ]; then
    verify_list "$SOURCE" "$SOURCE/web.sha256"
    w=$(target "$SHARE_DIR")
    run rm -rf "$w/web.new"
    run cp -R "$SOURCE/web" "$w/web.new"
    run rm -rf "$w/web"
    run mv "$w/web.new" "$w/web"
    say "Browser client renewed ($SHARE_DIR/web)"
fi
for d in "$SOURCE/operations.md" "$SCRIPT_DIR/../docs/operations.md"; do
    [ -f "$d" ] && [ -d "$(target "$SHARE_DIR")" ] && { install_file "$d" "$(target "$SHARE_DIR/operations.md")" 0644; break; }
done
exit 0
