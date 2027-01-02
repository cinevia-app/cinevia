#!/bin/bash
# Installs the server and the converter as systemd services on Linux (Debian, Ubuntu,
# Raspberry Pi OS; any distribution with systemd >= 248). Description: docs/operations.md,
# for customers the chapter "Ten minutes on the Pi".
#
#   sudo ./install-server.sh                   everything with defaults; setup afterwards in the browser
#   sudo ./install-server.sh --source /srv/films [--source /mnt/raid/archive] [--port 8443]
#   sudo ./install-server.sh --converter --without-server --server https://pi:8443 [--key SPKI]
#   sudo ./install-server.sh --uninstall [--delete-data]
#   sudo ./install-server.sh --restore [--backup FOLDER]   new SD card, old disk: snapshot back
#   sudo ./install-server.sh --source /srv/films --port 8443 --data-from /tmp/data [--converter-token-from FILE]
#                                            move: the server ran by hand so far (start --data /tmp/data)
#
#   --dry-run        shows every step, changes nothing (also without root, also on macOS)
#   --root DIR       puts the files below DIR, without users, permissions and systemctl (dry run)
#   --from DIR       folder with the binaries (default: next to the script or ../dist)
#   --arch A         aarch64 or x86_64 (default: this machine)
#   --without-converter  only the server (otherwise also the converter, if its binary is there)
#   --without-disks  do not mount attached, unmounted disks below /srv/cinevia
#   --without-start  set up the services, but do not start them
#   --backup-to FOLDER  back up daily at 03:30 to this folder (instead of the newly mounted disk;
#                    only for a new configuration.json); the folder is created; outside /srv, /mnt,
#                    /media and /run/media the service gets write access through the drop-in backup.conf
#   --snapshots N    keep this many snapshots (default 7, 1 to 365; only for a new configuration.json)
#   --restore        before the start, restore the newest snapshot of the backup (accesses, pairings,
#                    progress, settings, sources, certificate); searched in --backup, in the
#                    backupFolder of the configuration and below /srv/cinevia/*/.cinevia-backup (also the
#                    folder names of older versions)
#
#   --data-from DIR  move a manual start to the services: takes from DIR (the previous --data folder)
#                    catalog, accesses (tokens, pairings, profiles), lookup, certificate, settings from the
#                    browser, images, recognized subtitles and the audit log to /var/lib/cinevia (file names
#                    of current and older versions). The old server must have stopped, DIR stays unchanged,
#                    the target must not have a catalog yet. Pass --source and --port as for the manual
#                    start (docs/operations.md "Moving a manual start")
#   --converter-token-from FILE  reuse the token of the previous converter (last line of the file)
#                    instead of creating a new one at the start
#
# When the script mounts a new disk and writes a new configuration.json, the server backs up daily at
# 03:30 to this disk (/srv/cinevia/<name>/.cinevia-backup): if the Pi's SD card fails, the backup is not
# on it (docs/operations.md "When the Pi is broken").
#
# Result: /usr/local/bin/cinevia-server, /usr/local/share/cinevia/{web,operations.md},
# /etc/cinevia/configuration.json (only if there is none yet), data in /var/lib/cinevia,
# system user cinevia, unit cinevia-server.service with hardening, logs in journald.
#
# An installation under older names (the former product name before server session 77; German file and unit names
# before 2.0.0) is moved over first: services, users (same UID), data and configuration
# (legacy-v1/migrate.sh). Accesses, pairings and the certificate stay.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=linux/common.sh
source "$SCRIPT_DIR/linux/common.sh"

FROM="" ARCH="" PORT="" SOURCES=() WITH_SERVER=1 WITH_CONVERTER=auto START=1 DISKS=1 LSBLK_FILE=""
SERVER_URL="" KEY="" MOUNTS=() UNINSTALL=0 DELETE_DATA=0 RESTORE=0 BACKUP="" BACKUP_TO="" SNAPSHOTS=""
DATA_FROM="" CONVERTER_TOKEN_FROM=""

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit "${1:-0}"; }
legacy_v1_arguments "$@"
set -- "${ARGUMENTS[@]+"${ARGUMENTS[@]}"}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --root) ROOT_DIR=${2:?}; shift ;;
        --from) FROM=${2:?}; shift ;;
        --arch) ARCH=${2:?}; shift ;;
        --source) SOURCES+=("${2:?}"); shift ;;
        --port) PORT=${2:?}; shift ;;
        --without-server) WITH_SERVER=0 ;;
        --converter) WITH_CONVERTER=1 ;;
        --without-converter) WITH_CONVERTER=0 ;;
        --without-disks) DISKS=0 ;;
        --lsblk-file) LSBLK_FILE=${2:?}; shift ;;   # tests: output of lsblk -P -b instead of the command
        --server) SERVER_URL=${2:?}; shift ;;
        --key) KEY=${2:?}; shift ;;
        --source-mount) MOUNTS+=("${2:?}"); shift ;;
        --without-start) START=0 ;;
        --uninstall) UNINSTALL=1 ;;
        --delete-data) DELETE_DATA=1 ;;
        --restore) RESTORE=1 ;;
        --backup) BACKUP=${2:?}; RESTORE=1; shift ;;
        --backup-to) BACKUP_TO=${2:?}; shift ;;
        --snapshots) SNAPSHOTS=${2:?}; shift ;;
        --data-from) DATA_FROM=${2:?}; shift ;;
        --converter-token-from) CONVERTER_TOKEN_FROM=${2:?}; shift ;;
        -h|--help) usage ;;
        *) echo "Unknown option: $1" >&2; usage 2 ;;
    esac
    shift
