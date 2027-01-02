#!/bin/bash
# Install Cinevia: one way for Raspberry Pi OS, Debian and Ubuntu (arm64/aarch64 and amd64/x86_64).
# Guide: docs/installation.md (English), docs/installation.de.md (German).
#
#   curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash
#   sudo ./install.sh                           from an unpacked archive or the source tree (dist/)
#   sudo ./install.sh --source /srv/films       without asking for the folder
#
#   --source DIR       folder with films (repeatable); otherwise asked, empty = later in the browser
#   --archive FILE     cinevia-<version>-linux-<arch>.tar.gz instead of downloading (SHA256SUMS next to it, or --sha256)
#   --sha256 HEX       expected checksum of --archive
#   --from DIR         unpacked archive or folder with the binaries (like dist/ after scripts/build-linux.sh)
#   --url ADDRESS      place of the release (default: newest on GitHub; also file:// for tests)
#   --non-interactive  no questions (also without a terminal, for instance through Ansible)
#   --pairing-wait SECONDS  wait this long for the first device and show its pairing code (default 300 with a
#                      terminal, otherwise 0)
#   --dry-run          only show what would happen (also without root and on macOS)
#   further options go to install-server.sh (for instance --port, --without-converter, --without-disks, --uninstall)
#
# What happens: check the system (Linux with systemd, architecture, space, tools), fetch the archive and check it
# against SHA256SUMS, ask for the folder with the films, then install-server.sh from the archive: system user cinevia,
# service cinevia-server (and cinevia-converter with ffmpeg), configuration in /etc/cinevia, data in /var/lib/cinevia.
# An installation under older names moves over on the way; accesses and pairings stay.
# At the end: address of the setup in the browser and, as soon as a device checks in, its pairing code.
# Started with sh (sudo sh install.sh): restart under bash; through a pipe (curl ... | sudo sh) that is not possible.
if [ -z "${BASH_VERSION:-}" ]; then
    if [ -f "$0" ] && command -v bash >/dev/null 2>&1; then exec bash "$0" "$@"; fi
    echo "Error: install.sh needs bash: curl -fsSL <address>/install.sh | sudo bash" >&2; exit 1
fi
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)
# Old option names (before 2.0.0) as hidden aliases: scripts/legacy-v1/options.sh, which build-linux.sh copies in
# place of the next line in the published install.sh (it also runs on its own, curl ... | sudo bash)
legacy_v1_option() { printf '%s' "$1"; }
# @legacy-v1-options@
for f in "$HERE/scripts/legacy-v1/options.sh" "$HERE/legacy-v1/options.sh"; do
    # shellcheck source=/dev/null
    [ -f "$f" ] && { source "$f"; break; }
done
ARGUMENTS=()
for a in "$@"; do ARGUMENTS+=("$(legacy_v1_option "$a")"); done
set -- "${ARGUMENTS[@]+"${ARGUMENTS[@]}"}"

URL=${CINEVIA_URL:-https://github.com/cinevia-app/cinevia/releases/latest/download}
SOURCES=() FORWARD=() ARCHIVE="" FROM="" SHA="" ASK=auto PAIRING_WAIT="" DRY_RUN=0 UNINSTALL=0
while [ $# -gt 0 ]; do
    case "$1" in
        --source) SOURCES+=("${2:?}"); shift ;;
        --archive) ARCHIVE=${2:?}; shift ;;
        --from) FROM=${2:?}; shift ;;
        --sha256) SHA=${2:?}; shift ;;
        --url) URL=${2%/}; shift ;;
        --non-interactive) ASK=0 ;;
        --pairing-wait) PAIRING_WAIT=${2:?}; shift ;;
        --dry-run) DRY_RUN=1; FORWARD+=("$1") ;;
        --uninstall) UNINSTALL=1; FORWARD+=("$1") ;;
        -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        *) FORWARD+=("$1") ;;
    esac
    shift
done

say() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Questions through the terminal, also when the script comes through a pipe (curl | sudo bash: stdin is the pipe)
TTY=""
if [ "$ASK" != 0 ] && [ -r /dev/tty ] && [ -w /dev/tty ] && { : < /dev/tty; } 2>/dev/null; then TTY=/dev/tty; fi
[ "$ASK" = auto ] && { [ -n "$TTY" ] && ASK=1 || ASK=0; }
ask() { local answer=""; printf '%s' "$1" > "$TTY"; IFS= read -r answer < "$TTY" || true; printf '%s' "$answer"; }
[ -n "$PAIRING_WAIT" ] || { [ "$ASK" = 1 ] && PAIRING_WAIT=300 || PAIRING_WAIT=0; }

