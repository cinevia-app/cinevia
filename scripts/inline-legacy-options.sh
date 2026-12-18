#!/bin/bash
# Prints install.sh with scripts/legacy-v1/options.sh copied in at the marker line `# @legacy-v1-options@`, for the
# published install.sh that runs on its own (curl ... | sudo bash). Used by scripts/build-linux.sh.
#
#   scripts/inline-legacy-options.sh install.sh scripts/legacy-v1/options.sh > dist/install.sh
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: $0 INSTALL_SH OPTIONS_SH" >&2; exit 2; }
grep -q '^# @legacy-v1-options@$' "$1" || { echo "$1: marker # @legacy-v1-options@ missing" >&2; exit 1; }
awk -v f="$2" '/^# @legacy-v1-options@$/ { while ((getline l < f) > 0) print l; close(f); next } { print }' "$1"
