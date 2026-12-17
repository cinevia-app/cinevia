# Cinevia

Offener Mediathek-Server fuer Raspberry Pi und Linux (arm64, x86_64) mit offenem Protokoll, dazu
der Disc-Kern (UDF 2.50, ISO 9660, MPLS/CLPI, IFO, Matroska, MPEG-TS/PS) und der optionale Umwandler.
Der Server dekodiert und transkodiert nie Bild oder Ton (einzige Ausnahme: Bilduntertitel als PNG fuer
Clients ohne PGS/VobSub): Katalog, Zuordnung, API, MCP, Auslieferung per HTTP Range.
Die Apple-App liegt getrennt in `filmhort-app`. Bis Dezember 2026 hiess der Server Filmhort; Installationen ziehen beim
Aktualisieren um (`docs/installation.md`).

Name Cinevia seit 14.12.2026 (Owner; vorher Arbeitstitel Filmhort). Analyse und Architektur: `docs/analyse.md` (Abschnitte 3, 5, 7, 9, 12).
Englische Fassung fuer die Veroeffentlichung: `README.md`; dazu `CONTRIBUTING.md`, `SECURITY.md`,
`CHANGELOG.md`, `NOTICE` und `THIRD-PARTY-NOTICES.md` (Lizenzen des Fremdcodes in den Binaries).
Installieren, Betreiben, Aktualisieren (systemd, Pi, Docker): `docs/betrieb.md`.

## Schnellstart

    scripts/baue-linux.sh                                  # oder das Release-Archiv fuer den Pi nehmen
    sudo scripts/installieren.sh --quelle /mnt/filme       # prueft Pruefsummen, installiert, startet
    journalctl -u cinevia-server -n 20                    # Fingerabdruck des Schluessels
    sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name ich \
        --rechte lesen,abspielen,steuern,pflegen,verwalten # Token (wird einmal angezeigt)
    curl -sk -H "Authorization: Bearer mh1_..." https://pi.local:8443/api/v1/titel | head
    # oder ein Geraet koppeln (Code im Log); Browser-Client: https://pi.local:8443/web/

Version 1.0.0 (noch nicht veroeffentlicht, bis Sitzung 78 als 0.3.0 vorbereitet; Entwurf der Release-Notes
in `docs/release-0.3.0.md`),
Aenderungen in `CHANGELOG.md`; Betrieb unter Last und
Speicherbedarf: `docs/server.md`, Abschnitt "Betrieb unter Last".

## Aufbau

    Package.swift          SwiftPM: FilmhortKern (Bibliothek), cinevia-server (ausfuehrbar), cinevia-umwandler (optional, Linux und macOS), Tests
    protokoll/             OpenAPI 3.1, MCP-Tools, Konformitaet fuer Fremd-Clients
    FilmhortMCP/           MCP-Server-Kern (JSON-RPC 2.0, Streamable HTTP), eigenes Paket
    scripts/baue-linux.sh  statische Linux-Binaries ueber das Static Linux SDK (docs/spike-6-pi.md)
    scripts/installieren.sh, aktualisieren.sh, linux/   systemd-Dienste, Update mit Pruefsumme (docs/betrieb.md)
    Dockerfile, Dockerfile.dist, docker-compose.yml       Container (docs/betrieb.md Abschnitt 5)
    dist/                  statische Linux-Binaries (aarch64, x86_64), nicht eingecheckt
    docs/                  Analyse, Spike-Ergebnisse, Server-Schnittstellen (docs/server.md), offene Fragen (docs/offen.md),
                           Umwandler mit Bewegungsglaettung (docs/umwandler.md)

## Regeln

- Keine Fremdpakete ausser swift-nio, swift-nio-ssl, swift-log, swift-argument-parser; SQLite aus dem System.
- Deutsch in Doku, Commits und Bezeichnern der Fachlichkeit (Titel, Quelle, Zuordnung), Englisch nur, wo Swift/Apple es vorgibt.
- Kleine Commits. Sitzungen tragen sich mit `~/.claude/bin/sitzung` in SITZUNGEN.md ein.
- Lizenz: Apache-2.0 (entschieden 08.11.2026, Datei `LICENSE`; Begruendung in docs/analyse.md Abschnitt 10). Oeffentlich
  als `cinevia` unter der GitHub-Organisation `cinevia-app` (Owner 14.12.2026; der Export mit frischer Historie kommt
  aus ~/Projekte/oeffentlich, interne Dateien: `docs/intern-dateien.md`).
- Der Name steht in `Produkt.swift` (Ausgaben, Bonjour-Dienst, Konfigurationspfade), in den Produktnamen von
  Package.swift, in den Units und Skripten. Die Swift-Module heissen weiter `Filmhort*` (die App bindet sie als
  Submodul beim Namen ein); was Clients, Signaturen oder Messreihen am alten Namen erkennen, bleibt (Produkt.swift).

## Bauen und Testen

    swift build && swift test               # macOS; Tests gegen ~/Testdaten laufen nur, wenn Abbilder dort liegen
    scripts/baue-linux.sh                   # dist/: Binaries, Archive cinevia-<version>-linux-<arch>.tar.gz, SHA256SUMS
    scripts/pruefe-betrieb.sh               # Installations- und Update-Skripte ohne root pruefen
    .build/debug/cinevia-server --quelle ~/Filme            # Start, Fingerabdruck auf stdout
    .build/debug/cinevia-server token anlegen --name ich --rechte lesen,abspielen,verwalten   # Token, docs/server.md
    .build/debug/cinevia-server abbild disc.img --strikt    # Disc-Abbild untersuchen

Unter Linux (getestet: Ubuntu 24.04 arm64, Swift 6.4.2) kommt SQLite vom System, und die Medientests
brauchen ffmpeg und ffprobe: `sudo apt install libsqlite3-dev ffmpeg`. `scripts/baue-linux.sh` braucht auch
unter Linux das Static Linux SDK (`swift sdk install ...`, gleiche Fassung wie die Toolchain), denn die
ausgelieferten Binaries sind statisch gegen musl gebaut.
