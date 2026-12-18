#!/bin/bash
# Builds static Linux binaries (musl) for aarch64 and x86_64 into dist/: server and converter.
#
# Needs the swift.org toolchain (not the one from Xcode: its compiler rejects the modules of the
# Static SDK) and the matching Static Linux SDK:
#   ~/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain
#   swift sdk install .../swift-6.4.2-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz
#
# SQLite: the Static SDK contains no libsqlite3. The script downloads the amalgamation from
# sqlite.org (public domain, checksum SHA3-256), builds it per architecture as libsqlite3.a and
# links it in. The module CSQLite stays a system library; on macOS and with glibc SQLite still
# comes from the system.
#
# Usage: scripts/build-linux.sh [aarch64|x86_64 ...]   (without arguments: both)
#
# On Linux, too, the Static Linux SDK is needed (`swift sdk install ...`): the binaries are built statically against
# musl, not against the glibc of the build machine.
#
# Runs on macOS and Linux (server session 77; for instance in the container swift:6.4.2-noble of the GitHub action).
# Paths from the environment, otherwise the system's defaults:
#   SWIFT_BIN   folder with swift, clang, llvm-ar (macOS: the swift.org toolchain below; Linux: folder of `swift`)
#   TOOLCHAIN   macOS: .xctoolchain of the swift.org toolchain (SWIFT_BIN = $TOOLCHAIN/usr/bin)
#   SDK_DIR     folder of the installed Swift SDKs (macOS ~/Library/org.swift.swiftpm/swift-sdks, Linux
#               ~/.swiftpm/swift-sdks; the other one is searched as well)
#   SDK_BUNDLE  name of the Static Linux SDK
set -euo pipefail
cd "$(dirname "$0")/.."

SYSTEM=$(uname -s)
TOOLCHAIN=${TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain}
SDK_BUNDLE=${SDK_BUNDLE:-swift-6.4.2-RELEASE_static-linux-0.1.0}
if [ -z "${SWIFT_BIN:-}" ]; then
    if [ "$SYSTEM" = Darwin ]; then SWIFT_BIN=$TOOLCHAIN/usr/bin
    else SWIFT_BIN=$(dirname "$(readlink -f "$(command -v swift)")"); fi
fi
SQLITE_VERSION=3540100
SQLITE_PATH=2026/sqlite-amalgamation-$SQLITE_VERSION.zip
SQLITE_SHA3=92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30

# first available tool: in the Swift folder, otherwise in PATH
tool() { local n; for n in "$@"; do
    if [ -x "$SWIFT_BIN/$n" ]; then echo "$SWIFT_BIN/$n"; return; fi
    if command -v "$n" >/dev/null; then command -v "$n"; return; fi
done; echo "tool missing: $*" >&2; return 1; }
SWIFT=$SWIFT_BIN/swift
CLANG=$(tool clang)
AR=$(tool llvm-ar ar)
OBJCOPY=$(tool llvm-objcopy objcopy)
SDK_ROOT=""
for o in ${SDK_DIR:-} "$HOME/Library/org.swift.swiftpm/swift-sdks" "$HOME/.swiftpm/swift-sdks" "$HOME/.config/swiftpm/swift-sdks" "$HOME/.local/share/swiftpm/swift-sdks"; do
    [ -d "$o/$SDK_BUNDLE.artifactbundle/$SDK_BUNDLE/swift-linux-musl" ] && { SDK_ROOT=$o/$SDK_BUNDLE.artifactbundle/$SDK_BUNDLE/swift-linux-musl; break; }