# ---------------------------------------------------------------- System
say "== Cinevia: checking the system"
SYSTEM=$(uname -s)
case "$(uname -m)" in
    aarch64|arm64) ARCH=aarch64 ;;
    x86_64|amd64) ARCH=x86_64 ;;
    *) die "architecture $(uname -m) is not supported (only arm64 and amd64; a Raspberry Pi needs a 64-bit system)" ;;
esac
if [ "$SYSTEM" = Linux ]; then
    NAME="Linux"
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        NAME=$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-$ID}")
        KIND=$(. /etc/os-release && printf '%s %s' "${ID:-}" "${ID_LIKE:-}")
        case " $KIND " in *" debian "*|*" ubuntu "*|*" raspbian "*) ;;
            *) warn "$NAME is not Debian, Ubuntu or Raspberry Pi OS; it usually works anyway (systemd needed)" ;;
        esac
    fi
    say "System: $NAME, $ARCH"
    if [ "$DRY_RUN" = 0 ]; then
        [ "$(id -u)" = 0 ] || die "please run with sudo (dry run without root: --dry-run)"
        command -v systemctl >/dev/null && [ -d /run/systemd/system ] || die "systemd is not running; without systemd: Docker (docs/installation.md)"
        SD=$(systemctl --version 2>/dev/null | awk 'NR == 1 { print $2 }')
        [ "${SD:-0}" -ge 248 ] 2>/dev/null || warn "systemd ${SD:-?} is old (tested from 248); the unit's hardening may be missing"
        for o in /usr/local /var/lib; do
            free=$(df -Pm "$o" 2>/dev/null | awk 'NR == 2 { print $4 }')
            [ "${free:-0}" -ge 200 ] || die "only ${free:-?} MB free in $o (at least 200 MB)"
        done
    fi
elif [ "$DRY_RUN" = 1 ]; then
    say "System: $SYSTEM, $ARCH (dry run; installing works only on Linux)"
else
    die "Cinevia as a service runs on Linux; on $SYSTEM: Docker (docs/installation.md) or a dry run with --dry-run"
fi
for w in tar sha256sum; do
    command -v "$w" >/dev/null || [ "$w" = sha256sum ] || die "$w is missing (sudo apt update && sudo apt install -y $w)"
done
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

# ---------------------------------------------------------------- Archive
WORK=""
cleanup() { [ -n "$WORK" ] && rm -rf "$WORK"; return 0; }
trap cleanup EXIT
BUNDLE=""
if [ -n "$FROM" ]; then
    [ -d "$FROM" ] || die "--from: $FROM is not a folder"
    FROM=$(cd "$FROM" && pwd)
    if [ -f "$FROM/install-server.sh" ]; then BUNDLE=$FROM
    elif [ -f "$HERE/scripts/install-server.sh" ]; then BUNDLE=$HERE/scripts; FORWARD+=(--from "$FROM")
    elif [ -f "$HERE/install-server.sh" ]; then BUNDLE=$HERE; FORWARD+=(--from "$FROM")
    else die "--from: install-server.sh not found"; fi
elif [ -z "$ARCHIVE" ] && [ -f "$HERE/install-server.sh" ] && [ -f "$HERE/cinevia-server-linux-$ARCH" ]; then
    BUNDLE=$HERE                                   # unpacked archive
elif [ -z "$ARCHIVE" ] && [ -f "$HERE/scripts/install-server.sh" ] && [ -f "$HERE/dist/cinevia-server-linux-$ARCH" ]; then
    BUNDLE=$HERE/scripts; FORWARD+=(--from "$HERE/dist")   # source tree with a built dist/
