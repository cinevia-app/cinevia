# Shared parts of install-server.sh and update.sh (loaded with `source`).
# shellcheck shell=bash disable=SC2034
#
# Two dry runs, both without root and also on macOS:
#   --dry-run      shows every step, changes nothing
#   --root DIR     writes all files below DIR (DIR/usr/local/bin/...), skips users, permissions and
#                  systemctl; scripts/check-operations.sh checks the result this way

ID=cinevia
SERVER_BIN=$ID-server
CONVERTER_BIN=$ID-converter
SERVICE_USER=$ID
CONVERTER_USER=$ID-converter

BIN_DIR=/usr/local/bin
SHARE_DIR=/usr/local/share/$ID
CONF_DIR=/etc/$ID
DATA_DIR=/var/lib/$ID
CONVERTER_DATA=/var/lib/$ID-converter
UNIT_DIR=/etc/systemd/system
CONF=$CONF_DIR/configuration.json
CONVERTER_ENV=$CONF_DIR/converter.env
CONVERTER_TOKEN=$CONF_DIR/converter.token

DRY_RUN=0
ROOT_DIR=""

say() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Old option names (before 2.0.0) as hidden aliases; legacy_v1_arguments rewrites "$@" into ARGUMENTS
legacy_v1_option() { printf '%s' "$1"; }
legacy_v1_value() { printf '%s' "$1"; }
COMMON_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for f in "$COMMON_DIR/../legacy-v1/options.sh" "$COMMON_DIR/../legacy-v1/migrate.sh"; do
    # shellcheck source=/dev/null
    [ -f "$f" ] && source "$f"
done
legacy_v1_arguments() {
    ARGUMENTS=()
    local a
    for a in "$@"; do ARGUMENTS+=("$(legacy_v1_option "$a")"); done
}

# Path on the target (below --root DIR if given)
target() { printf '%s%s' "$ROOT_DIR" "$1"; }

# Run a command or (--dry-run) only show it
run() {
    if [ "$DRY_RUN" = 1 ]; then printf '+ %s\n' "$*"; return 0; fi
    "$@"
}

# Command on the system (users, permissions, systemd): skipped with --root
run_system() {
    if [ -n "$ROOT_DIR" ]; then printf '  (skipped with --root: %s)\n' "$*"; return 0; fi
    run "$@"
}

# Write stdin to a file: write_file TARGET MODE [OWNER:GROUP]
write_file() {
    local dest=$1 mode=$2 owner=${3:-}
    if [ "$DRY_RUN" = 1 ]; then
        printf '+ write %s (mode %s%s):\n' "$dest" "$mode" "${owner:+, $owner}"
        sed 's/^/|   /'
        return 0
    fi
    local tmp
    tmp=$(mktemp "$(dirname "$dest")/.new.XXXXXX")
    cat > "$tmp"
    chmod "$mode" "$tmp"
    [ -n "$owner" ] && [ -z "$ROOT_DIR" ] && chown "$owner" "$tmp"
    mv -f "$tmp" "$dest"
}

# install -m MODE SOURCE TARGET (atomic via a copy next to it)
install_file() {
    local src=$1 dest=$2 mode=$3
    if [ "$DRY_RUN" = 1 ]; then printf '+ install -m %s %s %s\n' "$mode" "$src" "$dest"; return 0; fi
    cp "$src" "$dest.new"
    chmod "$mode" "$dest.new"
    mv -f "$dest.new" "$dest"
}

make_dir() { # make_dir PATH MODE [OWNER:GROUP]
    run mkdir -p "$1"
    run chmod "$2" "$1"
    [ -n "${3:-}" ] && run_system chown "$3" "$1"
    return 0
}

architecture() {
    case "$(uname -m)" in
        aarch64|arm64) echo aarch64 ;;
        x86_64|amd64) echo x86_64 ;;
        *) die "architecture $(uname -m) is not supported (only aarch64 and x86_64)" ;;
    esac
}

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# verify_checksum FILE [EXPECTED]: against EXPECTED or FILE.sha256 (format of sha256sum/shasum)
verify_checksum() {
    local file=$1 expected=${2:-}
    [ -f "$file" ] || die "$file is missing"
    if [ -z "$expected" ]; then
        [ -f "$file.sha256" ] || die "$file.sha256 is missing (or pass --sha256)"
        expected=$(cut -d' ' -f1 < "$file.sha256")
    fi
    local actual
    actual=$(sha256 "$file")
    [ "$actual" = "$expected" ] || die "checksum of $file is wrong: $actual instead of $expected"
    say "Checksum ok: $(basename "$file") $actual"
}

