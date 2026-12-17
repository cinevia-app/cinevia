# Cinevia per KI: Einstieg mit MCP (Stand 17.12.2026)

Cinevia laesst sich ganz ueber eine KI bedienen, die MCP spricht (Claude, Codex, Copilot und andere): erklaeren lassen,
einrichten, Geraete koppeln, Filme suchen und zuordnen, Ton umwandeln, Fehler finden. Technische Beschreibung:
[protokoll/mcp.md](../protokoll/mcp.md), Abschnitt 2.3. Eintraege in MCP-Verzeichnissen:
[mcp-verzeichnisse.md](mcp-verzeichnisse.md).

## 1. Verbinden

Der MCP-Server ist Teil von Cinevia und laeuft auf deinem Rechner im Heimnetz unter `https://<rechner>:8443/mcp`. Er
braucht ein **Token**:

- im Browser: `https://<rechner>.local:8443/web/`, Verwaltung, Tokens; Rechte `lesen` (reicht zum Kennenlernen),
  `pflegen` (Zuordnungen, Auftraege), `verwalten` (Diagnose, Einstellungen, Aktualisierung);
- oder am Rechner: `sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name KI --rechte lesen,verwalten`.

```bash
claude mcp add --transport http cinevia https://<rechner>:8443/mcp --header "Authorization: Bearer <token>"
```

Andere Clients: Typ "HTTP" bzw. "Streamable HTTP", dieselbe Adresse und Kopfzeile. Der Server hat ein selbst
erzeugtes Zertifikat; manche Clients wollen es einmal bestaetigt haben.

## 2. Loslegen

Am einfachsten waehlst du im Client den **Prompt `cinevia_einfuehrung`** (in Claude Code: `/mcp__cinevia__cinevia_einfuehrung`).
Die KI erklaert dann, was Cinevia ist, liest den Zustand deines Servers und schlaegt die naechsten Schritte vor, einen
nach dem anderen. Oder einfach fragen: "Was ist der Stand meines Cinevia-Servers?"

| Was | Wofuer |
|---|---|
| Werkzeug `zustand` | Ueberblick: Version, eingerichtet?, Quellen, Zahl der Titel, was zu pruefen ist, wartende Geraete (ohne Code), Begleitton, offene Hinweise und **naechste Schritte**. Recht `lesen`. |
| Prompt `cinevia_einfuehrung` | Gefuehrte Einfuehrung mit dem aktuellen Zustand. Argument `sprache` (de/en). |
| Prompt `cinevia_fehlersuche` | Gefuehrte Fehlersuche: `diagnose`, Probleme der Reihe nach, zum Schluss ein Fehlerbericht, den du selbst einreichst. Argumente `beschreibung` (was nicht geht) und `sprache`. |
| Ressourcen `cinevia://hilfe/{thema}` | Hilfe zum Nachlesen, auch fuer die KI: `koppeln`, `quellen`, `begleitton`, `sicherung`, `aktualisierung`, `datenschutz`. Englisch mit `?sprache=en` oder per Spracheinstellung des Clients. |

Die naechsten Schritte richten sich nach dem Zustand:

- **noch nicht eingerichtet:** im Browser Zugang anlegen und Ordner waehlen ([installation.md](installation.md));
- **keine Quelle** oder Quelle nicht erreichbar: Ordner waehlen, Platte pruefen (`cinevia://hilfe/quellen`);
- **noch kein Geraet:** Cinevia-App oeffnen, Server waehlen, Code eingeben (`cinevia://hilfe/koppeln`);
- **Discs mit DTS oder TrueHD:** Begleitton, damit jedes Geraet den Ton spielt (`cinevia://hilfe/begleitton`);
- **Titel zu pruefen:** `offene_zuordnungen`, dann bestaetigen, wenn du willst.

## 3. Wenn etwas nicht geht

Prompt `cinevia_fehlersuche` waehlen oder sagen, was nicht geht. Die KI ruft `diagnose` (Recht `verwalten`), erklaert
jedes Problem und den naechsten Schritt. Hilft das nicht, erstellt sie mit `bericht_erstellen` einen Fehlerbericht ohne
Tokens, Namen und Adressen; den liest du und reichst ihn selbst unter
<https://github.com/cinevia-app/cinevia/issues> ein. Antwortet der Server gar nicht: am Rechner
`sudo cinevia-server diagnose`.

## 4. Was die KI sieht

Nur, was das Token darf. `zustand`, Prompts und Hilfe enthalten keine Tokens, Schluessel oder Kopplungscodes.
Kopplungscodes per KI sind ab Werk aus (`kopplungen_wartend`, `"mcpKopplung": true` schaltet ein). Aenderungen ueber
MCP stehen im Audit des Servers. Mehr: `cinevia://hilfe/datenschutz`.
