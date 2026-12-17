#!/bin/bash
# Baut statische Linux-Binaries (musl) fuer aarch64 und x86_64 nach dist/: Server und Umwandler.
#
# Braucht die swift.org-Toolchain (nicht die aus Xcode: deren Compiler lehnt die Module des
# Static SDK ab) und das passende Static Linux SDK:
#   ~/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain
#   swift sdk install .../swift-6.4.2-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz
#
# SQLite: Das Static SDK enthaelt keine libsqlite3. Das Skript laedt die Amalgamation von
# sqlite.org (gemeinfrei, Pruefsumme SHA3-256), baut sie je Architektur als libsqlite3.a und
# linkt sie ein. Das Modul CSQLite bleibt eine System-Bibliothek; auf macOS und mit glibc kommt
# SQLite weiter vom System.
#
# Aufruf: scripts/baue-linux.sh [aarch64|x86_64 ...]   (ohne Angabe: beide)
#
# Auch unter Linux braucht es das Static Linux SDK (`swift sdk install ...`): die Binaries sind statisch gegen
# musl gebaut, nicht gegen die glibc des Bau-Rechners.
#
# Laeuft auf macOS und Linux (Server-Sitzung 77; etwa im Container swift:6.4.2-noble der GitHub-Action). Pfade per
# Umgebung, sonst die Vorgaben des Systems:
#   SWIFT_BIN   Ordner mit swift, clang, llvm-ar (macOS: die swift.org-Toolchain unten; Linux: Ordner von `swift`)
#   TOOLCHAIN   macOS: .xctoolchain der swift.org-Toolchain (SWIFT_BIN = $TOOLCHAIN/usr/bin)
#   SDK_ORDNER  Ordner der installierten Swift SDKs (macOS ~/Library/org.swift.swiftpm/swift-sdks, Linux
#               ~/.swiftpm/swift-sdks; gesucht wird auch im jeweils anderen)
#   SDK_BUNDLE  Name des Static Linux SDK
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
SQLITE_PFAD=2026/sqlite-amalgamation-$SQLITE_VERSION.zip
SQLITE_SHA3=92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30

# erstes vorhandenes Werkzeug: im Swift-Ordner, sonst im PATH
werkzeug() { local n; for n in "$@"; do
    if [ -x "$SWIFT_BIN/$n" ]; then echo "$SWIFT_BIN/$n"; return; fi
    if command -v "$n" >/dev/null; then command -v "$n"; return; fi
done; echo "Werkzeug fehlt: $*" >&2; return 1; }
SWIFT=$SWIFT_BIN/swift
CLANG=$(werkzeug clang)
AR=$(werkzeug llvm-ar ar)
OBJCOPY=$(werkzeug llvm-objcopy objcopy)
SDK_WURZEL=""
for o in ${SDK_ORDNER:-} "$HOME/Library/org.swift.swiftpm/swift-sdks" "$HOME/.swiftpm/swift-sdks" "$HOME/.config/swiftpm/swift-sdks" "$HOME/.local/share/swiftpm/swift-sdks"; do
    [ -d "$o/$SDK_BUNDLE.artifactbundle/$SDK_BUNDLE/swift-linux-musl" ] && { SDK_WURZEL=$o/$SDK_BUNDLE.artifactbundle/$SDK_BUNDLE/swift-linux-musl; break; }
