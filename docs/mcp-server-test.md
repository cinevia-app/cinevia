# MCP am Server: Test mit Claude Code

Stand 08.11.2026. Server von main (`c428feb` und die Korrektur danach), Claude Code 2.1.319, macOS.
Beschreibung der Werkzeuge: `protokoll/mcp.md`; Umsetzung: docs/server.md, Abschnitt MCP.

## Aufbau

Quelle im Scratchpad mit fuenf Dateien:

- Dune (2021), Blade Runner 2049 (2017) und Mad Max Fury Road (2015) aus `~/Testdaten/filme`, als
  harte Links; die Sidecars landen so nicht in `~/Testdaten`.
- Zwei Testdateien der App unter erfundenen Namen: `Amelie (2001).mkv` (HEVC HDR10) und
  `Die Bruecke am Fluss.mkv` (MPEG-2).

```bash
cinevia-server token anlegen --daten $D --name "Claude Code" --rechte lesen,pflegen
cinevia-server starten --daten $D --quelle $Q --adresse 127.0.0.1 --port 48765 --ohne-tls --log-stufe debug
claude mcp add --transport http -s local mediathek-test http://127.0.0.1:48765/mcp \
  --header "Authorization: Bearer mh1_..."
claude mcp list        # mediathek-test: ... (HTTP) - ✔ Connected
```

## Lauf 1: ohne TLS, Token `lesen,pflegen`

`claude -p` mit der Aufgabe, alle Werkzeuge der Reihe nach zu benutzen (`--allowedTools mcp__mediathek-test`).
Claude Code arbeitet in Revision 2026-07-28 (zustandslos, `server/discover` zuerst); im Log
stehen nur `tools/call ... -> ok`.

| Werkzeug | Ergebnis |
|---|---|
| `offene_zuordnungen` | 5 offen, Grund "Nur Dateiname bekannt" |
| `titel_suchen` "dune", "blade runner 2049" | je 1 Treffer, Relevanz 1 |
| `titel_pruefen` Dune | H.264 High 1920x1080, 23,976 Bilder/s, SDR; TrueHD 7.1 eng und deu, AC-3 5.1 eng und deu, AC-3 2.0 deu; 3 PGS |
| `zuordnung_setzen` tmdb_id 438631, jahr 2021, notiz | `vorschlag`, Notiz als Beleg (Quelle nutzer), Sidecar neben der Datei |
| `zuordnung_bestaetigen` | `bestaetigt`, gesperrt, `gesperrt_von: MCP (claude-code)` |
| `auftrag_anlegen` ton_umwandeln, Blade Runner, eac3 | `auf-1` wartet; der Server waehlt die DTS-Spuren 2, 3, 4 (`A_DTS`, laut Spurname DTS-HD MA) |
| Ressource `mediathek://quellen` | `qu-quelle`, erreichbar, 5 Dateien |
| `quelle_scannen` qu-quelle | fertig: "6 Dateien, 1 neu" |

Zwei Befunde von Claude Code selbst:

1. **Der Scan zaehlte die Sidecar als Datei.** Die Sidecar hatte `zuordnung_setzen` gerade neben
   Dune geschrieben. Behoben: Sidecars (`*.mediathek.json`) und halb hochgeladene Ergebnisse
   (`*.teil`) sind keine Dateien des Katalogs (Test in KatalogTests). Der Neustart danach meldet
   wieder 5 Dateien.
2. **Bestaetigen ohne TMDB-Abgleich.** Dune liess sich bestaetigen, obwohl kein Beleg mit TMDB
   verglichen war. Das ist so beschrieben: Bestaetigen lehnt nur bei `offen` und bei
   widersprechenden Belegen ab. Mit dem Abgleich (docs/offen.md 22) gaebe es passende oder
   unpassende Belege.

## Lauf 2: TLS mit selbst signiertem Zertifikat, Token nur `lesen`

```bash
claude mcp add --transport http -s local mediathek-tls https://127.0.0.1:48766/mcp --header "Authorization: Bearer mh1_..."
claude mcp list                                           # ✘ UNABLE_TO_VERIFY_LEAF_SIGNATURE
NODE_EXTRA_CA_CERTS=$D/tls/zertifikat.pem claude mcp list # ✔ Connected
```

Das Zertifikat des Servers nennt Rechnername, `localhost`, `<Rechner>.local` und `127.0.0.1`.
Claude Code (Node) traut ihm, wenn `NODE_EXTRA_CA_CERTS` darauf zeigt. Pinning gibt es in
Claude Code nicht.

| Werkzeug | Ergebnis |
|---|---|
| `titel_suchen` "mad max" | Mad Max Fury Road (2015), Relevanz 0,95 |
| `titel_pruefen` | H.264 High 1920x1080, 23,976 Bilder/s, SDR, TrueHD 7.1 eng und deu |
| `zuordnung_setzen` jahr 2015 | Fehler (isError): "zuordnung_setzen braucht das Recht 'pflegen'; das Token Claude Code TLS hat lesen." |

Claude Code gab die Meldung woertlich wieder und schlug von sich aus `ton_umwandeln` fuer die
TrueHD-Spuren vor, ohne ihn anzulegen.

## Automatische Tests

`Tests/FilmhortServerTests/MCPTests.swift`, mit curl gegen den Server mit TLS:

- **Anmeldung:** 401 ohne Token oder mit falschem Token, 403 bei fremdem `Origin`, 403 fuer ein
  Token ohne `lesen`.
- **Discovery und Listen:** `server/discover`, `tools/list` mit den sieben Werkzeugen,
  `resources/list`, `resources/read` (Titel und unbekannte URI).
- **Rechte:** Ein Token mit nur `lesen` darf suchen, aber nicht `zuordnung_setzen`.
- **Zuordnung:** setzen, bestaetigen (idempotent), Sperre, entsperren, Sidecar auf der Platte,
  `offene_zuordnungen` vorher und nachher.
- **Scan:** `quelle_scannen` als SSE mit `notifications/progress`, danach der neue Titel in der
  Suche und die Zahl der Dateien in `mediathek://quellen`.
- **Auftraege:** `auftrag_anlegen` mit glaetten (Standard 60), doppelt, ton_umwandeln ohne
  DTS- oder TrueHD-Spur, unbekannte Art.
- **Alte Revisionen:** `initialize` (2025-06-18), `resources/read` mit `Mcp-Session-Id`, `DELETE`.

## Offen

- Wiedergabe-Werkzeuge (`wiedergabe_starten`, `wiedergabe_steuern`) und die Ressource
  `mediathek://geraete` kommen mit Geraeten und `/wiedergabe/aushandeln`.
- Die Ressource `mediathek://titel/{id}/sidecar` fehlt noch; die Sidecar liegt neben der Datei.
- `quelle_scannen` beachtet `pfad` und `pruefsummen` noch nicht; der Scan steht nicht als Auftrag
  in der Datenbank (`auf-scan-<Zeit>` laesst sich nicht abrufen).
- Abbruch eines laufenden Werkzeugs, wenn der Client den Strom schliesst (wie im Beispielserver).