# Check a folder against a list (web.sha256: "hash  web/path")
verify_list() {
    local base=$1 list=$2 line expected path
    [ -f "$list" ] || die "$list is missing"
    while IFS= read -r line; do
        expected=${line%% *}; path=${line#*  }
        [ "$(sha256 "$base/$path")" = "$expected" ] || die "checksum wrong: $path"
    done < "$list"
    say "Checksums ok: $(wc -l < "$list" | tr -d ' ') files from $(basename "$list")"
}

require_root() {
    [ "$DRY_RUN" = 1 ] && return 0
    [ -n "$ROOT_DIR" ] && return 0
    [ "$(id -u)" = 0 ] || die "please run with sudo (or --dry-run / --root DIR for a dry run)"
    [ "$(uname -s)" = Linux ] || die "Linux only (dry run: --dry-run)"
    command -v systemctl >/dev/null || die "systemctl is missing; without systemd see docs/operations.md (Docker)"
}

# Port from configuration.json (without jq: first line with "port")
port_from() {
    local p=""
    [ -f "$1" ] && p=$(sed -n 's/.*"port"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$1" | head -1)
    echo "${p:-8443}"
}

scheme_from() {
    if [ -f "$1" ] && grep -q '"tls"[[:space:]]*:[[:space:]]*false' "$1"; then echo http; else echo https; fi
}

# A key's string value from configuration.json (first match; KEY may be an alternative such as "a|b")
config_value() {
    sed -nE "s/.*\"($2)\"[[:space:]]*:[[:space:]]*\"([^\"]*)\".*/\\2/p" "$1" 2>/dev/null | head -1 || true
}

# JSON string (quotes and backslash escaped)
json_string() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }

# Watchdog only for a server binary that reports to systemd (sd_notify, since server session 31):
# an older one would never come up with Type=notify. Hence a separate drop-in that install-server.sh and
# update.sh (also with --rollback) write or remove to match the installed binary. Then daemon-reload.
setup_watchdog() {
    local p=$1 bin d
    [ "$p" = "$SERVER_BIN" ] || return 0
    [ -f "$(target "$UNIT_DIR/$p.service")" ] || [ "$DRY_RUN" = 1 ] || return 0
    bin=$(target "$BIN_DIR/$p") d=$UNIT_DIR/$p.service.d
    # Text from Systemd.ready (SelfProtection.swift); short strings are not readable in the binary
    if [ -f "$bin" ] && { grep -aq 'reports to the watchdog (sd_notify)' "$bin" || grep -aq 'meldet sich beim Watchdog (sd_notify)' "$bin"; }; then   # language-check: german-data (older binaries)
        make_dir "$(target "$d")" 0755
        printf '%s\n' "# From install-server.sh/update.sh: the binary reports to systemd (sd_notify);" \
            "# if it hangs, systemd restarts it after WatchdogSec (docs/operations.md, self-protection)." \
            "[Service]" "Type=notify" "NotifyAccess=main" "WatchdogSec=60" "TimeoutStartSec=300" \
            | write_file "$(target "$d/watchdog.conf")" 0644
    else
        run rm -f "$(target "$d/watchdog.conf")"
    fi
}

# Write access to the backup folder (server session 59): the unit allows writing only below /srv, /mnt, /media,
# /run/media and in the data directory (ProtectSystem=strict). If backupFolder from configuration.json is elsewhere
# (for instance /data/backup or below /home), this function writes the drop-in backup.conf with ReadWritePaths,
# otherwise it removes an old one. Then daemon-reload. The folder must exist when the service starts, otherwise
# it stays read-only for the service (install-server.sh --backup-to creates it).
allow_backup_folder() {
    local conf d o
    conf=$(target "$CONF") d=$UNIT_DIR/$SERVER_BIN.service.d
    [ -f "$(target "$UNIT_DIR/$SERVER_BIN.service")" ] || [ "$DRY_RUN" = 1 ] || return 0
    o=$(config_value "$conf" "backupFolder|${LEGACY_V1_BACKUP_KEY:-backupFolder}")
    case "$o" in
        ""|/srv/*|/mnt/*|/media/*|/run/media/*|"$DATA_DIR"|"$DATA_DIR"/*)
            if [ -f "$(target "$d/backup.conf")" ]; then run rm -f "$(target "$d/backup.conf")"; fi
            return 0 ;;
        /*) ;;
        *) warn "backupFolder $o is not an absolute path"; return 0 ;;
    esac
    make_dir "$(target "$d")" 0755
    printf '%s\n' "# From install-server.sh/update.sh: write access to the backup folder (backupFolder in" \
        "# configuration.json); it is not below the places of the unit. docs/operations.md, backup." \
        "[Service]" "ReadWritePaths=\"-$o\"" \
        | write_file "$(target "$d/backup.conf")" 0644
    say "Backup to $o: write access in the drop-in backup.conf"
}

# Self-update helper (cinevia-update.path/.service): units and a root-owned copy of update.sh with
# linux/common.sh and legacy-v1/ below $SHARE_DIR/tools. Source: folder with update.sh and linux/.
# Without the units in the folder nothing happens.
HELPER=$ID-update
setup_helper() {
    local src=$1 t=$SHARE_DIR/tools f
    [ -f "$src/linux/$HELPER.path" ] && [ -f "$src/linux/$HELPER.service" ] && [ -f "$src/update.sh" ] || return 0
    make_dir "$(target "$t")" 0755
    make_dir "$(target "$t/linux")" 0755
    install_file "$src/update.sh" "$(target "$t/update.sh")" 0755
    install_file "$src/linux/common.sh" "$(target "$t/linux/common.sh")" 0644
    if [ -d "$src/legacy-v1" ]; then
        make_dir "$(target "$t/legacy-v1")" 0755
        for f in "$src"/legacy-v1/*.sh; do install_file "$f" "$(target "$t/legacy-v1/$(basename "$f")")" 0644; done
    fi
    install_file "$src/linux/$HELPER.path" "$(target "$UNIT_DIR/$HELPER.path")" 0644
    install_file "$src/linux/$HELPER.service" "$(target "$UNIT_DIR/$HELPER.service")" 0644
    run_system systemctl daemon-reload
    run_system systemctl enable --now "$HELPER.path"
    say "Self-update: $HELPER.path set up"
}

# Installations under older names: legacy-v1/migrate.sh (the former product name before server session 77, German file and unit
# names before 2.0.0). Without that file nothing to do.
migrate_old_installation() {
    if declare -F legacy_v1_migrate >/dev/null; then legacy_v1_migrate "$@"; fi
}

# Write access of the converter to its source mounts. An existing converter.env stays as it is on every later run, so the
# paths come from there: without the drop-in (lost in a move, set up by hand) systemd's ProtectSystem=strict makes
# the mounts read-only. An existing mounts.conf stays.
allow_converter_mounts() {
    local env dropin m mounts=()
    env=$(target "$CONVERTER_ENV")
    dropin=$(target "$UNIT_DIR/$CONVERTER_BIN.service.d/mounts.conf")
    [ -f "$env" ] && [ ! -e "$dropin" ] || return 0
    while IFS= read -r m; do
        [ -n "$m" ] && mounts+=("$m")
    done < <(sed -n 's/^OPTIONS=//p' "$env" | tr ' ' '\n' | awk '/^--source-mount=/ { sub(/^--source-mount=/, ""); print; next } p { print; p = 0; next } /^--source-mount$/ { p = 1 }')
    [ ${#mounts[@]} -gt 0 ] || return 0
    make_dir "$(dirname "$dropin")" 0755
    {
        echo "# From install-server.sh/update.sh: the converter writes results next to the originals (--source-mount in $CONVERTER_ENV)."
        echo "[Service]"
        for m in "${mounts[@]}"; do case "$m" in qu-*=*) m=${m#*=} ;; esac; echo "ReadWritePaths=\"-$m\""; done
    } | write_file "$dropin" 0644
    say "Write access of the converter to its source mounts: $(basename "$dropin")"
}