done
SYSROOT_BASE=$(ls -d "$SDK_ROOT"/musl-*.sdk 2>/dev/null | head -1 || true)
# sed -i (BSD needs an argument, GNU does not), sha256, tar with prefix (BSD -s, GNU --transform)
sed_i() { local file=${!#}; sed -i.orig "$@" && rm -f "$file.orig"; }
checksum() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
if tar --version 2>/dev/null | grep -q GNU; then tar_prefix() { echo "--transform=s|^|$1/|"; }
else tar_prefix() { echo "-s|^|$1/|"; }; fi
DEPS=$PWD/.build/linux-deps
ARCHS=("$@"); [ ${#ARCHS[@]} -eq 0 ] && ARCHS=(aarch64 x86_64)

[ -x "$SWIFT" ] || { echo "swift missing: $SWIFT (set SWIFT_BIN or TOOLCHAIN)" >&2; exit 1; }
[ -n "$SYSROOT_BASE" ] && [ -d "$SYSROOT_BASE" ] || { echo "Static Linux SDK missing: $SDK_BUNDLE (swift sdk install ...; SDK_DIR)" >&2; exit 1; }
"$SWIFT" --version 2>&1 | head -1

# Fetch and check the SQLite amalgamation
mkdir -p "$DEPS"
if [ ! -f "$DEPS/sqlite/sqlite3.c" ]; then
    curl -sSfLo "$DEPS/sqlite.zip" "https://sqlite.org/$SQLITE_PATH"
    ACTUAL=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha3_256(open(sys.argv[1],"rb").read()).hexdigest())' "$DEPS/sqlite.zip")
    [ "$ACTUAL" = "$SQLITE_SHA3" ] || { echo "SQLite checksum wrong: $ACTUAL" >&2; exit 1; }
    rm -rf "$DEPS/sqlite" && mkdir -p "$DEPS/sqlite"
    unzip -qj "$DEPS/sqlite.zip" -d "$DEPS/sqlite"
fi

# On Darwin hosts swift-nio and swift-nio-ssl attach a privacy manifest as a resource
# (`#if canImport(Darwin)` in the manifest evaluates the host, not the target). The generated
# resource accessor imports Foundation, and with it the full Foundation and 34 MB of
# ICU data would end up in the binary (62 instead of 18 MB). Remedy without touching the repo: the build runs in a
# copy of the project below .build/ whose manifest points to copies of both packages at exactly the
# resolved version, in which only this switch is off.
PROJECT=$DEPS/project
mkdir -p "$PROJECT" "$DEPS/patch"
rsync -a --delete --exclude .build Sources Tests CineviaCore CineviaProtocol CineviaMCP Package.swift Package.resolved "$PROJECT/"
for PACKAGE in swift-nio swift-nio-ssl; do
    REV=$(python3 -I -c 'import json,sys; d=json.load(open("Package.resolved")); print([p["state"]["revision"] for p in d["pins"] if p["identity"]==sys.argv[1]][0])' $PACKAGE)
    DEST=$DEPS/patch/$PACKAGE
    if [ "$(git -C "$DEST" rev-parse HEAD 2>/dev/null)" != "$REV" ]; then
        rm -rf "$DEST"
        git clone -q "https://github.com/apple/$PACKAGE.git" "$DEST"
        git -C "$DEST" -c advice.detachedHead=false checkout -q "$REV"
    fi
    git -C "$DEST" checkout -q -- Package.swift
    sed_i 's/^let includePrivacyManifest = true$/let includePrivacyManifest = false/' "$DEST/Package.swift"
    grep -q '^let includePrivacyManifest = false$' "$DEST/Package.swift" || { echo "switch not found in $PACKAGE" >&2; exit 1; }
    sed_i "s|.package(url: \"https://github.com/apple/$PACKAGE.git\", from: \"[0-9.]*\")|.package(path: \"$DEST\")|" "$PROJECT/Package.swift"
    grep -q "package(path: \"$DEST\")" "$PROJECT/Package.swift" || { echo "dependency $PACKAGE not redirected" >&2; exit 1; }
done
cd "$PROJECT"

DIST=$OLDPWD/dist
mkdir -p "$DIST"
for ARCH in "${ARCHS[@]}"; do
    echo "== $ARCH"
    SYSROOT=$SYSROOT_BASE/$ARCH
    LIB=$DEPS/$ARCH
    if [ ! -f "$LIB/libsqlite3.a" ]; then
        mkdir -p "$LIB"
        "$CLANG" --target=$ARCH-unknown-linux-musl --sysroot="$SYSROOT" -O2 -fPIC \
            -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DQS=0 -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 \
            -c "$DEPS/sqlite/sqlite3.c" -o "$LIB/sqlite3.o"
        "$AR" rcs "$LIB/libsqlite3.a" "$LIB/sqlite3.o"
    fi
    START=$(date +%s)
    "$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux \
        --product cinevia-server -Xcc -I"$DEPS/sqlite" -Xlinker -L"$LIB"
    END=$(date +%s)
    BIN=$("$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --show-bin-path)/cinevia-server
    cp "$BIN" "$DIST/cinevia-server-linux-$ARCH.debug"
    "$OBJCOPY" --strip-all "$BIN" "$DIST/cinevia-server-linux-$ARCH"
    (cd "$DIST" && checksum cinevia-server-linux-$ARCH > cinevia-server-linux-$ARCH.sha256)
    echo "Build time $ARCH: $((END - START)) s"
    ls -l "$DIST/cinevia-server-linux-$ARCH" "$DIST/cinevia-server-linux-$ARCH.debug"

    # Converter (optional, convert_audio with ffmpeg): needs Process and with it the full Foundation.
    "$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --product cinevia-converter
    CONV=$("$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --show-bin-path)/cinevia-converter
    "$OBJCOPY" --strip-all "$CONV" "$DIST/cinevia-converter-linux-$ARCH"
    (cd "$DIST" && checksum cinevia-converter-linux-$ARCH > cinevia-converter-linux-$ARCH.sha256)
    ls -l "$DIST/cinevia-converter-linux-$ARCH"
done

# Browser client for GET /web/ (put next to the program or into <data>/web), without tests and tools
WEB=$OLDPWD/clients/reference-web
rm -rf "$DIST/web" && mkdir -p "$DIST/web"
(cd "$WEB" && find . -type f ! -path './test/*' ! -path './tools/*' ! -name README.md ! -name '.*' | while read -r f; do
    mkdir -p "$DIST/web/$(dirname "$f")" && cp "$f" "$DIST/web/$f"
done)
(cd "$DIST" && find web -type f | sort | while IFS= read -r f; do checksum "$f"; done > web.sha256)
echo "Web client: $(find "$DIST/web" -type f | wc -l | tr -d ' ') files"

# Licenses, operations scripts and docs next to the binaries: an unpacked archive can then be installed with
# ./install.sh or ./install-server.sh (docs/installation.md). One archive per architecture, plus SHA256SUMS;
# install.sh is also published on its own next to them (for curl ... | sudo bash), with scripts/legacy-v1/options.sh
# copied in at its marker line, so that the old option names work there too. legacy-v1/ (old option names,
# migration of older installations) and aktualisieren.sh (old name of update.sh, which the self-update helper of   # language-check: german-data
# 1.x installations runs from the new archive) go into the archive as well.
REPO=$OLDPWD
VERSION=$(sed -n 's/^ *static let number = "\(.*\)"$/\1/p' "$REPO/Sources/cinevia-server/Version.swift")
[ -n "$VERSION" ] || { echo "version not found (Version.swift)" >&2; exit 1; }
cp "$REPO/LICENSE" "$REPO/NOTICE" "$REPO/THIRD-PARTY-NOTICES.md" "$REPO/docs/operations.md" "$DIST/"
"$REPO/scripts/inline-legacy-options.sh" "$REPO/install.sh" "$REPO/scripts/legacy-v1/options.sh" > "$DIST/install.sh"
chmod 0755 "$DIST/install.sh"
OLD_UPDATE=aktualisieren.sh   # language-check: german-data
cp "$REPO/scripts/install-server.sh" "$REPO/scripts/update.sh" "$REPO/scripts/legacy-v1/$OLD_UPDATE" "$DIST/"
rm -rf "$DIST/linux" && mkdir -p "$DIST/linux" && cp "$REPO"/scripts/linux/common.sh "$REPO"/scripts/linux/*.service "$REPO"/scripts/linux/*.path "$DIST/linux/"
rm -rf "$DIST/legacy-v1" && mkdir -p "$DIST/legacy-v1" && cp "$REPO"/scripts/legacy-v1/options.sh "$REPO"/scripts/legacy-v1/migrate.sh "$DIST/legacy-v1/"
# Remove archives of earlier versions, otherwise they end up in SHA256SUMS
rm -f "$DIST"/cinevia-[0-9]*-linux-*.tar.gz "$DIST"/cinevia_*.deb
for ARCH in "${ARCHS[@]}"; do
    NAME=cinevia-$VERSION-linux-$ARCH
    if tar --version 2>/dev/null | grep -q GNU; then OWNER="--owner=0 --group=0 --numeric-owner"; else OWNER="--uid 0 --gid 0 --uname root --gname root"; fi
    # shellcheck disable=SC2046,SC2086
    (cd "$DIST" && COPYFILE_DISABLE=1 tar -czf "$NAME.tar.gz" $OWNER \
        "$(tar_prefix "$NAME")" \
        cinevia-server-linux-$ARCH cinevia-server-linux-$ARCH.sha256 \
        cinevia-converter-linux-$ARCH cinevia-converter-linux-$ARCH.sha256 \
        web web.sha256 linux legacy-v1 install.sh install-server.sh update.sh "$OLD_UPDATE" operations.md \
        LICENSE NOTICE THIRD-PARTY-NOTICES.md)
    ls -l "$DIST/$NAME.tar.gz"
    # Debian package from the same archive (arm64/amd64; postinst runs install-server.sh or update.sh)
    python3 -I "$REPO/scripts/linux/build-deb.py" "$DIST/$NAME.tar.gz"
done
(cd "$DIST" && checksum cinevia-*-linux-* cinevia_*.deb install.sh 2>/dev/null | grep -v -e '\.debug$' -e '\.sha256$' > SHA256SUMS)
echo "Version $VERSION, checksums in dist/SHA256SUMS"