fi
if [ -z "$BUNDLE" ] && [ "$UNINSTALL" = 0 ]; then
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/cinevia-install.XXXXXX")
    if [ -z "$ARCHIVE" ]; then
        command -v curl >/dev/null || die "curl is missing (sudo apt update && sudo apt install -y curl)"
        say "== Downloading from $URL"
        curl -fsSL -o "$WORK/SHA256SUMS" "$URL/SHA256SUMS" || die "$URL/SHA256SUMS is not reachable"
        ARCHIVE_NAME=$(awk -v a="$ARCH" '$2 ~ "^cinevia-[0-9][^ ]*-linux-" a "\\.tar\\.gz$" { print $2 }' "$WORK/SHA256SUMS" | tail -1)
        [ -n "$ARCHIVE_NAME" ] || die "no archive for $ARCH in $URL/SHA256SUMS"
        SHA=$(awk -v n="$ARCHIVE_NAME" '$2 == n { print $1 }' "$WORK/SHA256SUMS")
        curl -fsSL -o "$WORK/$ARCHIVE_NAME" "$URL/$ARCHIVE_NAME" || die "$URL/$ARCHIVE_NAME is not reachable"
        ARCHIVE=$WORK/$ARCHIVE_NAME
    else
        [ -f "$ARCHIVE" ] || die "$ARCHIVE is missing"
        if [ -z "$SHA" ] && [ -f "$(dirname "$ARCHIVE")/SHA256SUMS" ]; then
            SHA=$(awk -v n="$(basename "$ARCHIVE")" '$2 == n { print $1 }' "$(dirname "$ARCHIVE")/SHA256SUMS")
        fi
        [ -n "$SHA" ] || die "no checksum for $ARCHIVE (SHA256SUMS next to it or --sha256)"
    fi
    ACTUAL=$(sha "$ARCHIVE")
    [ "$ACTUAL" = "$SHA" ] || die "checksum of $(basename "$ARCHIVE") is wrong: $ACTUAL instead of $SHA"
    say "Checksum ok: $(basename "$ARCHIVE")"
    tar -xzf "$ARCHIVE" -C "$WORK"
    BUNDLE=$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name 'cinevia-*-linux-*' | head -1)
    [ -n "$BUNDLE" ] && [ -f "$BUNDLE/install-server.sh" ] || die "archive without install-server.sh"
elif [ -z "$BUNDLE" ]; then
    die "to uninstall, run install.sh from the unpacked archive (or: sudo apt remove cinevia)"
fi

# ---------------------------------------------------------------- Folder with the films
suggestions() { # mounted disks with space, without the system
    df -P -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null \
        | awk 'NR > 1 && $2 > 8000000 && $6 != "/" && $6 !~ "^/(boot|run|sys|proc|dev|snap|var/lib/docker)" { print $6 }' \
        | head -8 || true
}
if [ "$UNINSTALL" = 0 ] && [ ${#SOURCES[@]} -eq 0 ] && [ "$ASK" = 1 ]; then
    say ""
    say "Where are your films? A folder on this machine or on a mounted disk."
    v=$(suggestions); [ -n "$v" ] && { say "Mounted:"; printf '    %s\n' $v; }
    say "(Leave empty: the script mounts attached disks below /srv/cinevia, you choose the folders in the browser.)"
    while :; do
        q=$(ask "Folder: ")
        [ -n "$q" ] || break
        if [ "${q:0:1}" = / ] && [ -d "$q" ]; then SOURCES+=("$q"); say "Noted: $q"; break; fi
        say "$q is not a folder (absolute path, for instance /srv/films)"
    done
fi

# ---------------------------------------------------------------- install-server.sh
ARGS=()
for q in "${SOURCES[@]+"${SOURCES[@]}"}"; do ARGS+=(--source "$q"); done
say ""
say "== Installing ($BUNDLE/install-server.sh)"
"$BUNDLE/install-server.sh" "${ARGS[@]+"${ARGS[@]}"}" "${FORWARD[@]+"${FORWARD[@]}"}"
[ "$UNINSTALL" = 1 ] && exit 0
[ "$DRY_RUN" = 1 ] && { say "Dry run: nothing changed."; exit 0; }

# ---------------------------------------------------------------- Pairing code
# When a device checks in (app: choose the server, "Pair"), the server writes "Pairing ...: device ... is checking in.
# Code 123456, ..." to the journal (only there and in the web interface). The code is typed in on the device.
if [ "$PAIRING_WAIT" -gt 0 ] 2>/dev/null && systemctl is-active --quiet cinevia-server; then
    say ""
    say "== Pairing: open the Cinevia app on the TV or phone now (same network) and choose this server."
    say "   The code appears here (waiting at most $PAIRING_WAIT s; cancel with Ctrl+C, later: sudo cinevia-server pairing)."
    line=$(timeout "$PAIRING_WAIT" journalctl -u cinevia-server -f -n 0 -o cat 2>/dev/null | grep -m1 -E '^Pairing .* Code [0-9A-Z-]+' || true)
    if [ -n "$line" ]; then
        code=$(sed -E 's/.* Code ([0-9A-Z-]+).*/\1/' <<< "$line")
        device=$(sed -nE 's/.*device "([^"]*)".*/\1/p' <<< "$line")
        say ""
        say "   Pairing code for ${device:-the device}:  $code"
        say "   Enter it on the device (valid for 5 minutes). Show it again: sudo cinevia-server pairing"
    else
        say "   No device checked in. Later sudo cinevia-server pairing shows the code (or /web/#/pairing in the browser)."
    fi
fi
say ""
say "Help through AI (MCP: tools diagnosis and create_report) and on errors: docs/installation.md"
