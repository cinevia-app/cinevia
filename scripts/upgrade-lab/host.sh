#!/bin/bash
# Part of scripts/upgrade-lab.sh, runs on the Docker host: archives of the old and the new release and of new releases that
# are broken on purpose, then one container with systemd per scenario (inside.sh).
#   host.sh LAB_DIR [SCENARIO...]
set -euo pipefail
cd "$HOME/$1"; shift
SCENARIOS=("$@"); [ ${#SCENARIOS[@]} -gt 0 ] || SCENARIOS=(upgrade running fallback fallback-late rollback slow broken)
ARCH=$(uname -m)
R=$PWD/run; rm -rf "$R"; mkdir -p "$R/films" "$R/real"
S=new/src/scripts/upgrade-lab

sum() { (cd "$1" && sha256sum "$2" > "$2.sha256"); }
# A release folder: DIR SERVER_BINARY CONVERTER_NAME VERSION; the converter is a dummy that only runs
archive() {
    mkdir -p "$1/linux" "$1/web"
    cp "$2" "$1/cinevia-server-linux-$ARCH"
    printf '#!/bin/bash\n[ "$1" = --version ] && { echo %s; exit 0; }\nexec sleep infinity\n' "$4" > "$1/$3-linux-$ARCH"
    chmod 755 "$1/$3-linux-$ARCH"
    sum "$1" "cinevia-server-linux-$ARCH"; sum "$1" "$3-linux-$ARCH"
    echo "<!doctype html><title>$4</title>" > "$1/web/index.html"
    (cd "$1" && sha256sum web/index.html > web.sha256)
}
OLD=old/src NEW=new/src
NEW_VERSION=$("$NEW/.build/debug/cinevia-server" --version 2>/dev/null) || NEW_VERSION=$(sed -n 's/.*number = "\(.*\)".*/\1/p' $NEW/Sources/cinevia-server/Version.swift | head -1)
archive "$R/old" "$OLD/.build/debug/cinevia-server" cinevia-umwandler 1.0.0   # language-check: german-data
cp $OLD/scripts/installieren.sh $OLD/scripts/aktualisieren.sh "$R/old/"   # language-check: german-data
cp $OLD/scripts/linux/*.sh $OLD/scripts/linux/*.service $OLD/scripts/linux/*.path "$R/old/linux/"

new_archive() { # new_archive NAME SERVER_BINARY
    archive "$R/$1" "$2" cinevia-converter "$NEW_VERSION"
    cp $NEW/scripts/install-server.sh $NEW/scripts/update.sh $NEW/scripts/legacy-v1/aktualisieren.sh "$R/$1/"   # language-check: german-data
    cp $NEW/scripts/linux/common.sh $NEW/scripts/linux/*.service $NEW/scripts/linux/*.path "$R/$1/linux/"
    mkdir -p "$R/$1/legacy-v1"; cp $NEW/scripts/legacy-v1/options.sh $NEW/scripts/legacy-v1/migrate.sh "$R/$1/legacy-v1/"
}
cp "$NEW/.build/debug/cinevia-server" "$R/real/cinevia-server"
new_archive new "$R/real/cinevia-server"
# Wrappers around the real server; NOTIFY: with the text that makes update.sh set up Type=notify
wrapper() { # wrapper NAME NOTIFY VERSION COMMANDS
    { echo '#!/bin/bash'; [ "$2" = 1 ] && echo '# reports to the watchdog (sd_notify)'
      printf '[ "$1" = --version ] && { echo %s; exit 0; }\n[ "$1" = start ] || exec /lab/real/cinevia-server "$@"\n%s\n' "$3" "$4"; } > "$R/$1.sh"
    chmod 755 "$R/$1.sh"; new_archive "$1" "$R/$1.sh"
}
wrapper broken 1 9.0.0 'echo "broken on purpose"; exit 1'
wrapper broken-late 0 9.0.0 '/lab/real/cinevia-server "$@" & p=$!; sleep 12; kill $p; wait $p; echo "broken on purpose after converting the data"; exit 1'
wrapper slow 0 "$NEW_VERSION" 'sleep 90; exec /lab/real/cinevia-server "$@"'
wrapper slow-notify 1 "$NEW_VERSION" 'sleep 90; exec /lab/real/cinevia-server "$@"'

cp $NEW/CineviaCore/Tests/CineviaCoreTests/FuzzData/small.mp4 "$R/films/Second Film (2002).mp4"
cp $S/inside.sh "$R/"
docker build -q -t cinevia-regr-lab - > /dev/null <<'D'
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    systemd systemd-sysv dbus curl python3 libsqlite3-0 ca-certificates tzdata procps >/dev/null && rm -rf /var/lib/apt/lists/*
RUN systemctl mask systemd-resolved systemd-networkd systemd-timesyncd getty.target console-getty.service >/dev/null 2>&1 || true
STOPSIGNAL SIGRTMIN+3
D

failed=0
for s in "${SCENARIOS[@]}"; do
    n=cinevia-regr-lab-$s
    docker rm -f "$n" >/dev/null 2>&1 || true
    # Not --privileged: SYS_ADMIN for the mounts of systemd, its own cgroup tree writable, no network
    docker run -d --name "$n" --network none --cgroupns private --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
        --security-opt apparmor=unconfined --tmpfs /run --tmpfs /run/lock --tmpfs /tmp:exec -v "$R:/lab:ro" cinevia-regr-lab \
        bash -c 'mount -o remount,rw /sys/fs/cgroup; exec /sbin/init' > /dev/null
    for _ in $(seq 1 60); do
        case "$(docker exec "$n" systemctl is-system-running 2>/dev/null || true)" in running|degraded) break ;; esac; sleep 1
    done
    echo "== $s"
    docker exec "$n" bash /lab/inside.sh "$s" "$NEW_VERSION" || { failed=1; docker exec "$n" journalctl -u cinevia-server -n 25 --no-pager || true; }
    docker rm -f "$n" >/dev/null
done
[ "$failed" = 0 ] && echo "Upgrade lab: all passed" || echo "Upgrade lab: failures"
exit "$failed"
