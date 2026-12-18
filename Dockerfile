# syntax=docker/dockerfile:1
#
# Server (and with --target converter the converter) from source. Multi-stage: built in the full Swift image
# with a statically linked Swift runtime; at runtime only Ubuntu with libsqlite3 sits underneath. Data
# (catalog, tokens, certificate, configuration.json) in the volume /data, films as a bind mount (e.g. /films).
# Description and invocations: docs/operations.md, section Docker.
#
#   docker build -t cinevia-server .
#   docker build --target converter -t cinevia-converter .
#   docker run -d --name cinevia -p 8443:8443 -v cinevia-data:/data -v /srv/films:/films:ro \
#       cinevia-server start --data /data --source /films
#
# Ready-made static binaries instead of a build: Dockerfile.dist (needs a built dist/, which is not in
# Git) or Dockerfile.archive (takes a release archive as a build argument).

ARG SWIFT_TAG=6.4.2-noble
ARG UBUNTU_TAG=24.04

FROM swift:${SWIFT_TAG} AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-dev \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /source
# The packages refer to each other with path:; Dockerfile.dockerignore keeps .build and dist out.
COPY Package.swift Package.resolved ./
COPY CineviaCore/ CineviaCore/
COPY CineviaProtocol/ CineviaProtocol/
COPY CineviaMCP/ CineviaMCP/
COPY Sources/ Sources/
COPY Tests/ Tests/
RUN --mount=type=cache,target=/source/.build \
    swift build -c release --static-swift-stdlib --product cinevia-server \
 && swift build -c release --static-swift-stdlib --product cinevia-converter \
 && mkdir -p /output \
 && cp "$(swift build -c release --show-bin-path)/cinevia-server" "$(swift build -c release --show-bin-path)/cinevia-converter" /output/ \
 && strip /output/cinevia-server /output/cinevia-converter
# Browser client without tests and tools (like scripts/build-linux.sh)
COPY clients/reference-web/ /web-source/
RUN mkdir -p /output/web \
 && cd /web-source \
 && find . -type f ! -path './test/*' ! -path './tools/*' ! -name README.md ! -name '.*' \
        -exec sh -c 'mkdir -p "/output/web/$(dirname "$1")" && cp "$1" "/output/web/$1"' _ {} \;

# ---------------------------------------------------------------- Converter (convert_audio with ffmpeg)
FROM ubuntu:${UBUNTU_TAG} AS converter
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg curl ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system --gid 10002 converter \
 && useradd --system --uid 10002 --gid converter --home-dir /work --no-create-home --shell /usr/sbin/nologin converter \
 && mkdir -p /work && chown converter:converter /work
COPY --from=build /output/cinevia-converter /opt/cinevia/cinevia-converter
COPY LICENSE NOTICE THIRD-PARTY-NOTICES.md /opt/cinevia/
USER converter
VOLUME ["/work"]
ENTRYPOINT ["/opt/cinevia/cinevia-converter"]
CMD ["serve", "--help"]

# ---------------------------------------------------------------- Server (last stage: without --target)
FROM ubuntu:${UBUNTU_TAG} AS server
# Entry in the official MCP Registry (server.json): proof of ownership of the image
LABEL io.modelcontextprotocol.server.name="io.github.cinevia-app/cinevia"
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-0 ca-certificates tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system --gid 10001 cinevia \
 && useradd --system --uid 10001 --gid cinevia --home-dir /data --no-create-home --shell /usr/sbin/nologin cinevia \
 && mkdir -p /data && chown cinevia:cinevia /data && chmod 0750 /data
# web/ next to the program: the server finds it without webFolder (Configuration.swift)
COPY --from=build /output/cinevia-server /opt/cinevia/cinevia-server
COPY --from=build /output/web/ /opt/cinevia/web/
COPY LICENSE NOTICE THIRD-PARTY-NOTICES.md /opt/cinevia/
ENV PATH=/opt/cinevia:$PATH
USER cinevia
VOLUME ["/data"]
EXPOSE 8443/tcp
# SIGTERM (docker stop): Bonjour goodbye, then exit
STOPSIGNAL SIGTERM
# GET /api/v2/health (port 8443 with TLS); with --port/--without-tls adjust via --health-cmd
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
    CMD ["/opt/cinevia/cinevia-server", "health"]
ENTRYPOINT ["/opt/cinevia/cinevia-server"]
CMD ["start", "--data", "/data"]
