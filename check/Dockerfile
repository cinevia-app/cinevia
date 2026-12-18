# syntax=docker/dockerfile:1
#
# Example server (CineviaMCP, REST layer for levels A to C) and conformance check (proto-check) in one
# image, plus the synthetic test media (check/test-media.sh) under /test-media. Three stages: ffmpeg
# generates the media in a stage of its own (ffmpeg does not go into the image), the build uses the full
# Swift image, and at runtime only Ubuntu with libcurl sits underneath (the Swift libraries are linked
# statically).
#
# The context is the repository root (the packages refer to each other with ../):
#
#   docker build -f check/Dockerfile -t proto-check .
#   docker build -f check/Dockerfile --build-arg TEST=1 -t proto-check .   # with swift test
#
# Usage in check/README.md (section "Container").

ARG SWIFT_TAG=6.4.2-noble

# Test media: generate them and verify them against the expected values right away (a mismatch fails
# the build). The expected values in the repository were generated with Homebrew's ffmpeg; timestamps of
# the M2TS clips can differ with another ffmpeg version, so this stage rewrites them.
FROM ubuntu:24.04 AS media
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg python3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src/check
COPY check/test-media.sh ./
COPY check/tools/ tools/
RUN ./test-media.sh --target /test-media

FROM swift:${SWIFT_TAG} AS build
ARG TEST=0
WORKDIR /src
# Only the three packages; Dockerfile.dockerignore keeps out .build, reports and generated media.
COPY CineviaProtocol/ CineviaProtocol/
COPY CineviaMCP/ CineviaMCP/
COPY check/ check/
# For the test ExampleServerTests with test media (runs only when the media are present).
COPY --from=media /test-media/ check/test-media/
RUN if [ "$TEST" = 1 ]; then \
        (cd CineviaProtocol && swift test) && \
        (cd CineviaMCP && swift test) && \
        (cd check && swift test); \
    fi
RUN cd CineviaMCP && swift build -c release --static-swift-stdlib --product mcp-example-server
RUN cd check && swift build -c release --static-swift-stdlib --product proto-check
RUN mkdir -p /out \
 && cp CineviaMCP/.build/release/mcp-example-server check/.build/release/proto-check /out/ \
 && strip /out/mcp-example-server /out/proto-check

FROM ubuntu:24.04
# FoundationNetworking (URLSession) needs libcurl even with a statically linked Swift runtime.
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcurl4t64 ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --create-home --home-dir /check check \
 && mkdir -p /reports && chown check /reports
COPY --from=build /out/ /usr/local/bin/
COPY --from=media /test-media/ /test-media/
COPY check/docker/self-test.sh /usr/local/bin/self-test
# Fails the build if a library is missing (--help exits with 2 or 0).
RUN proto-check --help > /dev/null || [ $? -eq 2 ]; mcp-example-server --help > /dev/null
USER check
WORKDIR /check
VOLUME /reports
EXPOSE 8799
# Without arguments: start the example server with the test media and check it at level C including S40.
CMD ["self-test"]
