#!/bin/bash
# Old name of update.sh (before 2.0.0). The self-update helper of 1.x installations
# (/usr/local/share/cinevia/werkzeug/aktualisieren.sh, unit cinevia-aktualisieren.path) unpacks the new archive and
# runs `<archive>/aktualisieren.sh --von <archive>`; build-linux.sh puts this file into the archive root under that
# name. update.sh translates the old options (legacy-v1/options.sh) and migrates units and files to the new names.
# wire-compat for app build 18, remove after 2.0.0
d=$(cd "$(dirname "$0")" && pwd)
[ -f "$d/update.sh" ] || d=$(dirname "$d")   # in the repository: scripts/legacy-v1/
exec "$d/update.sh" "$@"
