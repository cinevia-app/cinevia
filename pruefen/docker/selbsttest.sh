#!/bin/sh
# Selbsttest des Images: Beispielserver im Container starten und die Pruefung dagegen laufen lassen.
#   STUFE   A, B oder C (Standard C)
#   BERICHT Pfad ohne Endung (Standard /berichte/beispielserver-stufe-<stufe>)
#   TESTMEDIEN Ordner der Testmedien (Standard /testmedien, leer: ohne Testmedien und ohne S40)
# Weitere Argumente gehen an protokoll-pruefen. Exit-Code ist der der Pruefung.
set -eu
stufe=${STUFE:-C}
bericht=${BERICHT:-/berichte/beispielserver-stufe-$(echo "$stufe" | tr ABC abc)}
log=$(mktemp)
medien=${TESTMEDIEN-/testmedien}
if [ -n "$medien" ] && [ -d "$medien" ]; then
    set -- --testmedien "$medien" "$@"
    mit_medien="--testmedien $medien"
else
    mit_medien=""
fi
token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
# shellcheck disable=SC2086
MCP_TOKEN=$token mcp-beispielserver --host 127.0.0.1 --port 8799 $mit_medien 2> "$log" &
pid=$!
trap 'kill "$pid" 2> /dev/null || true' EXIT
i=0
until grep -q "MCP-Beispielserver auf" "$log"; do
    i=$((i + 1))
    if [ "$i" -gt 100 ] || ! kill -0 "$pid" 2> /dev/null; then
        echo "Beispielserver startet nicht:" >&2
        cat "$log" >&2
        exit 1
    fi
    sleep 0.1
done
protokoll-pruefen --url http://127.0.0.1:8799 --pairing-log "$log" --stufe "$stufe" \
    --token "$token" --sse-sekunden 5 --bericht "$bericht" "$@"
