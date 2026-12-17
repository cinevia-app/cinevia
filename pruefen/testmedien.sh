#!/bin/sh
# Synthetische Testmedien mit bekannten Sollwerten (docs/pruefstand.md, Ebene c) erzeugen und pruefen.
#
#   pruefen/testmedien.sh                      # alle, nach pruefen/testmedien/
#   pruefen/testmedien.sh --nur h264-576p25-pal
#   pruefen/testmedien.sh --ziel /tmp/medien
#
# Braucht ffmpeg und ffprobe (Homebrew: brew install ffmpeg; Debian: apt install ffmpeg) und python3,
# sonst nichts. Die Medien selbst sind nicht eingecheckt, nur die Sollwerte (<name>.soll.json).
set -eu
cd "$(dirname "$0")"
python3 werkzeuge/testmedien.py erzeugen "$@"
python3 werkzeuge/testmedien.py pruefen "$@"
