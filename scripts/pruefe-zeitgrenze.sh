#!/bin/sh
# Prueft scripts/zeitgrenze: Exit-Codes wie GNU timeout und dass nach Ablauf nichts uebrig bleibt, auch kein
# Kind in einer eigenen Prozessgruppe (wie swiftpm-testing-helper unter swift test) und keines, das TERM
# ignoriert. Laeuft in CI (testen:protokoll) und lokal; braucht nur sh und perl.
set -u
ZG="$(cd "$(dirname "$0")" && pwd)/zeitgrenze"
ORDNER=$(mktemp -d "${TMPDIR:-/tmp}/zeitgrenze-test.XXXXXX")
trap 'rm -rf "$ORDNER"' EXIT
FEHLER=0

pruefe() { # NAME ERWARTET TATSAECHLICH
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FEHL $1: erwartet $2, war $3"; FEHLER=$((FEHLER + 1)); fi
}

# Lebt einer der Prozesse aus der Datei noch? Gibt die Zahl der lebenden aus (Zombies zaehlen nicht).
lebende() {
    n=0
    for p in $(cat "$1" 2>/dev/null); do
        z=$(ps -o stat= -p "$p" 2>/dev/null | tr -d ' ')
        case "$z" in ""|Z*) ;; *) n=$((n + 1)) ;; esac
    done
    echo "$n"
}

"$ZG" 5 true; pruefe "Exit 0 durchgereicht" 0 $?
"$ZG" 5 sh -c 'exit 3'; pruefe "Exit 3 durchgereicht" 3 $?
"$ZG" 5 sh -c 'kill -9 $$'; pruefe "Signal als 128+n" 137 $?

beginn=$(date +%s)
"$ZG" 1 sleep 30 2>/dev/null; pruefe "Ablauf gibt 124" 124 $?
dauer=$(( $(date +%s) - beginn ))
pruefe "Ablauf ohne Wartezeit (unter 4 s)" ja "$([ "$dauer" -lt 4 ] && echo ja || echo "nein, $dauer s")"

# Wie swift test: der Befehl startet ein Kind in einer neuen Prozessgruppe und wartet auf es. Das Kind
# laeuft weiter, wenn nur die Gruppe des Befehls beendet wird.
PIDS="$ORDNER/gruppe.pids"
"$ZG" 1 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null
pruefe "Kind in eigener Gruppe: 124" 124 $?
pruefe "Kind in eigener Gruppe beendet" 0 "$(lebende "$PIDS")"

# Kind in eigener Gruppe, das TERM ignoriert und dessen Elternprozess auf TERM sofort endet (Waise): erst
# KILL nach 5 s beendet es.
PIDS="$ORDNER/stur.pids"
beginn=$(date +%s)
"$ZG" 1 perl -e '
    my $k = fork(); if ($k == 0) { $SIG{TERM} = "IGNORE"; setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null
pruefe "Waise ohne TERM: 124" 124 $?
pruefe "Waise ohne TERM beendet" 0 "$(lebende "$PIDS")"
dauer=$(( $(date +%s) - beginn ))
pruefe "KILL nach hoechstens 5 s (unter 9 s)" ja "$([ "$dauer" -lt 9 ] && echo ja || echo "nein, $dauer s")"

# Kind in eigener Gruppe, auf das der Befehl nicht wartet (er schlaeft selbst): wird ueber die Elternkette
# gefunden. (Was der Befehl schon vor dem Ablauf als Waise zuruecklaesst, haengt an launchd/init und ist
# nicht mehr zu finden; das laesst auch GNU timeout stehen.)
PIDS="$ORDNER/frueh.pids"
"$ZG" 1 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 3; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; sleep 300;' "$PIDS" 2>/dev/null
pruefe "Kind laeuft beim Ablauf noch: 124" 124 $?
pruefe "Kind beim Ablauf beendet" 0 "$(lebende "$PIDS")"

# TERM an die Zeitgrenze selbst: beendet den Baum ebenso, Exit 143.
PIDS="$ORDNER/term.pids"
"$ZG" 60 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null &
ZPID=$!
i=0; while [ ! -s "$PIDS" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM $ZPID; wait $ZPID
pruefe "TERM an zeitgrenze: 143" 143 $?
pruefe "TERM an zeitgrenze: Baum beendet" 0 "$(lebende "$PIDS")"

if [ "$FEHLER" -gt 0 ]; then echo "zeitgrenze: $FEHLER Fehler"; exit 1; fi
echo "zeitgrenze: alles bestanden"
