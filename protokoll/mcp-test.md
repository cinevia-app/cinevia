# Testprotokoll: MCP-Beispielserver mit Claude Code (08.11.2026)

Ziel (Spike 5, docs/analyse.md Abschnitt 12): Traegt ein selbst geschriebener MCP-Kern in Swift ohne
Fremdpakete gegen Claude Code? **Ja.** Claude Code verbindet sich ueber Streamable HTTP mit Token,
findet alle zehn Werkzeuge und die Ressourcen und erledigt die Beispielauftraege ohne Hilfe.

## Aufbau

| Punkt | Stand |
|---|---|
| Server | `FilmhortMCP/` (Swift 6.4.2, macOS 27, arm64), `swift build -c release`, Programm `mcp-beispielserver --port 8765`, Token ueber `MCP_TOKEN` (32 Hex-Zeichen, zufaellig) |
| Katalog | In-Memory, fuenf Titel: The Divide (2011, TMDB 38541, bestaetigt), Game of Thrones S01E01 und S01E02 (Vorschlag), DVD_0173 und UHD_0007 (offen; Platzhalter fuer DVD-Abbild aus dem DVD-Umzug und UHD-Abbild mit mehreren Playlists, beide in docs/analyse.md nur als Fall beschrieben) |
| Geraete | Wohnzimmer (Apple TV, verbunden), Arbeitszimmer (Mac, nicht verbunden), Shield (Android TV, verbunden) |
| Client | Claude Code 2.1.319, Modell claude-opus-5-5, `claude -p` (nicht interaktiv) |

Eintragen und Verbindungstest:

```text
$ claude mcp add --transport http -s local mediathek http://127.0.0.1:8765/mcp --header "Authorization: Bearer <token>"
Added HTTP MCP server mediathek with URL: http://127.0.0.1:8765/mcp to local config
Headers: { "Authorization": "[REDACTED]" }

$ claude mcp list
mediathek: http://127.0.0.1:8765/mcp (HTTP) - ✔ Connected
```

Aufrufe von Hand gegen denselben Server (ohne bzw. mit falschem Origin):

```text
POST /mcp ohne Authorization          -> 401 {"code":"nicht_angemeldet",...}, WWW-Authenticate: Bearer
POST /mcp mit Origin boese.example    -> 403 {"code":"origin_abgelehnt",...}
```

Nach dem Test: `claude mcp remove mediathek -s local`, Server beendet.

## Handshake, wie Claude Code ihn faehrt (Server-Protokoll)

```text
17:09:55.586 POST /mcp [server/discover]            -> 400 application/json
17:09:55.592 initialize: Client claude-code will 2025-11-25, bekommt 2025-11-25
17:09:55.592 POST /mcp [initialize]                 -> 200 application/json
17:09:55.593 POST /mcp [notifications/initialized]  -> 202
17:09:55.600 GET  /mcp                              -> 200 text/event-stream (Strom offen)
17:09:55.602 POST /mcp [resources/list]             -> 200 application/json
17:09:55.602 POST /mcp [tools/list]                 -> 200 application/json
17:10:02.998 POST /mcp [tools/call offene_zuordnungen] -> 200 text/event-stream
```

Beobachtungen:

1. **`server/discover` zuerst.** Claude Code probiert die zustandslose Revision 2026-07-28. Unser Server
   kennt sie nicht und antwortet wie ein Server nach 2025-11-25 ohne Sitzung (`400`). Claude Code faellt
   ohne Verzoegerung auf `initialize` zurueck. Folgeaufgabe: 2026-07-28 nach Lektuere der
   Originalspezifikation umsetzen (protokoll/mcp.md Abschnitt 1).
2. **Jeder `tools/call` kommt mit `progressToken`.** Der Server antwortet deshalb immer als SSE-Strom
   (Fortschritt, dann Antwort, dann Ende). Claude Code verarbeitet das ohne Probleme; der JSON-Weg ist
   ueber die Tests und curl abgedeckt.
3. **GET-Strom** wird direkt nach `initialized` geoeffnet und beim Beenden von `claude -p` getrennt.
   Ein `DELETE` schickt Claude Code nicht; eine Sitzung, die 1 h ruht und keinen Strom mehr hat, raeumt der Server beim naechsten `initialize` weg.
4. Claude Code liest `resources/list` beim Start und nutzt Ressourcen von sich aus
   (`mediathek://geraete` vor `wiedergabe_starten`).

