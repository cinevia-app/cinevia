#!/bin/sh
# Generate and verify synthetic test media with known expected values (docs/test-bench.md, layer c).
#
#   check/test-media.sh                      # all of them, into check/test-media/
#   check/test-media.sh --only h264-576p25-pal
#   check/test-media.sh --target /tmp/media
#
# Needs ffmpeg and ffprobe (Homebrew: brew install ffmpeg; Debian: apt install ffmpeg) and python3,
# nothing else. The media themselves are not checked in, only the expected values (<name>.expected.json).
set -eu
cd "$(dirname "$0")"
python3 tools/test_media.py generate "$@"
python3 tools/test_media.py verify "$@"
