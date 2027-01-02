#!/bin/bash
# Update test bench: a Linux container with a real systemd on a Docker host (ssh). Installs an old release, creates token,
# progress and pairing data, updates to the working copy, breaks the new version on purpose and checks the way back.
#
#   scripts/upgrade-lab.sh HOST [SCENARIO...]      e.g. scripts/upgrade-lab.sh linuxbox
#     Scenarios (default: all): upgrade running fallback fallback-late rollback slow broken
#   Environment: OLD_REF    old release from the Git history (default: 1.0.0)
#                BUILD_IMAGE  image with Swift and libsqlite3-dev on the host (default cinevia-test:noble)
#                LAB_DIR    folder on the host, relative to the home folder (default cinevia-regression/lab)
#                KEEP=1     leave the built servers on the host (the next run only builds what changed)
#
# Everything on the host is called cinevia-regr-lab-* or lies in LAB_DIR and is removed at the end (without KEEP=1). The
# containers have no network and no published ports. Exit 0: all checks passed.
set -euo pipefail
cd "$(dirname "$0")/.."
HOST=${1:?usage: scripts/upgrade-lab.sh HOST [SCENARIO...]}; shift
OLD_REF=${OLD_REF:-fe020d53}   # 1.0.0 as published on 18 Dec 2026
BUILD_IMAGE=${BUILD_IMAGE:-cinevia-test:noble}
LAB_DIR=${LAB_DIR:-cinevia-regression/lab}
case "$LAB_DIR" in *lab) ;; *) echo "LAB_DIR must end in lab (it is deleted at the end)" >&2; exit 2 ;; esac
case "$LAB_DIR" in /*|*..*) echo "LAB_DIR is relative to the home folder" >&2; exit 2 ;; esac
on_host() { ssh -o BatchMode=yes "$HOST" "$@"; }
clean_up() {
    on_host "docker ps -aq --filter name=^cinevia-regr-lab- | xargs -r docker rm -f >/dev/null; rm -rf $LAB_DIR/run
        [ -n '${KEEP:-}' ] || { docker rmi -f cinevia-regr-lab >/dev/null 2>&1; rm -rf $LAB_DIR; }" || true
}
trap clean_up EXIT
git cat-file -e "$OLD_REF^{commit}" 2>/dev/null || { echo "$OLD_REF is not in the repository (git fetch --unshallow)" >&2; exit 1; }

on_host "mkdir -p $LAB_DIR/old/src $LAB_DIR/new/src"
if ! on_host "test -f $LAB_DIR/old/$OLD_REF"; then
    git archive --format=tar "$OLD_REF" | on_host "tar -xf - -C $LAB_DIR/old/src && touch $LAB_DIR/old/$OLD_REF"
fi
rsync -a --delete --exclude .build --exclude .git --exclude dist --exclude check/test-media/ ./ "$HOST:$LAB_DIR/new/src/"
for v in old new; do
    echo "== build $v"
    on_host "cd $LAB_DIR/$v && docker run --rm --init --name cinevia-regr-lab-build --user \$(id -u):\$(id -g) -e HOME=/tmp -v \$PWD/src:/w -w /w $BUILD_IMAGE \
        nice -n 10 swift build -j ${JOBS:-4} --product cinevia-server --static-swift-stdlib > build.log 2>&1 || { tail -30 build.log; exit 1; }"
done
on_host "bash $LAB_DIR/new/src/scripts/upgrade-lab/host.sh $LAB_DIR $*"
