# syntax=docker/dockerfile:1
#
# Beispielserver (FilmhortMCP, REST-Schicht der Stufen A bis C) und Konformitaetspruefung
# (protokoll-pruefen) in einem Image, dazu die synthetischen Testmedien (pruefen/testmedien.sh) unter
# /testmedien. Dreistufig: die Medien erzeugt ffmpeg in einer eigenen Stufe (ffmpeg kommt nicht ins
# Image), gebaut wird mit dem vollen Swift-Image, zur Laufzeit liegt nur Ubuntu mit libcurl darunter
# (die Swift-Bibliotheken sind statisch gelinkt).
#
# Kontext ist die Wurzel des Repos (die Pakete verweisen mit ../ aufeinander):
#
#   docker build -f pruefen/Dockerfile -t protokoll-pruefen .
#   docker build -f pruefen/Dockerfile --build-arg TESTEN=1 -t protokoll-pruefen .   # mit swift test
#
# Aufrufe in pruefen/LIESMICH.md (Abschnitt "Container").

ARG SWIFT_TAG=6.4.2-noble

# Testmedien: erzeugen und gleich gegen die Sollwerte pruefen (bricht den Bau bei Abweichung ab).
# Die Sollwerte im Repo sind mit Homebrews ffmpeg erzeugt; Zeitstempel der M2TS-Clips koennen mit
# einer anderen ffmpeg-Version abweichen, deshalb schreibt diese Stufe sie neu.
FROM ubuntu:24.04 AS medien
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg python3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /quelle/pruefen
COPY pruefen/testmedien.sh ./
COPY pruefen/werkzeuge/ werkzeuge/
RUN ./testmedien.sh --ziel /testmedien

FROM swift:${SWIFT_TAG} AS bau
ARG TESTEN=0
WORKDIR /quelle
# Nur die drei Pakete; .build, Berichte und erzeugte Medien haelt Dockerfile.dockerignore heraus.
COPY FilmhortProtokoll/ FilmhortProtokoll/
COPY FilmhortMCP/ FilmhortMCP/
COPY pruefen/ pruefen/
# Fuer den Test BeispielserverTests.bestehtMitTestmedien (laeuft nur, wenn die Medien da sind).
COPY --from=medien /testmedien/ pruefen/testmedien/
RUN if [ "$TESTEN" = 1 ]; then \
        (cd FilmhortProtokoll && swift test) && \
        (cd FilmhortMCP && swift test) && \
        (cd pruefen && swift test); \
    fi
RUN cd FilmhortMCP && swift build -c release --static-swift-stdlib --product mcp-beispielserver
RUN cd pruefen && swift build -c release --static-swift-stdlib --product protokoll-pruefen
RUN mkdir -p /aus \
 && cp FilmhortMCP/.build/release/mcp-beispielserver pruefen/.build/release/protokoll-pruefen /aus/ \
 && strip /aus/mcp-beispielserver /aus/protokoll-pruefen

FROM ubuntu:24.04
# FoundationNetworking (URLSession) braucht libcurl auch bei statisch gelinkter Swift-Laufzeit.
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcurl4t64 ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --create-home --home-dir /pruefung pruefung \
 && mkdir -p /berichte && chown pruefung /berichte
COPY --from=bau /aus/ /usr/local/bin/
COPY --from=medien /testmedien/ /testmedien/
COPY pruefen/docker/selbsttest.sh /usr/local/bin/selbsttest
# Bricht den Bau ab, wenn eine Bibliothek fehlt (--hilfe endet mit 2 bzw. 0).
RUN protokoll-pruefen --hilfe > /dev/null || [ $? -eq 2 ]; mcp-beispielserver --hilfe > /dev/null
USER pruefung
WORKDIR /pruefung
VOLUME /berichte
EXPOSE 8799
# Ohne Argumente: Beispielserver mit den Testmedien starten und Stufe C samt S40 dagegen pruefen.
CMD ["selbsttest"]