done
[ -n "$ROOT_DIR" ] && { mkdir -p "$ROOT_DIR"; ROOT_DIR=$(cd "$ROOT_DIR" && pwd); }
case "$BACKUP_TO" in ""|/*) ;; *) die "--backup-to needs an absolute path" ;; esac
case "$SNAPSHOTS" in ""|[1-9]|[1-9][0-9]|[1-2][0-9][0-9]|3[0-5][0-9]|36[0-5]) ;; *) die "--snapshots: 1 to 365" ;; esac
require_root
if [ -n "$ROOT_DIR" ] || [ "$DRY_RUN" = 1 ]; then START=0; fi
[ "$UNINSTALL" = 1 ] || migrate_old_installation

# ---------------------------------------------------------------- Uninstall
if [ "$UNINSTALL" = 1 ]; then
    say "== Uninstall"
    for u in $SERVER_BIN $CONVERTER_BIN; do
        if [ -f "$(target "$UNIT_DIR/$u.service")" ]; then
            run_system systemctl disable --now "$u.service" || true
            run rm -f "$(target "$UNIT_DIR/$u.service")" "$(target "$UNIT_DIR/$u.service.previous")"
            run rm -rf "$(target "$UNIT_DIR/$u.service.d")"
        fi
        run rm -f "$(target "$BIN_DIR/$u")" "$(target "$BIN_DIR/$u.previous")"
    done
    if [ -f "$(target "$UNIT_DIR/$HELPER.path")" ]; then
        run_system systemctl disable --now "$HELPER.path" || true
        run rm -f "$(target "$UNIT_DIR/$HELPER.path")" "$(target "$UNIT_DIR/$HELPER.service")"
    fi
    run_system systemctl daemon-reload
    run rm -rf "$(target "$SHARE_DIR")"
    if [ "$DELETE_DATA" = 1 ]; then
        run rm -rf "$(target "$CONF_DIR")" "$(target "$DATA_DIR")" "$(target "$CONVERTER_DATA")" "$(target "$DATA_DIR-before-2.0")"
        for n in $CONVERTER_USER $SERVICE_USER; do
            if [ -z "$ROOT_DIR" ] && id "$n" >/dev/null 2>&1; then run_system userdel "$n"; fi
        done
        say "Programs, configuration, catalog, tokens and users removed. The films and the"
        say "<file>.cinevia.json next to them stay."
    else
        say "Programs and units removed. Kept: $CONF_DIR, $DATA_DIR (catalog,"
        say "tokens, certificate) and the users $SERVICE_USER/$CONVERTER_USER; all gone with --delete-data."
    fi
    exit 0
fi

# ---------------------------------------------------------------- Moving a manual start: check before anything happens
# What belongs to a server's state (like the backup, Backup.swift), plus what is expensive to fetch again:
# images/ (posters and evidence from the lookup), subtitles/ (recognized subtitles, hours on the converter) and
# audit.jsonl. Not: running, server.lock, web/ (comes from the archive), backups/, configuration.json (paths
# of the manual start; kept for reference as configuration.manual-start.json below /etc/cinevia).
# Files of older versions are taken under their old names (LEGACY_V1_DATA_FILES); the server renames them at startup.
MOVE_FILES=(catalog.sqlite catalog.sqlite-wal access.sqlite access.sqlite-wal lookup.sqlite lookup.sqlite-wal
    settings.json sources.json audit.jsonl update/channel-trust.json tls images subtitles
    ${LEGACY_V1_DATA_FILES[@]+"${LEGACY_V1_DATA_FILES[@]}"})
# first_of DIR NAME...: the first NAME that exists in DIR
first_of() { local d=$1 n; shift; for n in "$@"; do [ -e "$d/$n" ] && { printf '%s' "$n"; return 0; }; done; return 1; }
if [ -n "$DATA_FROM" ]; then
    [ "$WITH_SERVER" = 1 ] || die "--data-from works only with the server (without --without-server)"
    [ "$RESTORE" = 0 ] || die "--data-from and --restore exclude each other (move or backup)"
    [ "${DATA_FROM:0:1}" = / ] || die "--data-from needs an absolute path: $DATA_FROM"
    [ -d "$DATA_FROM" ] || die "--data-from: $DATA_FROM is not a folder"
    DATA_FROM=$(cd "$DATA_FROM" && pwd)
    OLD_CATALOG=$(first_of "$DATA_FROM" catalog.sqlite ${LEGACY_V1_CATALOG:-}) \
        || die "--data-from: there is no catalog.sqlite in $DATA_FROM (the --data folder of the manual start?)"
    [ "$DATA_FROM" != "$(target "$DATA_DIR")" ] || die "--data-from: $DATA_FROM already is the data directory of the services"
    # If the old server is still running, the copy would come from the middle of writing and two servers would share port and accesses
    if RUNNING=$(first_of "$DATA_FROM" running ${LEGACY_V1_RUNNING_FILE:-}); then
        OLD_PID=$(sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' "$DATA_FROM/$RUNNING" | head -1)
        if [ -n "$OLD_PID" ] && ps -p "$OLD_PID" -o args= 2>/dev/null | grep -q ' start'; then
            die "The old server is still running (PID $OLD_PID, $DATA_FROM/$RUNNING): stop it first (kill $OLD_PID), then try again"
        fi
        warn "$DATA_FROM/$RUNNING is still there: the old server did not end cleanly; the move takes the state as it is"
    fi
    for n in "${MOVE_FILES[@]}"; do
        [ ! -e "$(target "$DATA_DIR")/$n" ] || die "Move only into an empty data directory: $DATA_DIR/$n already exists (nothing changed)"
    done
fi
if [ -n "$CONVERTER_TOKEN_FROM" ]; then
    [ -f "$CONVERTER_TOKEN_FROM" ] && [ -n "$(tail -n 1 "$CONVERTER_TOKEN_FROM" | tr -d '[:space:]')" ] \
        || die "--converter-token-from: $CONVERTER_TOKEN_FROM is missing or its last line is empty"
fi

# ---------------------------------------------------------------- Find and check the files
[ -n "$ARCH" ] || ARCH=$(architecture)
case "$ARCH" in aarch64|x86_64) ;; *) die "--arch: aarch64 or x86_64" ;; esac
if [ -z "$FROM" ]; then
    if [ -f "$SCRIPT_DIR/$SERVER_BIN-linux-$ARCH" ] || [ -f "$SCRIPT_DIR/$CONVERTER_BIN-linux-$ARCH" ]; then FROM=$SCRIPT_DIR
    else FROM=$SCRIPT_DIR/../dist; fi
fi
[ -d "$FROM" ] || die "folder with the binaries is missing: $FROM (scripts/build-linux.sh or --from)"
FROM=$(cd "$FROM" && pwd)
OPERATIONS_MD=""
for d in "$FROM/operations.md" "$SCRIPT_DIR/operations.md" "$SCRIPT_DIR/../docs/operations.md"; do
    [ -f "$d" ] && { OPERATIONS_MD=$d; break; }
done
UNITS=$SCRIPT_DIR/linux
say "== Files from $FROM ($ARCH)"
if [ "$WITH_CONVERTER" = auto ]; then
    WITH_CONVERTER=0
    [ -f "$FROM/$CONVERTER_BIN-linux-$ARCH" ] && [ "$WITH_SERVER" = 1 ] && WITH_CONVERTER=1
fi
[ "$WITH_SERVER" = 1 ] && verify_checksum "$FROM/$SERVER_BIN-linux-$ARCH"
[ "$WITH_CONVERTER" = 1 ] && verify_checksum "$FROM/$CONVERTER_BIN-linux-$ARCH"
WEB=0
if [ "$WITH_SERVER" = 1 ] && [ -d "$FROM/web" ]; then verify_list "$FROM" "$FROM/web.sha256"; WEB=1; fi
for q in "${SOURCES[@]+"${SOURCES[@]}"}"; do
    [ "${q:0:1}" = / ] || die "--source needs an absolute path: $q"
    [ -d "$q" ] || [ -n "$ROOT_DIR" ] || [ "$DRY_RUN" = 1 ] || die "source $q is not a folder"
done

# IDs that someone already has: /etc/passwd and /etc/group, plus running processes and the owners below /srv, /mnt,
# /opt and the Docker volumes. Containers without their own user namespace run with IDs that /etc/passwd does not
# know (GitLab on the Pi: redis 997, postgres 996); `useradd --system` gave exactly these to the service users,
# and GitLab's data on the host then belonged to the services (run 60, docs/operations.md "IDs of the service users").
# CINEVIA_ID_FOLDERS replaces the folder list (only for scripts/check-operations.sh).
used_ids() {
    {
        getent passwd 2>/dev/null | cut -d: -f3 || true
        getent group 2>/dev/null | cut -d: -f3 || true
        ps -e -o uid= -o gid= 2>/dev/null | tr -s ' ' '\n' || true
        local d
        if command -v timeout >/dev/null; then
            for d in ${CINEVIA_ID_FOLDERS:-/srv /mnt /opt /var/lib/docker/volumes}; do
                [ -d "$d" ] && { timeout 30 find "$d" -xdev -maxdepth 4 -printf '%U\n%G\n' 2>/dev/null || true; }
            done
        fi
    } | { grep -E '^[0-9]+$' || true; } | sort -un
}
free_id() { # highest free ID below 1000 that is neither user nor group nor process nor file
    local used k
    used=$(used_ids; printf '%s\n' $ASSIGNED)
    for ((k = 999; k > 100; k--)); do
        grep -qx "$k" <<<"$used" || { printf '%s' "$k"; return 0; }
    done
    return 1
}
ASSIGNED=""
foreign_processes() { # processes under the ID that run in no unit of the server (the converter's tesseract and curl do)
    { ps -e -o uid=,pid=,cgroup=,comm= 2>/dev/null || true; } \
        | awk -v u="$1" -v o="${LEGACY_V1_OLD_ID:-cinevia}" '$1 == u && $3 !~ /cinevia/ && index($3, o) == 0 { print $2 " " $4 }' | head -3
}

create_user() { # system user with its own group, without login
    local n=$1 home=$2 k foreign
    if [ -z "$ROOT_DIR" ] && id "$n" >/dev/null 2>&1; then
        say "User $n already exists"
        foreign=$(foreign_processes "$(id -u "$n")")
        [ -z "$foreign" ] || warn "Foreign processes also run under the ID $(id -u "$n") of $n ($(tr '\n' ',' <<<"$foreign" | sed 's/,$//')), for instance a container without its own user namespace: their files then belong to $n. docs/operations.md, section \"IDs of the service users\"."
        return
    fi
    k=$(free_id) || die "No free ID below 1000 for $n"
    ASSIGNED="$ASSIGNED $k"
    run_system groupadd --system --gid "$k" "$n"
    run_system useradd --system --uid "$k" --gid "$n" --home-dir "$home" --no-create-home \
        --shell /usr/sbin/nologin --comment "Media library server" "$n"
}

make_dir "$(target $BIN_DIR)" 0755
make_dir "$(target "$SHARE_DIR")" 0755
make_dir "$(target $UNIT_DIR)" 0755

# ---------------------------------------------------------------- Disks
# Attached disks that nobody has mounted (Raspberry Pi OS Lite mounts nothing) go to
# /srv/cinevia/<name> with a line in /etc/fstab (UUID, nofail: if the disk is missing, the
# machine starts anyway). The system disk, small partitions and swap are left out. Disks that the
# desktop mounts below /media/<user> are often not readable for the service: hint at the end.
DISK_PLACE=/srv/$ID
MOUNTED=() FOREIGN=()
disks() {
    if [ -n "$LSBLK_FILE" ]; then cat "$LSBLK_FILE"; return; fi
    command -v lsblk >/dev/null || return 0
    lsblk -P -b -o NAME,TYPE,FSTYPE,UUID,LABEL,MOUNTPOINT,PKNAME,SIZE 2>/dev/null || true
}
field() { # field NAME LINE: value from a line of lsblk -P
    local re="(^| )$1=\"([^\"]*)\""
    [[ $2 =~ $re ]] && printf '%s' "${BASH_REMATCH[2]}"
}
system_disk() {
    [ -n "$LSBLK_FILE" ] && { sed -n 's/.*MOUNTPOINT="\/" PKNAME="\([^"]*\)".*/\1/p' "$LSBLK_FILE" | head -1; return; }
    local src; src=$(findmnt -n -o SOURCE / 2>/dev/null || true)
    [ -n "$src" ] && lsblk -n -o PKNAME "$src" 2>/dev/null | head -1
}
# With --root only disks from --lsblk-file: the machine's real ones do not belong in a dry run
[ -n "$ROOT_DIR" ] && [ -z "$LSBLK_FILE" ] && DISKS=0
if [ "$WITH_SERVER" = 1 ] && [ "$DISKS" = 1 ]; then
    SYS=$(system_disk || true)
    while IFS= read -r z; do
        [ -n "$z" ] || continue
        type=$(field TYPE "$z"); fs=$(field FSTYPE "$z"); uuid=$(field UUID "$z"); name=$(field LABEL "$z")
        point=$(field MOUNTPOINT "$z"); parent=$(field PKNAME "$z"); size=$(field SIZE "$z")
        case "$type" in part|disk) ;; *) continue ;; esac
        case "$fs" in ext4|ext3|btrfs|xfs|exfat|vfat|ntfs) ;; *) continue ;; esac
        [ -n "$uuid" ] || continue
        [ -n "$SYS" ] && [ "$parent" = "$SYS" ] && continue
        [ "${size:-0}" -ge 8000000000 ] 2>/dev/null || continue
        case "$name" in bootfs|rootfs|boot|EFI|SYSTEM|RECOVERY) continue ;; esac
        if [ -n "$point" ]; then
            case "$point" in /media/*|/run/media/*) FOREIGN+=("$point") ;; esac
            continue
        fi
        grep -q "UUID=$uuid" "$(target /etc/fstab)" 2>/dev/null && continue
        short=$(printf '%s' "${name:-disk-${uuid:0:8}}" | tr -c 'A-Za-z0-9._-' '-' | sed 's/^-*//; s/-*$//')
        [ -n "$short" ] || short=disk-${uuid:0:8}
        place=$DISK_PLACE/$short
        opt="defaults,nofail,noatime,x-systemd.device-timeout=10s"
        case "$fs" in
            exfat|vfat|ntfs) opt+=",uid=$SERVICE_USER,gid=$SERVICE_USER,umask=0002" ;;
        esac
        [ "$fs" = ntfs ] && fs=ntfs3
        say "== Disk ${name:-$uuid} ($fs, $((size / 1000000000)) GB) to $place"
        make_dir "$(target "$place")" 0755
        if [ "$DRY_RUN" = 1 ]; then
            say "+ echo 'UUID=$uuid $place $fs $opt 0 0' >> /etc/fstab"
        else
            mkdir -p "$(dirname "$(target /etc/fstab)")"
            printf '# %s: %s\nUUID=%s %s %s %s 0 0\n' "$ID" "${name:-disk}" "$uuid" "$place" "$fs" "$opt" >> "$(target /etc/fstab)"
        fi
        MOUNTED+=("$place")
    done < <(disks)
    if [ ${#MOUNTED[@]} -gt 0 ]; then
        run_system systemctl daemon-reload
        for o in "${MOUNTED[@]}"; do run_system mount "$o" || warn "$o could not be mounted (journalctl -b, dmesg)"; done
    fi
fi

# ---------------------------------------------------------------- Server
# Port of the server: from the configuration if there is one; otherwise --port (in a dry run the new file is not
# written, so converter.env named 8443 instead of --port; server session 59)
config_port() {
    if [ -f "$(target "$CONF")" ]; then port_from "$(target "$CONF")"; else echo "${PORT:-8443}"; fi
}
if [ "$WITH_SERVER" = 1 ]; then
    say "== Server"
    create_user $SERVICE_USER $DATA_DIR
    install_file "$FROM/$SERVER_BIN-linux-$ARCH" "$(target $BIN_DIR/$SERVER_BIN)" 0755
    if [ "$WEB" = 1 ]; then
        run rm -rf "$(target "$SHARE_DIR/web.new")"
        run cp -R "$FROM/web" "$(target "$SHARE_DIR/web.new")"
        run rm -rf "$(target "$SHARE_DIR/web")"
        run mv "$(target "$SHARE_DIR/web.new")" "$(target "$SHARE_DIR/web")"
    fi
    [ -n "$OPERATIONS_MD" ] && install_file "$OPERATIONS_MD" "$(target "$SHARE_DIR/operations.md")" 0644
    make_dir "$(target "$CONF_DIR")" 0750 "root:$SERVICE_USER"
    make_dir "$(target "$DATA_DIR")" 0750 "$SERVICE_USER:$SERVICE_USER"

    if [ -f "$(target "$CONF")" ]; then
        say "$CONF stays as it is (--source/--port/--backup-to/--snapshots apply only to a new file)"
    else
        Q=""; for q in "${SOURCES[@]+"${SOURCES[@]}"}"; do Q+="${Q:+, }$(json_string "$q")"; done
        WEB_LINE=""; [ "$WEB" = 1 ] && WEB_LINE=$(printf ',\n  "webFolder": %s' "$(json_string "$SHARE_DIR/web")")
        # Backup to the disk just mounted, not to the SD card (that is the most likely to fail)
        BACKUP_LINE=""
        if [ -n "$BACKUP_TO" ]; then
            BACKUP_PLACE=$BACKUP_TO
        elif [ ${#MOUNTED[@]} -gt 0 ]; then
            BACKUP_PLACE=${MOUNTED[0]}/.$ID-backup
        fi
        if [ -n "${BACKUP_PLACE:-}" ]; then
            BACKUP_LINE=$(printf ',\n  "backupFolder": %s,\n  "backupDaily": "03:30"' "$(json_string "$BACKUP_PLACE")")
        fi
        [ -n "$SNAPSHOTS" ] && BACKUP_LINE+=$(printf ',\n  "backupKeep": %s' "$SNAPSHOTS")
        write_file "$(target "$CONF")" 0640 "root:$SERVICE_USER" <<JSON
{
  "sources": [$Q],
  "port": ${PORT:-8443}$WEB_LINE$BACKUP_LINE
}
JSON
        if [ -n "${BACKUP_PLACE:-}" ]; then
            # The service may not create anything in the root folder of the disk (root); exFAT and NTFS know no chown
            run mkdir -p "$(target "$BACKUP_PLACE")"
            run chmod 0700 "$(target "$BACKUP_PLACE")" || true
            run_system chown "$SERVICE_USER:$SERVICE_USER" "$(target "$BACKUP_PLACE")" 2>/dev/null || true
            say "Daily backup at 03:30 to $BACKUP_PLACE, ${SNAPSHOTS:-7} snapshots (change in the browser under Settings)"
        fi
    fi

    # Moving a manual start (--data-from): take over the state before the service starts for the first time
    if [ -n "$DATA_FROM" ]; then
        say "== Moving the data from $DATA_FROM"
        NEW=$(target "$DATA_DIR"); TAKEN=()
        for n in "${MOVE_FILES[@]}"; do
            [ -e "$DATA_FROM/$n" ] || continue
            if [ -L "$DATA_FROM/$n" ]; then warn "$n is a link and stays where it is"; continue; fi
            case "$n" in */*) run mkdir -p "$(dirname "$NEW/$n")" ;; esac
            run cp -pR "$DATA_FROM/$n" "$NEW/$n"
            TAKEN+=("$n")
        done
        # Certificate key and accesses only for the service
        if [ -d "$DATA_FROM/tls" ]; then run chmod 0700 "$NEW/tls"; fi
        run_system chown -R "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR"
        say "Taken over: ${TAKEN[*]}"
        if [ -d "$DATA_FROM/tls" ]; then
            say "The certificate moves along: paired devices and the converter recognize the server again (same key)."
        else
            warn "No tls/ in $DATA_FROM: the server creates a new certificate, devices with pinning must pair again"
        fi
        if OLD_CONF=$(first_of "$DATA_FROM" configuration.json ${LEGACY_V1_CONFIGURATION:-}); then
            install_file "$DATA_FROM/$OLD_CONF" "$(target "$CONF_DIR/configuration.manual-start.json")" 0640
            run_system chown "root:$SERVICE_USER" "$CONF_DIR/configuration.manual-start.json"
            say "The $OLD_CONF of the manual start is kept for reference as $CONF_DIR/configuration.manual-start.json;"
            say "  $CONF applies. Take own values from there by hand (not webFolder and paths below $DATA_FROM)."
        fi
        # The catalog knows its files under the path of the source: a source under a different path reads everything again
        for q in "${SOURCES[@]+"${SOURCES[@]}"}"; do
            grep -aqF -- "$q" "$DATA_FROM/$OLD_CATALOG" 2>/dev/null || grep -aqF -- "$q" "$DATA_FROM/$OLD_CATALOG-wal" 2>/dev/null \
                || warn "Source $q does not occur in the catalog taken over (a different path than in the manual start? Then the titles are created again)"
        done
        if [ ${#SOURCES[@]} -eq 0 ] && ! first_of "$DATA_FROM" sources.json ${LEGACY_V1_SOURCES:-} >/dev/null; then
            warn "No --source given: the sources of the manual start (start --source ...) must be in $CONF, otherwise the server does not find the catalog's files"
        fi
        say "$DATA_FROM stays unchanged; after checking (titles, pairings, progress) the folder can go."
    fi

    install_file "$UNITS/$SERVER_BIN.service" "$(target $UNIT_DIR/$SERVER_BIN.service)" 0644
    setup_watchdog "$SERVER_BIN"
    allow_backup_folder
    setup_helper "$SCRIPT_DIR"
    if [ ${#SOURCES[@]} -gt 0 ]; then
        # Write access only in the sources (for <file>.cinevia.json), "-": if one is missing, the service starts anyway
        make_dir "$(target $UNIT_DIR/$SERVER_BIN.service.d)" 0755
        {
            echo "# From install-server.sh: write access in the sources (sidecars). New source: add a line,"
            echo "# then systemctl daemon-reload && systemctl restart $SERVER_BIN"
            echo "[Service]"
            for q in "${SOURCES[@]}"; do echo "ReadWritePaths=\"-$q\""; done
        } | write_file "$(target $UNIT_DIR/$SERVER_BIN.service.d/sources.conf)" 0644
    fi
    P=$(config_port)
    if [ "$P" -lt 1024 ]; then
        warn "Port below 1024: set AmbientCapabilities=CAP_NET_BIND_SERVICE with systemctl edit $SERVER_BIN"
    fi
fi

# ---------------------------------------------------------------- Converter
if [ "$WITH_CONVERTER" = 1 ]; then
    say "== Converter"
    create_user $CONVERTER_USER $CONVERTER_DATA
    install_file "$FROM/$CONVERTER_BIN-linux-$ARCH" "$(target $BIN_DIR/$CONVERTER_BIN)" 0755
    command -v ffmpeg >/dev/null || [ -n "$ROOT_DIR" ] || warn "ffmpeg is missing (sudo apt update && sudo apt install -y ffmpeg); until then the converter waits, playing works anyway"
    command -v curl >/dev/null || [ -n "$ROOT_DIR" ] || warn "curl is missing (sudo apt update && sudo apt install -y curl); the converter downloads with it"
    [ "$WITH_SERVER" = 1 ] || [ -d "$(target "$CONF_DIR")" ] || make_dir "$(target "$CONF_DIR")" 0755
    make_dir "$(target "$CONVERTER_DATA")" 0750 "$CONVERTER_USER:$CONVERTER_USER"

    LOCAL=0
    if [ -z "$SERVER_URL" ]; then
        [ "$WITH_SERVER" = 1 ] || [ -x "$(target $BIN_DIR/$SERVER_BIN)" ] || die "--server URL is missing (no server on this machine)"
        P=$(config_port)
        SERVER_URL="$(scheme_from "$(target "$CONF")")://127.0.0.1:$P"; LOCAL=1
    fi
    if [ -f "$(target "$CONVERTER_ENV")" ]; then
        say "$CONVERTER_ENV stays as it is"
    else
        OPT=""
        [ -n "$KEY" ] && OPT="--key $KEY"
        [ -z "$KEY" ] && [ "$LOCAL" = 1 ] && OPT="--key @first-start@"
        for m in "${MOUNTS[@]+"${MOUNTS[@]}"}"; do OPT+="${OPT:+ }--source-mount $m"; done
        write_file "$(target "$CONVERTER_ENV")" 0600 root:root <<ENVFILE
# Converter: server address and further options of $CONVERTER_BIN serve.
# --key: key_fingerprint from GET /api/v2/server (pinning; without it the system CA applies).
SERVER=$SERVER_URL
OPTIONS=$OPT
ENVFILE
    fi
    # Reuse the token of the previous converter (move): same access, same jobs
    if [ -n "$CONVERTER_TOKEN_FROM" ]; then
        if [ -s "$(target "$CONVERTER_TOKEN")" ]; then
            say "$CONVERTER_TOKEN stays as it is"
        elif [ "$DRY_RUN" = 1 ]; then
            say "+ last line of $CONVERTER_TOKEN_FROM to $CONVERTER_TOKEN (mode 600)"
        else
            tail -n 1 "$CONVERTER_TOKEN_FROM" | tr -d '[:space:]' | { cat; echo; } | write_file "$(target "$CONVERTER_TOKEN")" 0600 root:root
            say "Converter token taken over from $CONVERTER_TOKEN_FROM ($CONVERTER_TOKEN)"
        fi
    fi
    install_file "$UNITS/$CONVERTER_BIN.service" "$(target $UNIT_DIR/$CONVERTER_BIN.service)" 0644
    if [ ${#MOUNTS[@]} -gt 0 ]; then
        make_dir "$(target $UNIT_DIR/$CONVERTER_BIN.service.d)" 0755
        {
            echo "# From install-server.sh: the converter writes results next to the originals (--source-mount)."
            echo "[Service]"
            for m in "${MOUNTS[@]}"; do echo "ReadWritePaths=\"-${m#*=}\""; done
        } | write_file "$(target $UNIT_DIR/$CONVERTER_BIN.service.d/mounts.conf)" 0644
    fi
    allow_converter_mounts
fi

finish() {
    [ "$WITH_SERVER" = 1 ] || return 0
    ADDRESS="$(scheme_from "$(target "$CONF")")://$(hostname).local:$(port_from "$(target "$CONF")")/web/"
    # Numeric address for devices without .local (older Windows, some Android phones); not under --root
    local ip=""
    [ -z "$ROOT_DIR" ] && ip=$(hostname -I 2>/dev/null | awk '{print $1}' || true)   # -I only on Linux
    cat <<TEXT

${1:-Done.} Now open in the browser of a computer or phone on the same network:

    $ADDRESS
${ip:+
If the browser does not find this name, the same page with the numeric address:

    $(scheme_from "$(target "$CONF")")://$ip:$(port_from "$(target "$CONF")")/web/
}
The first time, the browser warns about the certificate (the server created it itself):
choose "Advanced" and "Proceed to ...". There you create your access, choose the folders with
your films and pair TVs and phones. More: $SHARE_DIR/operations.md
TEXT
    [ -n "$DATA_FROM" ] && say "After the move, accesses, pairings and titles of the manual start keep applying; the setup in the browser is not needed."
    [ ${#MOUNTED[@]} -gt 0 ] && say "Mounted (stays after a restart): ${MOUNTED[*]}"
    for f in "${FOREIGN[@]+"${FOREIGN[@]}"}"; do
        say "Note: $f is mounted by the desktop; the service often may not read there. Unplug the disk and"
        say "  start the script again, or mount it below /srv (operations.md, disks)."
    done
    command -v ffmpeg >/dev/null || [ -n "$ROOT_DIR" ] || [ "$WITH_CONVERTER" = 0 ] || \
        say "For converting (audio for the TV, DVDs): sudo apt update && sudo apt install -y ffmpeg"
}

# ---------------------------------------------------------------- Restore
# Newest snapshot (backup-<time>/, the server's name; older servers used LEGACY_V1_SNAPSHOT_PREFIX) from
# --backup, the backupFolder of the configuration or a
# mounted disk; the names sort by time. Backup folders of older versions are found as well.
# Time part of a snapshot folder (backup-2026-11-10T033000Z -> 2026-11-10T033000Z), whatever its prefix.
snapshot_time() { local n; n=$(basename "$1"); printf '%s\n' "${n#*-}"; }
# Newest snapshot from a list of folders on stdin (by time, not by name: the prefix changed in 2.0).
snapshot_newest() { local l best=""; while IFS= read -r l; do
    if [ -z "$best" ] || [[ "$(snapshot_time "$l")" > "$(snapshot_time "$best")" ]]; then best=$l; fi; done
    [ -n "$best" ] && printf '%s\n' "$best"; }

find_backup() {
    local candidates=() k s best="" b=${LEGACY_V1_BACKUP_DIR:-backup} f=${LEGACY_V1_OLD_ID:-$ID}
    if [ -n "$BACKUP" ]; then
        candidates+=("$BACKUP")
    else
        k=$(config_value "$(target "$CONF")" "backupFolder|${LEGACY_V1_BACKUP_KEY:-backupFolder}")
        [ -n "$k" ] && candidates+=("$(target "$k")")
        for k in "$(target "$DISK_PLACE")"/*/."$ID"-backup "$(target "$DISK_PLACE")"/*/."$ID-$b" \
                 "$(target "/srv/$f")"/*/."$f-$b" "$(target "/srv/$f")"/*/."$ID-$b"; do [ -d "$k" ] && candidates+=("$k"); done
    fi
    for k in "${candidates[@]+"${candidates[@]}"}"; do
        if [ -f "$k/snapshot.json" ] || [ -f "$k/${LEGACY_V1_SNAPSHOT:-snapshot.json}" ]; then s=$k
        else s=$(find "$k" -mindepth 1 -maxdepth 1 -type d \( -name 'backup-*' -o -name "${LEGACY_V1_SNAPSHOT_PREFIX:-backup-}*" \) \
                 ! -name '*.part' ! -name "*.${LEGACY_V1_PART:-part}" 2>/dev/null | snapshot_newest); fi
        [ -n "$s" ] || continue
        if [ -z "$best" ] || [[ "$(snapshot_time "$s")" > "$(snapshot_time "$best")" ]]; then best=$s; fi
    done
    [ -n "$best" ] && printf '%s\n' "$best"
}

if [ "$WITH_SERVER" = 1 ]; then
    SNAPSHOT=$(find_backup || true)
    if [ "$RESTORE" = 1 ]; then
        [ -n "$SNAPSHOT" ] || die "No backup found${BACKUP:+ in $BACKUP} (disk attached? --backup FOLDER)"
        say "== Restoring from $SNAPSHOT"
        if [ -z "$ROOT_DIR" ] && [ "$DRY_RUN" = 0 ] && systemctl is-active --quiet "$SERVER_BIN"; then run systemctl stop "$SERVER_BIN"; fi
        # The configuration stays the new one (paths of this Pi); the old one is in the snapshot for reference
        if [ -n "$ROOT_DIR" ]; then
            run "$(target $BIN_DIR/$SERVER_BIN)" restore --data "$(target $DATA_DIR)" --backup "$SNAPSHOT" --without-configuration
        else
            run runuser -u "$SERVICE_USER" -- "$BIN_DIR/$SERVER_BIN" restore --data "$DATA_DIR" --backup "$SNAPSHOT" --without-configuration
        fi
    elif [ -n "$SNAPSHOT" ] && ! first_of "$(target $DATA_DIR)" catalog.sqlite ${LEGACY_V1_CATALOG:-} >/dev/null; then
        say "There is a backup on the disk ($SNAPSHOT). To get it back (accesses, pairings, progress):"
        say "  sudo ./install-server.sh --restore"
    fi
fi

# ---------------------------------------------------------------- systemd
run_system systemctl daemon-reload
if [ "$START" = 0 ]; then
    say "Not started. Start: systemctl enable --now $SERVER_BIN (converter: docs/operations.md)"
    finish "After the start:"
    exit 0
fi

if [ "$WITH_SERVER" = 1 ]; then
    run systemctl enable "$SERVER_BIN.service"
    run systemctl restart "$SERVER_BIN.service"
    SPKI=""
    for _ in $(seq 1 30); do
        SPKI=$(journalctl -u "$SERVER_BIN" -n 200 --no-pager -o cat 2>/dev/null | sed -n 's/^Key ID (SPKI SHA-256): //p' | tail -1)
        [ -n "$SPKI" ] && break
        if journalctl -u "$SERVER_BIN" -n 50 --no-pager -o cat 2>/dev/null | grep -q " running: "; then break; fi
        sleep 1
    done
    systemctl is-active --quiet "$SERVER_BIN" || die "The server is not running: journalctl -u $SERVER_BIN -n 50"
    say "The server is running (journalctl -u $SERVER_BIN -f)."
    [ -n "$SPKI" ] && say "Key ID for pinning: $SPKI"
fi

if [ "$WITH_CONVERTER" = 1 ]; then
    if grep -q '@first-start@' "$CONVERTER_ENV"; then
        if [ -n "${SPKI:-}" ]; then sed -i "s|@first-start@|$SPKI|" "$CONVERTER_ENV"
        else sed -i 's| *--key @first-start@||' "$CONVERTER_ENV"; warn "Key unknown, converter without pinning (add it in $CONVERTER_ENV)"; fi
    fi
    if [ ! -s "$CONVERTER_TOKEN" ] && [ "${LOCAL:-0}" = 1 ]; then
        ( umask 077
          runuser -u "$SERVICE_USER" -- "$BIN_DIR/$SERVER_BIN" token create --data "$DATA_DIR" \
              --name "Converter $(hostname)" --permissions read,play,convert | sed -n 2p > "$CONVERTER_TOKEN" )
        say "Token for the converter created ($CONVERTER_TOKEN)"
    fi
    if [ -s "$CONVERTER_TOKEN" ]; then
        run systemctl enable "$CONVERTER_BIN.service"
        run systemctl restart "$CONVERTER_BIN.service"
        say "The converter is running (journalctl -u $CONVERTER_BIN -f)."
    else
        say "Converter set up, but not started: create a token with read,play,convert on the server,"
        say "put it into $CONVERTER_TOKEN (chmod 600), then systemctl enable --now $CONVERTER_BIN"
    fi
fi

finish
exit 0
