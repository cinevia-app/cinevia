# syntax=docker/dockerfile:1
#
# Server (und mit --target umwandler der Umwandler) aus den Quellen. Mehrstufig: gebaut wird im vollen
# Swift-Image mit statisch gelinkter Swift-Laufzeit, zur Laufzeit liegt nur Ubuntu mit libsqlite3
# darunter. Daten (Katalog, Tokens, Zertifikat, konfiguration.json) im Volume /daten, Filme als
# Bind-Mount (z. B. /filme). Beschreibung und Aufrufe: docs/betrieb.md, Abschnitt Docker.
#
#   docker build -t cinevia-server .
#   docker build --target umwandler -t cinevia-umwandler .
#   docker run -d --name cinevia -p 8443:8443 -v cinevia-daten:/daten -v /srv/filme:/filme:ro \
#       cinevia-server starten --daten /daten --quelle /filme
#
# Fertige statische Binaries statt eines Baus: Dockerfile.dist (braucht ein gebautes dist/, das nicht
# im Git liegt) oder Dockerfile.archiv (nimmt ein Release-Archiv als Build-Argument).

ARG SWIFT_TAG=6.4.2-noble
ARG UBUNTU_TAG=24.04

FROM swift:${SWIFT_TAG} AS bau
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-dev \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /quelle
# Die Pakete verweisen mit path: aufeinander; .build und dist haelt Dockerfile.dockerignore heraus.
COPY Package.swift Package.resolved ./
COPY FilmhortKern/ FilmhortKern/
COPY FilmhortProtokoll/ FilmhortProtokoll/
COPY FilmhortMCP/ FilmhortMCP/
COPY Sources/ Sources/
COPY Tests/ Tests/
RUN --mount=type=cache,target=/quelle/.build \
    swift build -c release --static-swift-stdlib --product cinevia-server \
 && swift build -c release --static-swift-stdlib --product cinevia-umwandler \
 && mkdir -p /ausgabe \
 && cp "$(swift build -c release --show-bin-path)/cinevia-server" "$(swift build -c release --show-bin-path)/cinevia-umwandler" /ausgabe/ \
 && strip /ausgabe/cinevia-server /ausgabe/cinevia-umwandler
# Browser-Client ohne Tests und Werkzeuge (wie scripts/baue-linux.sh)
COPY clients/referenz-web/ /web-quelle/
RUN mkdir -p /ausgabe/web \
 && cd /web-quelle \
 && find . -type f ! -path './test/*' ! -path './werkzeuge/*' ! -name LIESMICH.md ! -name '.*' \
        -exec sh -c 'mkdir -p "/ausgabe/web/$(dirname "$1")" && cp "$1" "/ausgabe/web/$1"' _ {} \;

# ---------------------------------------------------------------- Umwandler (ton_umwandeln mit ffmpeg)
FROM ubuntu:${UBUNTU_TAG} AS umwandler
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg curl ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system --gid 10002 umwandler \
 && useradd --system --uid 10002 --gid umwandler --home-dir /arbeit --no-create-home --shell /usr/sbin/nologin umwandler \
 && mkdir -p /arbeit && chown umwandler:umwandler /arbeit
COPY --from=bau /ausgabe/cinevia-umwandler /opt/cinevia/cinevia-umwandler
COPY LICENSE NOTICE THIRD-PARTY-NOTICES.md /opt/cinevia/
USER umwandler
VOLUME ["/arbeit"]
ENTRYPOINT ["/opt/cinevia/cinevia-umwandler"]
CMD ["dienen", "--help"]

# ---------------------------------------------------------------- Server (letzte Stufe: ohne --target)
FROM ubuntu:${UBUNTU_TAG} AS server
# Eintrag in der offiziellen MCP Registry (server.json): Besitznachweis des Images
LABEL io.modelcontextprotocol.server.name="io.github.cinevia-app/cinevia"
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-0 ca-certificates tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system --gid 10001 cinevia \
 && useradd --system --uid 10001 --gid cinevia --home-dir /daten --no-create-home --shell /usr/sbin/nologin cinevia \
 && mkdir -p /daten && chown cinevia:cinevia /daten && chmod 0750 /daten
# web/ neben dem Programm: der Server findet es ohne webOrdner (Konfiguration.swift)
COPY --from=bau /ausgabe/cinevia-server /opt/cinevia/cinevia-server
COPY --from=bau /ausgabe/web/ /opt/cinevia/web/
COPY LICENSE NOTICE THIRD-PARTY-NOTICES.md /opt/cinevia/
ENV PATH=/opt/cinevia:$PATH
USER cinevia
VOLUME ["/daten"]
EXPOSE 8443/tcp
# SIGTERM (docker stop): Bonjour-Abschied, dann Ende
STOPSIGNAL SIGTERM
# GET /api/v1/gesundheit (Port 8443 mit TLS); bei --port/--ohne-tls mit --health-cmd anpassen
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
    CMD ["/opt/cinevia/cinevia-server", "gesundheit"]
ENTRYPOINT ["/opt/cinevia/cinevia-server"]
CMD ["starten", "--daten", "/daten"]
