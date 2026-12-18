#!/bin/sh
# Self-test of the image: start the example server in the container and run the check against it.
#   LEVEL       A, B or C (default C)
#   REPORT      path without extension (default /reports/example-server-level-<level>)
#   TEST_MEDIA  folder with the test media (default /test-media; empty: without test media and without S40)
# Further arguments go to proto-check. The exit code is that of the check.
set -eu
level=${LEVEL:-C}
report=${REPORT:-/reports/example-server-level-$(echo "$level" | tr ABC abc)}
log=$(mktemp)
media=${TEST_MEDIA-/test-media}
if [ -n "$media" ] && [ -d "$media" ]; then
    set -- --test-media "$media" "$@"
    with_media="--test-media $media"
else
    with_media=""
fi
token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
# shellcheck disable=SC2086
MCP_TOKEN=$token mcp-example-server --host 127.0.0.1 --port 8799 $with_media 2> "$log" &
pid=$!
trap 'kill "$pid" 2> /dev/null || true' EXIT
i=0
# The ready line names the MCP endpoint.
until grep -q "http://127.0.0.1:8799/mcp" "$log"; do
    i=$((i + 1))
    if [ "$i" -gt 100 ] || ! kill -0 "$pid" 2> /dev/null; then
        echo "Example server does not start:" >&2
        cat "$log" >&2
        exit 1
    fi
    sleep 0.1
done
proto-check --url http://127.0.0.1:8799 --pairing-log "$log" --level "$level" \
    --token "$token" --sse-seconds 5 --report "$report" "$@"