## Lauf 1: Pruefliste und Bestaetigung

Auftrag: *"Welche Titel in der Mediathek sind noch zu pruefen? Pruefe danach die Folge 'Winter Is
Coming' und bestaetige die Zuordnung, wenn alle Belege passen."*

Aufrufe: `offene_zuordnungen` -> `titel_suchen` -> `titel_pruefen` -> `zuordnung_bestaetigen`
(6 Schritte, 13,8 s).

Antwort von Claude (gekuerzt):

> Noch zu pruefen waren 4 Titel: DVD_0173 und UHD_0007 (offen, nur Dateiname), Winter Is Coming und
> The Kingsroad (Vorschlag, alle Belege passen). „Winter Is Coming“ ist jetzt bestaetigt und gesperrt.
> Alle 3 Belege passen: Titel Bestand gegen TMDB, Folge Disc 1 Playlist 00001.mpls gegen S01E01,
> Laufzeit 3711 s gegen 3720 s (erlaubt 180 s).

Ergebnis: richtig. Bestaetigt wurde erst nach `titel_pruefen`, nicht blind.

## Lauf 2: Der Satz aus docs/analyse.md Abschnitt 8

Auftrag: *"Ordne The Divide der TMDB-ID 38541 zu und spiele ihn im Wohnzimmer ab. Danach: Spiele
DVD_0173 im Wohnzimmer ab; falls das nicht geht, leg eine passende Umwandlung an."*

Aufrufe: `titel_suchen` (2x) -> `resources/read mediathek://geraete` -> `wiedergabe_starten`
(The Divide, ok) -> `titel_pruefen` -> `wiedergabe_starten` (DVD_0173, Fehler) -> `auftrag_anlegen`
(9 Schritte, 40,1 s).

Antwort von Claude (gekuerzt):

> The Divide war schon mit TMDB 38541 bestaetigt, ich musste also nichts zuordnen. Der Film laeuft jetzt
> im Wohnzimmer ab dem gespeicherten Stand bei etwa 45 Minuten. Die englische DTS-HD-Tonspur kann das
> Geraet nicht abspielen, deshalb laeuft die deutsche AC3-Spur.
> DVD_0173 laesst sich im Wohnzimmer nicht abspielen, weil das Geraet kein MPEG-2-Video kann. Die
> Umwandlung ist angelegt (auf-0002): HEVC im MP4-Container, hoechstens 30 Mbit/s; den Ton lasse ich
> als AC3. Der Auftrag wartet, weil gerade kein Umwandler verbunden ist. Das Shield koennte die DVD
> auch ohne Umwandlung abspielen.

Ergebnis: richtig und sinnvoll. Den gesperrten Titel hat Claude nicht angefasst (kein `entsperren`).
Fortschritt (2712 s), Tonspurwahl und die Einschraenkung kamen aus dem Faehigkeitsabgleich. Der
Hinweis auf die Shield ist richtig (MPEG-2 in Hardware, MPEG-PS aus dem Abbild).

## Lauf 3: Scan, nicht erreichbares Geraet, Ressource, Steuerung

Auftrag: *"1) Scanne die Quelle in Ferienhaus neu. 2) Starte 'The Kingsroad' auf dem Geraet
Arbeitszimmer. 3) Lies die Sidecar-Ressource von The Divide und sag mir, welche TMDB-ID und welcher
Sperrvermerk darin steht. 4) Springe im Wohnzimmer zu Kapitel 5 und pausiere dann."*

Aufrufe: `titel_suchen` (2x) -> `quelle_scannen` (SSE mit 3 Fortschrittsmeldungen) ->
`wiedergabe_starten` (Fehler) -> `resources/read mediathek://titel/tit-0001/sidecar` ->
`wiedergabe_steuern` kapitel -> `wiedergabe_steuern` pause (10 Schritte, 24,2 s).

Antwort von Claude:

> 1. Ferienhaus ist neu gescannt (auf-0003): 2 Dateien geprueft, nichts neu, geaendert oder entfernt.
> 2. 'The Kingsroad' laeuft nicht: Das Geraet Arbeitszimmer ist nicht erreichbar (zuletzt verbunden am
>    07.11. um 22:40 UTC). Die App muss dort erst laufen.
> 3. The Divide hat die TMDB-ID 38541. Der Sperrvermerk lautet „gesperrt“, gesetzt am 08.11.2026 um
>    14:12 UTC ueber die Web-Oberflaeche.
> 4. Wohnzimmer ist auf Kapitel 5 gesprungen (Position 28:00 in The Divide) und pausiert.

