# MCP-Verzeichnisse: Eintraege fuer Cinevia (Stand 17.12.2026, Auftrag Server 87)

Fertige Texte, damit der Owner-Vertreter nach dem oeffentlichen Start (GitHub-Repo `cinevia-app/cinevia` oeffentlich,
Release 1.0.0 mit Image `ghcr.io/cinevia-app/cinevia-server:1.0.0`) nur noch eintraegt. **Nichts davon ist schon
eingetragen**; diese Sitzung hat nichts nach aussen geschickt. Formate am 17.12.2026 auf den Seiten der Verzeichnisse
nachgesehen; vor dem Eintragen kurz gegenpruefen.

## Reihenfolge

1. **Offizielle MCP Registry** (`server.json` im Repo). Andere Verzeichnisse (PulseMCP ausdruecklich) uebernehmen von
   dort.
2. **Glama** (Voraussetzung fuer awesome-mcp-servers: dort wird ein Rueckverweis auf den Glama-Eintrag verlangt).
3. **awesome-mcp-servers** (Pull Request).
4. **Smithery**, **mcp.so**, **PulseMCP** je nach Lage unten.

## Gemeinsame Texte

| | Deutsch | English |
|---|---|---|
| Name | Cinevia | Cinevia |
| Kurztext (max. 100 Zeichen) | Eigene Film-Mediathek im Heimnetz: suchen, zuordnen, einrichten, Fehler finden per MCP | Self-hosted film library on your home network: search, matching, converter jobs, setup and diagnosis |
| Langtext | Cinevia ist ein offener Mediathek-Server fuer Raspberry Pi und Linux. Er katalogisiert Filme, Serien, Blu-ray- und DVD-Sicherungen und liefert sie unveraendert an die Cinevia-App (Apple TV, iPhone, iPad, Mac). Ueber MCP kann eine KI im Katalog suchen, Zuordnungen pruefen, Auftraege fuer den Umwandler anlegen, Einstellungen aendern, nach Aktualisierungen sehen und Probleme untersuchen. Einstieg: Werkzeug `zustand`, Prompts `cinevia_einfuehrung` und `cinevia_fehlersuche`, Hilfe als Ressourcen `cinevia://hilfe/{thema}`. Der Server laeuft im eigenen Heimnetz (Streamable HTTP mit Bearer-Token), kein Cloud-Dienst, keine Telemetrie. | Cinevia is an open media library server for the Raspberry Pi and Linux. It catalogues films, series, Blu-ray and DVD backups and serves them unchanged to the Cinevia app (Apple TV, iPhone, iPad, Mac). Over MCP an AI assistant can search the catalogue, review matches, queue converter jobs, change settings, check for updates and diagnose problems. Start with the tool `zustand`, the prompts `cinevia_einfuehrung` and `cinevia_fehlersuche`, and the help resources `cinevia://hilfe/{thema}`. The server runs on your own home network (Streamable HTTP with a bearer token): no cloud service, no telemetry. |
| Repository | https://github.com/cinevia-app/cinevia | |
| Lizenz | Apache-2.0 (`LICENSE`) | Apache-2.0 |
| Transport | Streamable HTTP, `https://<rechner>:8443/mcp`, `Authorization: Bearer <token>` | |
| Installation | `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh \| sudo bash` oder `.deb` oder Docker (`compose.beispiel.yml`) | |
| Schlagworte | media server, home server, raspberry pi, self-hosted, film library, blu-ray, apple tv, swift | |

Anbinden (fuer Texte, die eine Konfiguration zeigen):

```bash
claude mcp add --transport http cinevia https://<rechner>:8443/mcp --header "Authorization: Bearer <token>"
```

```json
{ "mcpServers": { "cinevia": { "type": "http", "url": "https://cinevia.local:8443/mcp",
  "headers": { "Authorization": "Bearer <token>" } } } }
```

Wichtig fuer jede Beschreibung: **lokaler Server im Heimnetz**. Es gibt keine oeffentliche Adresse; der Server hat ein
selbst erzeugtes Zertifikat. Nirgends eine echte Adresse, einen Rechnernamen oder ein Token eintragen.

## 1. Offizielle MCP Registry (registry.modelcontextprotocol.io)

Datei: `server.json` im Wurzelverzeichnis (Schema `2025-12-11`, gegen das echte Schema geprueft: 0 Fehler;
`RegistryTests` haelt Version, Image und Grenzen fest). Inhalt:

- `name` `io.github.cinevia-app/cinevia`, `title` Cinevia, `description` englisch (genau 100 Zeichen, die Grenze);
  Deutsch und Englisch ausfuehrlich in `_meta` unter `io.modelcontextprotocol.registry/publisher-provided`
  (`app.cinevia/beschreibung`, `app.cinevia/hinweis`; unter 4 KB).
