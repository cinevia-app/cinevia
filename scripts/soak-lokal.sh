#!/bin/sh
# Soak lokal (Server-Sitzung 49, Auftrag 43 Punkt 3): Release-Bau des Servers, dann scripts/soak-lokal.py mit allen
# uebrigen Argumenten (Ablauf und Bericht dort). Vorarbeit fuer die Owner-Entscheidung "Soak am Pi"; am Pi nur mit
# dem Owner. Immer mit Zeitgrenze, fuer 30 Minuten (plus Start und Bericht):
#
#   scripts/zeitgrenze 2100 scripts/soak-lokal.sh --medien ~/Testdaten/filme --medien pruefen/testmedien \
#       --bericht pruefen/berichte/lokal-soak-30min
#
# --ohne-bau (als erstes Argument): den vorhandenen Release-Bau nehmen (etwa wenn er schon wie fuer Stufe C lokal
# gebaut ist). SERVER=pfad nimmt ein anderes Programm (etwa ein Linux-Binary aus dist/ auf einem Linux-Rechner).
set -eu
cd "$(dirname "$0")/.."
if [ "${1:-}" = "--ohne-bau" ]; then
    shift
elif [ -z "${SERVER:-}" ]; then
    swift build -c release --product cinevia-server
fi
exec python3 -I scripts/soak-lokal.py --server "${SERVER:-.build/release/cinevia-server}" "$@"