Ergebnis: richtig. Das nicht erreichbare Geraet wird sofort und verstaendlich gemeldet
(docs/analyse.md Abschnitt 8: "der Server meldet nicht erreichbar sauber").

## Automatische Tests

`swift test` in `FilmhortMCP/`: 22 Tests in 4 Gruppen, alle gruen. Abgedeckt sind:
Versionsabgleich, fehlende und unbekannte Sitzung, Parse-Fehler, unbekannte Methode, `ping`,
Origin, Token, GET ohne SSE (`405`), DELETE, SSE-Fortschritt, Abo mit `resources/updated` ueber den
GET-Strom, Schema-Pruefung der Eingaben, alle zehn Werkzeuge mit Gut- und Fehlerfaellen, Ressourcen,
ein Ende-zu-Ende-Lauf ueber echte Sockets mit URLSession (chunked SSE).

## Nicht geprueft

- Linux-Build (Glibc/Musl-Zweige im Socket-Code sind geschrieben, aber nicht uebersetzt). Gehoert zu
  Spike 6 auf dem Pi.
- Interaktive Claude-Code-Sitzung (nur `claude -p`); Anzeige der Fortschrittsmeldungen in der
  Oberflaeche nicht angesehen.
- Rechte je Token (der Beispielserver kennt einen Token mit allen Rechten).
- Andere MCP-Clients (Claude Desktop, MCP Inspector).

## Test 2: Revision 2026-07-28 (zustandslos), 08.11.2026 abends

Ziel: Der Server spricht beide Aeren (Dual-Era nach `basic/versioning`). Erkennt Claude Code die
zustandslose Revision und arbeitet ohne `initialize` und ohne `Mcp-Session-Id`? **Ja.**

Gleicher Aufbau wie oben (Release-Build mit Stand 6427ed0, Claude Code 2.1.319, Token, Port 8765).
Der Server kuendigt beim Start `Protokoll 2026-07-28, 2025-11-25, 2025-06-18, 2025-03-26` an.

### Handshake

```text
17:59:19.620 POST /mcp [server/discover]  v2026-07-28 -> 200 application/json
17:59:19.626 POST /mcp [resources/list]   v2026-07-28 -> 200 application/json
17:59:19.626 POST /mcp [tools/list]       v2026-07-28 -> 200 application/json
17:59:28.058 POST /mcp [tools/call offene_zuordnungen] v2026-07-28 -> 200 text/event-stream
```

Gegenueber Test 1 (dort `server/discover -> 400`, dann Rueckfall auf `initialize` mit 2025-11-25):

- Claude Code beginnt mit `server/discover` und bleibt danach bei 2026-07-28. Im ganzen Log stehen
  null `initialize`, null Anfragen mit Sitzung (`+Sitzung`), kein GET-Strom und kein DELETE.
- Jede Anfrage traegt `MCP-Protocol-Version`, `Mcp-Method` und bei `tools/call` und
  `resources/read` auch `Mcp-Name`. Der Server prueft diese Kopfzeilen gegen den Koerper; keine
  einzige Anfrage von Claude Code ist an dieser Pruefung gescheitert.
- `tools/call` antwortet als SSE (Claude Code sendet ein `progressToken`), ohne `id:`-Zeilen und mit
  `X-Accel-Buffering: no`. `resources/read` antwortet als einfaches JSON.
- `subscriptions/listen` ruft Claude Code nicht auf (im Test nicht noetig, `listChanged` ist aus).
  Der Weg ist nur durch die automatischen Tests abgedeckt.

### Lauf 4: Pruefliste, Bestaetigung, Wiedergabe, Umwandlung

Auftrag: offene Titel nennen, Winter Is Coming pruefen und bestaetigen, The Divide der TMDB-ID 38541
zuordnen und im Wohnzimmer abspielen, dann DVD_0173 im Wohnzimmer, sonst Umwandlung anlegen.

Ablauf: `offene_zuordnungen`, dreimal `titel_suchen`, dreimal `titel_pruefen`,
`zuordnung_bestaetigen`, `wiedergabe_starten` (The Divide), `wiedergabe_starten` (DVD_0173, Fehler
mit Aushandlung: `video_codec`, MPEG-2), `auftrag_anlegen` (13 Schritte, 32,0 s).