done
SYSROOT_BASIS=$(ls -d "$SDK_WURZEL"/musl-*.sdk 2>/dev/null | head -1 || true)
# sed -i (BSD braucht ein Argument, GNU nicht), sha256, tar mit Praefix (BSD -s, GNU --transform)
sed_i() { local datei=${!#}; sed -i.alt "$@" && rm -f "$datei.alt"; }
summe() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
if tar --version 2>/dev/null | grep -q GNU; then tar_praefix() { echo "--transform=s|^|$1/|"; }
else tar_praefix() { echo "-s|^|$1/|"; }; fi
ABH=$PWD/.build/linux-abh
ARCHS=("$@"); [ ${#ARCHS[@]} -eq 0 ] && ARCHS=(aarch64 x86_64)

[ -x "$SWIFT" ] || { echo "swift fehlt: $SWIFT (SWIFT_BIN bzw. TOOLCHAIN setzen)" >&2; exit 1; }
[ -n "$SYSROOT_BASIS" ] && [ -d "$SYSROOT_BASIS" ] || { echo "Static Linux SDK fehlt: $SDK_BUNDLE (swift sdk install ...; SDK_ORDNER)" >&2; exit 1; }
"$SWIFT" --version 2>&1 | head -1

# SQLite-Amalgamation holen und pruefen
mkdir -p "$ABH"
if [ ! -f "$ABH/sqlite/sqlite3.c" ]; then
    curl -sSfLo "$ABH/sqlite.zip" "https://sqlite.org/$SQLITE_PFAD"
    IST=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha3_256(open(sys.argv[1],"rb").read()).hexdigest())' "$ABH/sqlite.zip")
    [ "$IST" = "$SQLITE_SHA3" ] || { echo "SQLite-Pruefsumme falsch: $IST" >&2; exit 1; }
    rm -rf "$ABH/sqlite" && mkdir -p "$ABH/sqlite"
    unzip -qj "$ABH/sqlite.zip" -d "$ABH/sqlite"
fi

# swift-nio und swift-nio-ssl haengen auf Darwin-Hosts ein Privacy-Manifest als Ressource an
# (`#if canImport(Darwin)` im Manifest wertet den Host aus, nicht das Ziel). Der erzeugte
# Ressourcen-Accessor importiert Foundation, und damit kaemen die volle Foundation und 34 MB
# ICU-Daten ins Binary (62 statt 18 MB). Abhilfe ohne Eingriff ins Repo: Gebaut wird in einer
# Kopie des Projekts unter .build/, deren Manifest auf Kopien der beiden Pakete in genau der
# aufgeloesten Version zeigt, in denen nur dieser Schalter aus ist.
PROJEKT=$ABH/projekt
mkdir -p "$PROJEKT" "$ABH/patch"
rsync -a --delete --exclude .build Sources Tests FilmhortKern FilmhortProtokoll FilmhortMCP Package.swift Package.resolved "$PROJEKT/"
for PAKET in swift-nio swift-nio-ssl; do
    REV=$(python3 -I -c 'import json,sys; d=json.load(open("Package.resolved")); print([p["state"]["revision"] for p in d["pins"] if p["identity"]==sys.argv[1]][0])' $PAKET)
    ZIEL=$ABH/patch/$PAKET
    if [ "$(git -C "$ZIEL" rev-parse HEAD 2>/dev/null)" != "$REV" ]; then
        rm -rf "$ZIEL"
        git clone -q "https://github.com/apple/$PAKET.git" "$ZIEL"
        git -C "$ZIEL" -c advice.detachedHead=false checkout -q "$REV"
    fi
    git -C "$ZIEL" checkout -q -- Package.swift
    sed_i 's/^let includePrivacyManifest = true$/let includePrivacyManifest = false/' "$ZIEL/Package.swift"
    grep -q '^let includePrivacyManifest = false$' "$ZIEL/Package.swift" || { echo "Schalter in $PAKET nicht gefunden" >&2; exit 1; }
    sed_i "s|.package(url: \"https://github.com/apple/$PAKET.git\", from: \"[0-9.]*\")|.package(path: \"$ZIEL\")|" "$PROJEKT/Package.swift"
    grep -q "package(path: \"$ZIEL\")" "$PROJEKT/Package.swift" || { echo "Abhaengigkeit $PAKET nicht umgelenkt" >&2; exit 1; }
done
cd "$PROJEKT"

DIST=$OLDPWD/dist
mkdir -p "$DIST"
for ARCH in "${ARCHS[@]}"; do
    echo "== $ARCH"
    SYSROOT=$SYSROOT_BASIS/$ARCH
    LIB=$ABH/$ARCH
    if [ ! -f "$LIB/libsqlite3.a" ]; then
        mkdir -p "$LIB"
        "$CLANG" --target=$ARCH-unknown-linux-musl --sysroot="$SYSROOT" -O2 -fPIC \
            -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DQS=0 -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 \
            -c "$ABH/sqlite/sqlite3.c" -o "$LIB/sqlite3.o"
        "$AR" rcs "$LIB/libsqlite3.a" "$LIB/sqlite3.o"
    fi
    START=$(date +%s)
    "$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux \
        --product cinevia-server -Xcc -I"$ABH/sqlite" -Xlinker -L"$LIB"
    ENDE=$(date +%s)
    BIN=$("$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --show-bin-path)/cinevia-server
    cp "$BIN" "$DIST/cinevia-server-linux-$ARCH.debug"
    "$OBJCOPY" --strip-all "$BIN" "$DIST/cinevia-server-linux-$ARCH"
    (cd "$DIST" && summe cinevia-server-linux-$ARCH > cinevia-server-linux-$ARCH.sha256)
    echo "Bauzeit $ARCH: $((ENDE - START)) s"
    ls -l "$DIST/cinevia-server-linux-$ARCH" "$DIST/cinevia-server-linux-$ARCH.debug"

    # Umwandler (optional, ton_umwandeln mit ffmpeg): braucht Process und damit die volle Foundation.
    "$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --product cinevia-umwandler
    UMW=$("$SWIFT" build -c release --swift-sdk $ARCH-swift-linux-musl --scratch-path .build/linux --show-bin-path)/cinevia-umwandler
    "$OBJCOPY" --strip-all "$UMW" "$DIST/cinevia-umwandler-linux-$ARCH"
    (cd "$DIST" && summe cinevia-umwandler-linux-$ARCH > cinevia-umwandler-linux-$ARCH.sha256)
    ls -l "$DIST/cinevia-umwandler-linux-$ARCH"
done

# Browser-Client fuer GET /web/ (neben das Programm oder nach <daten>/web legen), ohne Tests und Werkzeuge
WEB=$OLDPWD/clients/referenz-web
rm -rf "$DIST/web" && mkdir -p "$DIST/web"
(cd "$WEB" && find . -type f ! -path './test/*' ! -path './werkzeuge/*' ! -name LIESMICH.md ! -name '.*' | while read -r f; do
    mkdir -p "$DIST/web/$(dirname "$f")" && cp "$f" "$DIST/web/$f"
done)
(cd "$DIST" && find web -type f | sort | while IFS= read -r f; do summe "$f"; done > web.sha256)
echo "Web-Client: $(find "$DIST/web" -type f | wc -l | tr -d ' ') Dateien"

# Lizenzen, Betriebsskripte und Doku neben die Binaries: ein entpacktes Archiv ist damit mit
# ./install.sh bzw. ./installieren.sh installierbar (docs/installation.md). Je Architektur ein Archiv, dazu
# SHA256SUMS; install.sh liegt zusaetzlich einzeln daneben (fuer curl ... | sudo bash).
REPO=$OLDPWD
VERSION=$(sed -n 's/^ *static let nummer = "\(.*\)"$/\1/p' "$REPO/Sources/filmhort-server/Version.swift")
[ -n "$VERSION" ] || { echo "Version nicht gefunden (Version.swift)" >&2; exit 1; }
cp "$REPO/LICENSE" "$REPO/NOTICE" "$REPO/THIRD-PARTY-NOTICES.md" "$REPO/docs/betrieb.md" "$DIST/"
cp "$REPO/install.sh" "$REPO/scripts/installieren.sh" "$REPO/scripts/aktualisieren.sh" "$DIST/"
rm -rf "$DIST/linux" && mkdir -p "$DIST/linux" && cp "$REPO"/scripts/linux/*.sh "$REPO"/scripts/linux/*.service "$REPO"/scripts/linux/*.path "$DIST/linux/"
# Archive frueherer Versionen weg, sonst stehen sie mit in SHA256SUMS
rm -f "$DIST"/cinevia-[0-9]*-linux-*.tar.gz "$DIST"/filmhort-[0-9]*-linux-*.tar.gz "$DIST"/cinevia_*.deb
for ARCH in "${ARCHS[@]}"; do
    NAME=cinevia-$VERSION-linux-$ARCH
    if tar --version 2>/dev/null | grep -q GNU; then BESITZ="--owner=0 --group=0 --numeric-owner"; else BESITZ="--uid 0 --gid 0 --uname root --gname root"; fi
    # shellcheck disable=SC2046,SC2086
    (cd "$DIST" && COPYFILE_DISABLE=1 tar -czf "$NAME.tar.gz" $BESITZ \
        "$(tar_praefix "$NAME")" \
        cinevia-server-linux-$ARCH cinevia-server-linux-$ARCH.sha256 \
        cinevia-umwandler-linux-$ARCH cinevia-umwandler-linux-$ARCH.sha256 \
        web web.sha256 linux install.sh installieren.sh aktualisieren.sh betrieb.md LICENSE NOTICE THIRD-PARTY-NOTICES.md)
    ls -l "$DIST/$NAME.tar.gz"
    # Debian-Paket aus demselben Archiv (arm64/amd64; postinst ruft installieren.sh bzw. aktualisieren.sh)
    python3 -I "$REPO/scripts/linux/baue-deb.py" "$DIST/$NAME.tar.gz"
done
(cd "$DIST" && summe cinevia-*-linux-* cinevia_*.deb install.sh 2>/dev/null | grep -v -e '\.debug$' -e '\.sha256$' > SHA256SUMS)
echo "Version $VERSION, Pruefsummen in dist/SHA256SUMS"