- `remotes`: `streamable-http`, URL-Vorlage `https://{rechner}:8443/mcp` mit Variable `rechner` (Hinweis "lokaler
  Server im Heimnetz"), Kopfzeile `Authorization: Bearer {token}` (geheim).
- `packages`: OCI `ghcr.io/cinevia-app/cinevia-server:1.0.0`, Transport `streamable-http` an
  `https://localhost:8443/mcp`, Docker-Argumente wie `compose.beispiel.yml`. Der Besitznachweis ist das Label
  `io.modelcontextprotocol.server.name="io.github.cinevia-app/cinevia"`, das beide Dockerfiles jetzt setzen; das
  veroeffentlichte Image muss also aus diesem Stand gebaut sein.

Eintragen:

```bash
# mcp-publisher: https://github.com/modelcontextprotocol/registry (Releases)
mcp-publisher validate              # im Repo, prueft server.json
mcp-publisher login github          # siehe Hinweis Organisation
mcp-publisher publish
```

- **Organisation:** `io.github.cinevia-app/*` darf nur veroeffentlichen, wer **Owner** der Organisation
  `cinevia-app` ist. Die interaktive Anmeldung (`login github`) kann laut Registry derzeit nicht fuer Organisationen
  veroeffentlichen; Wege: GitHub Actions mit OIDC oder ein Personal Access Token (classic mit `read:org`, fein
  granuliert mit Organisation > Members > Read-only): `mcp-publisher login github --token <PAT>`.
- **Offener Punkt:** Die Registry verlangt fuer `remotes`, dass der Server unter der URL **oeffentlich erreichbar**
  ist. Cinevia ist es absichtlich nicht. Gepruefte Eigentuemerschaft gilt nur dem Namensraum, nicht der URL; der
  Eintrag sollte also durchgehen. Lehnt die Registry ihn ab oder beanstandet ihn spaeter: `remotes` aus `server.json`
  streichen, das OCI-Paket genuegt als Installationsweg (dann `version` gleich lassen, neu veroeffentlichen geht nur
  mit neuer Version).
- **Jede neue Fassung:** `version` und Image-Tag in `server.json` mit `Version.swift` anheben (der Test faellt sonst),
  nach dem Release `mcp-publisher publish`.

## 2. Glama (glama.ai/mcp/servers)

- Auf https://glama.ai/mcp/servers "Add Server", das GitHub-Repo angeben. Glama liest README und erzeugt eine Seite
  mit Werkzeugen und einer Qualitaetsnote; der Eintrag heisst dann `https://glama.ai/mcp/servers/cinevia-app/cinevia`.
- Texte: Kurztext und Langtext (englisch) oben, Kategorie **Multimedia** bzw. **Entertainment**, Schlagworte oben.
- Ob Glama eine Datei `glama.json` im Repo zum Beanspruchen erwartet, liess sich am 17.12. nicht nachlesen (keine Doku
  gefunden); beim Eintragen nachsehen, ggf. support@glama.ai.
- Danach das Abzeichen in README.md aufnehmen (Rueckverweis, den awesome-mcp-servers prueft):

```markdown
[![Cinevia MCP server](https://glama.ai/mcp/servers/cinevia-app/cinevia/badges/score.svg)](https://glama.ai/mcp/servers/cinevia-app/cinevia)
```

## 3. awesome-mcp-servers (github.com/punkpeye/awesome-mcp-servers)

Pull Request: Fork, Zweig `add-cinevia`, README.md ergaenzen, Commit `Add Cinevia server`. Voraussetzung: Glama-Eintrag
und Rueckverweis darauf (README-Abzeichen oben); im PR-Text den Glama-Link nennen.

- Kategorie: **Multimedia Process** (`#multimedia-process`), alphabetisch einordnen (unter "c").
- Zeichen: kein Zeichen fuer Swift in der Legende, also keins setzen (im PR erwaehnen: "written in Swift"); 🏠 (lokaler
  Dienst), 🐧 (Linux). Nicht 🍎/🪟: der Server laeuft auf Linux (am Mac nur zum Entwickeln).
- Zeile:

```markdown
- [cinevia-app/cinevia](https://github.com/cinevia-app/cinevia) [![cinevia-app/cinevia MCP server](https://glama.ai/mcp/servers/cinevia-app/cinevia/badges/score.svg)](https://glama.ai/mcp/servers/cinevia-app/cinevia) 🏠 🐧 - Self-hosted film library for Raspberry Pi and Linux: search the catalogue, review matches, queue audio/DVD conversions, set up, pair devices and diagnose problems over Streamable HTTP on your home network.
```

- PR-Titel: `Add Cinevia (self-hosted film library server)`; Text: zwei Saetze aus dem Langtext, Glama-Link, "written
  in Swift, runs as a single static binary on Linux".

## 4. Smithery (smithery.ai)

Die Doku (`smithery.ai/docs`) war am 17.12. nicht erreichbar (404). Smithery listet vor allem Server, die es selbst
startet oder die oeffentlich erreichbar sind; ein Server nur im Heimnetz passt dort schlecht. Vorgehen: beim Eintragen
pruefen, ob es eine Art "lokal / selbst gehostet" gibt. Wenn ja: Repo-URL, Kurztext, Langtext, Kategorie
**Media/Entertainment**, Konfiguration wie oben (URL und Token als Felder, Token geheim). Wenn nur oeffentliche URLs
gehen: auslassen.

## 5. mcp.so

Eintragen unter https://mcp.so/submit?type=server: Feld "Repository URL" (`https://github.com/cinevia-app/cinevia`)
und "Name" (`Cinevia`); Beschreibung und Installation liest mcp.so aus der README. **Kostet Geld** (Stand 17.12.:
"Standard Listing $69", "Launch Boost $99"). Entscheidung beim Owner; ohne sein Ja nicht eintragen.

## 6. PulseMCP

Nimmt derzeit **keine** Eintraege an (Seite vom 03.09.2026: "not accepting new MCP server ... submissions right now")
und empfiehlt die offizielle Registry, von der PulseMCP spaeter selbst uebernehmen will. Also: nichts tun ausser
Schritt 1; im Fruehjahr nachsehen.
