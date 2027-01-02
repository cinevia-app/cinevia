#!/bin/bash
# Part of scripts/upgrade-lab.sh, runs as root in a container with systemd: inside.sh SCENARIO NEW_VERSION
# /lab: old/ (1.0.0), new/, broken/, broken-late/, slow/, slow-notify/ (release folders), real/ (the new server), films/
# The 1.x server only speaks protocol 1; every literal for it is marked as German data.
set -uo pipefail
SCENARIO=$1 NEW=$2
FAILED=0
D=/var/lib/cinevia
check() { local text=$1; shift; if "$@"; then echo "ok   $text"; else echo "FAIL $text"; FAILED=1; fi; }
not() { ! "$@"; }
U=https://127.0.0.1:8443
get() { curl -ks -m 5 -H "Authorization: Bearer ${TOKEN:-}" "$U$1"; }
wait_for() { for _ in $(seq 1 60); do "$@" >/dev/null 2>&1 && return 0; sleep 1; done; return 1; }
as_service() { runuser -u cinevia -- "$@"; }

install_old() {
    mkdir -p /srv/films && cp /lab/films/* /srv/films/
    bash /lab/old/installieren.sh --von /lab/old --quelle /srv/films --ohne-platten --umwandler > /tmp/install.log 2>&1   # language-check: german-data
    check "1.0.0 installed" test $? = 0
    [ "$FAILED" = 0 ] || { tail -20 /tmp/install.log; exit 1; }
    check "1.0.0 answers" wait_for bash -c "curl -ks $U/api/v1/server | grep -q '\"version\":\"1.0.0\"'"
    TOKEN=$(as_service cinevia-server token anlegen --daten $D --name lab --rechte lesen,abspielen,pflegen,verwalten 2>/dev/null | sed -n 2p)   # language-check: german-data
    TITLE=""
    for _ in $(seq 1 60); do
        TITLE=$(get /api/v1/titel | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["eintraege"][0]["id"])' 2>/dev/null) && break; sleep 1   # language-check: german-data
    done
    curl -ks -m 5 -H "Authorization: Bearer $TOKEN" -X PUT -H 'Content-Type: application/json' -o /dev/null \
        --data "{\"position\": 812.5, \"dauer\": 6000, \"geaendert_am\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}" "$U/api/v1/fortschritt/$TITLE"   # language-check: german-data
    KEY=$(get /api/v1/server | grep -o '"schluessel_fingerabdruck":"[^"]*"' | cut -d'"' -f4)   # language-check: german-data
    check "1.0.0: token, title, progress, key" test -n "$TOKEN" -a -n "$TITLE" -a -n "$KEY"
    sleep 3   # playback positions are written in batches
    old_state "1.0.0"
}
old_state() { # everything of the old installation works
    check "$1: 1.0.0 is active and answers" wait_for bash -c "systemctl is-active -q cinevia-server && curl -ks $U/api/v1/server | grep -q '\"version\":\"1.0.0\"'"
    check "$1: token valid, source there" bash -c "curl -ks -H 'Authorization: Bearer $TOKEN' $U/api/v1/quellen | grep -q '/srv/films'"   # language-check: german-data
    check "$1: progress there" bash -c "curl -ks -H 'Authorization: Bearer $TOKEN' $U/api/v1/fortschritt/$TITLE | grep -q 812.5"   # language-check: german-data
    check "$1: same key" bash -c "curl -ks $U/api/v1/server | grep -qF '$KEY'"
    check "$1: files under the old names only" test -f $D/katalog.sqlite -a ! -e $D/catalog.sqlite -a -f /etc/cinevia/konfiguration.json -a ! -e /etc/cinevia/configuration.json   # language-check: german-data
    check "$1: converter and update helper under their old names" bash -c "systemctl is-active -q cinevia-umwandler && systemctl is-active -q cinevia-aktualisieren.path && id cinevia-umwandler >/dev/null && [ -d /var/lib/cinevia-umwandler ] && [ ! -L /var/lib/cinevia-umwandler ]"   # language-check: german-data
}
new_state() {
    check "$1: $NEW is active and answers" bash -c "systemctl is-active -q cinevia-server && curl -ks $U/api/v2/server | grep -q '\"version\":\"$NEW\"'"
    check "$1: token valid, source there" bash -c "curl -ks -H 'Authorization: Bearer $TOKEN' $U/api/v2/sources | grep -q '/srv/films'"
    check "$1: progress there" bash -c "curl -ks -H 'Authorization: Bearer $TOKEN' $U/api/v2/progress/$TITLE | grep -q 812.5"
    check "$1: same key" bash -c "curl -ks $U/api/v2/server | grep -qF '$KEY'"
    check "$1: converter and update helper under their new names" bash -c "systemctl is-active -q cinevia-converter && systemctl is-active -q cinevia-update.path && id cinevia-converter >/dev/null"
}
update() { bash "/lab/$1/update.sh" --from "/lab/$1" > /tmp/update.log 2>&1; local s=$?; sed 's/^/     | /' /tmp/update.log | tail -${LINES_SHOWN:-6}; return $s; }

install_old
case "$SCENARIO" in
upgrade)
    # as the 1.x self-update helper calls it
    bash /lab/new/aktualisieren.sh --von /lab/new > /tmp/update.log 2>&1   # language-check: german-data
    check "update with the call of the 1.x helper" test $? = 0
    new_state "after the update"
    check "old API still answers" bash -c "curl -ks -H 'Authorization: Bearer $TOKEN' $U/api/v1/titel | grep -q eintraege"   # language-check: german-data
    systemctl restart cinevia-server; wait_for bash -c "curl -ks $U/api/v2/server | grep -q version"
    new_state "after a restart"
    check "a second update" update new
    new_state "after the second update" ;;
running)
    # a 2.x program next to the running 1.x server: hands off its files
    as_service /lab/real/cinevia-server token list --data $D > /tmp/token.log 2>&1
    check "2.x command refuses while 1.0.0 runs" test $? != 0
    as_service timeout 20 /lab/real/cinevia-server start --data $D --port 9443 --without-bonjour > /tmp/start.log 2>&1
    check "2.x server refuses to start there" grep -q 'already running' /tmp/start.log
    old_state "after both"
    systemctl restart cinevia-server
    old_state "after a restart" ;;
fallback|fallback-late)
    b=broken; [ "$SCENARIO" = fallback-late ] && b=broken-late
    check "update to a server that does not start fails" not update $b
    check "the reason is the last line" bash -c "tail -1 /tmp/update.log | grep -q 'does not report 9.0.0 after the restart'"
    old_state "after the fallback"
    systemctl restart cinevia-server
    old_state "after a restart"
    [ "$SCENARIO" = fallback ] || check "what 2.x wrote lies aside" bash -c "ls $D/from-2.x-*/catalog.sqlite >/dev/null"
    check "the working release installs afterwards" update new
    new_state "after the update" ;;
rollback)
    check "update" update new
    new_state "after the update"
    bash /usr/local/share/cinevia/tools/update.sh --rollback > /tmp/back.log 2>&1
    check "--rollback" test $? = 0
    old_state "after --rollback" ;;
slow)
    for r in slow slow-notify; do
        check "update to a server that needs 90 s to start ($r)" update $r
        new_state "$r"
    done ;;
broken)
    check "update" update new
    for r in broken broken-late; do
        check "2.x: update to $r fails" not update $r
        wait_for bash -c "curl -ks $U/api/v2/server | grep -q version"
        new_state "2.x after $r"
    done ;;
*) echo "unknown scenario $SCENARIO"; exit 2 ;;
esac
exit "$FAILED"