Ergebnis: richtig. Claude hat The Divide nicht neu zugeordnet, weil der Titel schon bestaetigt und
gesperrt war, und das auch so gesagt. Die Wiedergabe setzte am gespeicherten Stand fort (45:12) mit
deutscher AC3-Spur, weil das Apple TV DTS-HD nicht kann. Fuer DVD_0173 kam der Ablehnungsgrund aus
der Aushandlung, danach der Auftrag `auf-0002` (HEVC, E-AC3, MP4), der wartet, weil kein Umwandler
verbunden ist.

### Lauf 5: Scan mit Fortschritt, Ressource, Steuerung, nicht erreichbares Geraet

Auftrag: Ferienhaus scannen, Sidecar von Winter Is Coming lesen, im Wohnzimmer zu Kapitel 2 springen
und pausieren, The Divide im Arbeitszimmer starten.

Ablauf: `quelle_scannen` (mit Fortschritt ueber SSE, 0,85 s), zweimal `titel_suchen` (gleichzeitig),
`resources/read mediathek://titel/tit-0002/sidecar`, `resources/read mediathek://geraete`,
`wiedergabe_steuern` kapitel, `titel_pruefen`, `wiedergabe_steuern` pause, `wiedergabe_starten`
(Fehler: Arbeitszimmer nicht erreichbar) (12 Schritte, 29,0 s).

Ergebnis: richtig. Den gewuenschten "Dateiname-Vorschlag" gibt es in der Sidecar nicht (die Sidecar
heisst selbst `<Datei>.mediathek.json` und schlaegt keinen Namen fuer die Videodatei vor); Claude hat
das gesagt, statt etwas zu erfinden, und hat die drei Belege richtig wiedergegeben.

### Von Hand mit curl (Revision 2026-07-28)

```text
server/discover ohne Token                  -> 401 {"code":"nicht_angemeldet",...}
server/discover mit falschem Token          -> 401
server/discover mit Origin boese.example    -> 403 {"code":"origin_abgelehnt",...}
server/discover richtig                     -> 200 supportedVersions, capabilities, instructions,
                                               _meta.io.modelcontextprotocol/serverInfo,
                                               ttlMs 3600000, cacheScope public, resultType complete
server/discover mit Version 2099-01-01      -> 400 -32022 data {requested, supported:[2026-07-28, ...]}
ping (in 2026-07-28 entfallen)              -> 404 -32601
```

### Automatische Tests

`swift test` in `FilmhortMCP/`: 32 Tests, alle gruen. Neu sind 10 Tests fuer 2026-07-28
(`ModernTests.swift`): `server/discover` ohne Sitzung, Werkzeugaufruf mit Kopfzeilen, Pruefung von
`MCP-Protocol-Version`, `Mcp-Method` und `Mcp-Name` (auch Base64-Waechter `=?base64?...?=`),
fehlende Faehigkeiten (-32602), unbekannte Version (-32022), entfallene Methoden als 404,
unbekannte Ressource als -32602, Fortschritt ohne Ereignis-IDs, `subscriptions/listen` mit
Bestaetigung, `resources/updated` samt `subscriptionId` und geordnetem Ende, GET/DELETE ohne
Sitzung (405), Legacy-Client mit `initialize` bleibt Legacy.

### Nicht geprueft oder nicht umgesetzt (2026-07-28)

- **Abbruch durch Schliessen des Stroms:** Nach 2026-07-28 gilt ein geschlossener Antwortstrom als
  Abbruch der Anfrage. Der Beispielserver merkt das erst beim naechsten Schreiben und bricht das
  laufende Werkzeug nicht ab. Bei den Beispielwerkzeugen (unter einer Sekunde) faellt das nicht ins
  Gewicht; der echte Server braucht es fuer Scans und Umwandlungen.
- `subscriptions/listen` mit Claude Code (ruft es nicht auf), `toolsListChanged` und
  `resourcesListChanged` (der Beispielserver aendert seine Listen nicht und nimmt nur
  `resourceSubscriptions` an).
- `logLevel` je Anfrage wird angenommen, aber nicht ausgewertet.
- Zwischenspeichern beim Client nach `ttlMs`/`cacheScope`: im Log ist bei jedem neuen `claude -p`
  ein frisches `server/discover` zu sehen, das ist bei getrennten Prozessen aber auch zu erwarten.
