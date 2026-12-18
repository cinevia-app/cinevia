#!/bin/sh
# Checks scripts/time-limit: exit codes like GNU timeout, and that nothing is left after the limit, not even a
# child in its own process group (like swiftpm-testing-helper under swift test) or one that ignores TERM.
# Runs in CI and locally; needs only sh and perl.
set -u
TL="$(cd "$(dirname "$0")" && pwd)/time-limit"
FOLDER=$(mktemp -d "${TMPDIR:-/tmp}/time-limit-test.XXXXXX")
trap 'rm -rf "$FOLDER"' EXIT
FAILURES=0

check() { # NAME EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected $2, was $3"; FAILURES=$((FAILURES + 1)); fi
}

# Is one of the processes from the file still alive? Prints the number of live ones (zombies do not count).
alive() {
    n=0
    for p in $(cat "$1" 2>/dev/null); do
        z=$(ps -o stat= -p "$p" 2>/dev/null | tr -d ' ')
        case "$z" in ""|Z*) ;; *) n=$((n + 1)) ;; esac
    done
    echo "$n"
}

"$TL" 5 true; check "exit 0 passed through" 0 $?
"$TL" 5 sh -c 'exit 3'; check "exit 3 passed through" 3 $?
"$TL" 5 sh -c 'kill -9 $$'; check "signal as 128+n" 137 $?

start=$(date +%s)
"$TL" 1 sleep 30 2>/dev/null; check "limit gives 124" 124 $?
duration=$(( $(date +%s) - start ))
check "limit without delay (under 4 s)" yes "$([ "$duration" -lt 4 ] && echo yes || echo "no, $duration s")"

# Like swift test: the command starts a child in a new process group and waits for it. The child keeps
# running if only the command's group is ended.
PIDS="$FOLDER/group.pids"
"$TL" 1 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null
check "child in own group: 124" 124 $?
check "child in own group ended" 0 "$(alive "$PIDS")"

# Child in its own group that ignores TERM and whose parent ends at once on TERM (orphan): only KILL after
# 5 s ends it.
PIDS="$FOLDER/stubborn.pids"
start=$(date +%s)
"$TL" 1 perl -e '
    my $k = fork(); if ($k == 0) { $SIG{TERM} = "IGNORE"; setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null
check "orphan without TERM: 124" 124 $?
check "orphan without TERM ended" 0 "$(alive "$PIDS")"
duration=$(( $(date +%s) - start ))
check "KILL after at most 5 s (under 9 s)" yes "$([ "$duration" -lt 9 ] && echo yes || echo "no, $duration s")"

# Child in its own group that the command does not wait for (it sleeps itself): found via the parent chain.
# (What the command leaves behind as an orphan before the limit hangs off launchd/init and can no longer
# be found; GNU timeout leaves that too.)
PIDS="$FOLDER/early.pids"
"$TL" 1 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 3; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; sleep 300;' "$PIDS" 2>/dev/null
check "child still running at the limit: 124" 124 $?
check "child ended at the limit" 0 "$(alive "$PIDS")"

# TERM to time-limit itself: ends the tree as well, exit 143.
PIDS="$FOLDER/term.pids"
"$TL" 60 perl -e '
    my $k = fork(); if ($k == 0) { setpgrp(0, 0); sleep 300; exit 0 }
    open(my $f, ">", $ARGV[0]); print $f "$$\n$k\n"; close $f; waitpid($k, 0);' "$PIDS" 2>/dev/null &
TPID=$!
i=0; while [ ! -s "$PIDS" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM $TPID; wait $TPID
check "TERM to time-limit: 143" 143 $?
check "TERM to time-limit: tree ended" 0 "$(alive "$PIDS")"

if [ "$FAILURES" -gt 0 ]; then echo "time-limit: $FAILURES failures"; exit 1; fi
echo "time-limit: all passed"
