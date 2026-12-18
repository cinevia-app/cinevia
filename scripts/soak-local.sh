#!/bin/sh
# Local soak (server session 49, task 43 item 3): release build of the server, then scripts/soak-local.py with all
# remaining arguments (procedure and report there). Groundwork for the owner decision "soak on the Pi"; on the Pi
# only with the owner. Always with a time limit; for 30 minutes (plus start and report):
#
#   scripts/time-limit 2100 scripts/soak-local.sh --media ~/Testdaten/filme --media check/test-media \
#       --report reports/local-soak-30min
#
# --without-build (as the first argument): use the existing release build (e.g. when it is already built as for
# level C locally). SERVER=path uses a different program (e.g. a Linux binary from dist/ on a Linux machine).
set -eu
cd "$(dirname "$0")/.."
if [ "${1:-}" = "--without-build" ]; then
    shift
elif [ -z "${SERVER:-}" ]; then
    swift build -c release --product cinevia-server
fi
exec python3 -I scripts/soak-local.py --server "${SERVER:-.build/release/cinevia-server}" "$@"
