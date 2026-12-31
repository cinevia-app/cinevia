# Cinevia

[English](README.md)

**Deine Filme gehören dir.** Cinevia spielt deine Filme, Blu-ray- und DVD-Sicherungen unverändert in voller
Qualität auf Apple TV, iPhone, iPad und Mac ab. Dahinter steht ein offener Medienserver für Raspberry Pi und
Linux, der alles katalogisiert. Kein Konto, kein Abo, keine Telemetrie; der Server wandelt nie um, ein Pi reicht.

**[Apps für Apple TV (tvOS 18), iPhone (iOS 18), iPad (iPadOS 18) und Mac (macOS 15)](https://github.com/cinevia-app/cinevia-apple/blob/main/README.de.md)**

- **Installieren:** [docs/installation.de.md](docs/installation.de.md). Kurz:
  `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash -s -- --source /srv/filme`.
  Oder sag deiner KI: *„Installiere Cinevia auf meinem Raspberry Pi.“*
- **Hilfe:** [Support-Seite](https://juergenkoller.software/cinevia/support/) mit „Server einrichten“ und
  „Gerät koppeln“. Den Code zum Koppeln zeigt der Server: `https://<rechner>:8443/web/#/pairing` oder
  `sudo cinevia-server pairing show`.
- **MCP:** Wer einen KI-Assistenten anbindet, bekommt Hilfe bei Installation, Betrieb, Fehlerberichten und
  beim Mitentwickeln ([docs/mcp-getting-started.md](docs/mcp-getting-started.md), englisch); Einstieg mit dem
  Prompt `cinevia_introduction`. Schon vor der Installation hilft der lokale MCP-Server
  [cinevia-setup](https://github.com/cinevia-app/cinevia-setup) (`npx -y github:cinevia-app/cinevia-setup`).
  Ohne Assistent geht alles genauso.
  Was die KI selbst macht und was du: [Schnelleinstieg mit deiner KI](https://cinevia-app.github.io/schnelleinstieg/).
- **Apps:** Quellcode frei ([cinevia-apple](https://github.com/cinevia-app/cinevia-apple)); wer nicht
  selbst bauen will, kauft die App für 4,99 € im App Store, ohne Abo und ohne In-App-Käufe.
- **Mitmachen:** [CONTRIBUTING.md](CONTRIBUTING.md). Fragen gern auf Deutsch; Code, Kommentare, Doku und
  Commit-Nachrichten im Projekt sind englisch.
- **Lizenz:** Apache-2.0. Herausgeber: Jürgen Koller Software GmbH, Impressum unter
  <https://juergenkoller.software>.
