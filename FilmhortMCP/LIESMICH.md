# FilmhortMCP

MCP-Server-Kern in Swift ohne Fremdpakete (Foundation und `../FilmhortProtokoll`): JSON-RPC 2.0 ueber Streamable HTTP,
Origin-Pruefung, Bearer-Token, `tools/list`, `tools/call`, `resources/list|read|templates/list`.
Zwei Aeren nebeneinander:

- **2026-07-28** (bevorzugt, zustandslos): `server/discover`, `_meta` und Kopfzeilen
  (`MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name`) je Anfrage, `resultType`, `ttlMs`/`cacheScope`,
  `subscriptions/listen`, SSE ohne Ereignis-IDs.
- **2025-11-25, 2025-06-18, 2025-03-26** (Rueckfall): `initialize`, Sitzungen, GET-Strom, DELETE,
  `resources/subscribe`, `ping`, `logging/setLevel`.
Beschreibung der Werkzeuge: `../protokoll/mcp.md`, Testprotokoll: `../protokoll/mcp-test.md`.

| Ziel | Inhalt |
|---|---|
| `FilmhortMCP` | Protokollkern, transportunabhaengig: `StreamableHTTPTransport.bearbeite(HTTPAnfrage) -> HTTPAntwort`. Der Server haengt das in SwiftNIO ein. |
| `SocketHTTP` | kleiner HTTP/1.1-Server auf POSIX-Sockets (Thread je Verbindung), nur fuer Beispiel und Tests |
| `Beispielkatalog` | In-Memory-Katalog mit sechs Titeln und den zehn Werkzeugen; Ein- und Ausgaben sind die Typen aus `FilmhortProtokoll` (`Werkzeugdaten`) |
| `Beispielrest` (in `Beispielkatalog`) | REST-Schicht unter `/api/v1`. Stufe A: Server, Pairing (legt ein Geraet an), Suche, Titel, Dateien, Aushandeln, Range-Stream mit synthetischen Bytes, Ereignisstrom. Stufe B: Geraete, Befehle ueber den Ereignisstrom nur an das Zielgeraet, Zustand, `Last-Event-ID` mit Nachlieferung (10 min) oder `strom.luecke`, Filter `typen`; ein Geraet ist `verbunden`, solange sein Token den Strom offen haelt. Stufe C: Identitaet mit `ETag`/`If-Match` (412, 409 gesperrt), Pruefliste. Dazu `DELETE /tokens/{id}`. Dagegen laeuft `../pruefen` |
| `mcp-beispielserver` | ausfuehrbar |

```bash
swift test
swift build -c release
MCP_TOKEN=$(openssl rand -hex 16) .build/release/mcp-beispielserver --port 8765
claude mcp add --transport http -s local mediathek http://127.0.0.1:8765/mcp \
  --header "Authorization: Bearer $MCP_TOKEN"
.build/release/mcp-beispielserver --werkzeuge   # tools/list als JSON
```

Demo-Katalog statt der Beispieldaten (`Sources/Beispielkatalog/Demo.swift`), etwa fuer Vorfuehrungen und
Store-Bilder eines Clients: `--demo <ordner>` liest `<ordner>/katalog.json` (Titel, Serien, Fortschritt) und liefert
Poster aus `<ordner>/poster/<titel-id>.png` unter `GET /titel/{id}/bilder/poster`. Die Fassungen leihen sich Bytes,
Technik und Kapitel von den Testmedien, deshalb braucht `--demo` auch `--testmedien` (`pruefen/testmedien.sh`):

```bash
.build/release/mcp-beispielserver --token demo --testmedien ../pruefen/testmedien --demo /pfad/zum/demo
```

Zuordnung im Demo: `kandidaten` je Titel und `gleiche` (Gruppen gleicher Filme mit `grund`) in `katalog.json`
erscheinen in `GET /pruefen` (`kandidaten`, `gleiche_filme`); `POST /pruefen/gleiche-filme` legt zusammen (der erste
Titel bleibt und bekommt die Fassungen) oder haelt getrennt (Gruppe faellt weg), 409 `nicht_vertraeglich` fuer
Titel ohne Gruppe oder Folgen. `kopplung_rechte` legt die Rechte neu gekoppelter Geraete fest (Demo: mit `pflegen`,
damit ein Client die Zuordnung vorfuehren kann). Alles nur im Speicher.

Hintergruende im Demo: `<ordner>/hintergrund/<titel-id>.png` (Querformat, `scripts/demo-hintergrund.py` erzeugt sie
aus dem Poster); `bilder.hintergrund` steht nur bei Titeln, fuer die es die Datei gibt. Den Nachweis dazu traegt der
Titel in `katalog.json` als `"hintergrund_nachweis": {"quelle": "commons", "seite": "…", "lizenz": "…"}` (wie
`bild_nachweis` eines Kandidaten); er erscheint als `bilder.hintergrund_nachweis`, nur neben `bilder.hintergrund`
(Server-Sitzung 66, Test `KandidatBildTests.hintergrundNachweis`).

Hinweise an Belegen und unlesbare Dateien im Demo (Server-Sitzung 68): ein Beleg in `katalog.json` nimmt wie im
Protokoll `wert` und `vergleich_wert` als Text oder Zahl, `vergleich_quelle`, `toleranz` und `hinweis_code` mit
`hinweis_werte`; `hinweis` (Text) setzt der Beispielserver aus der Vorlage des Meldungskatalogs, wie der Server.
`"nicht_lesbar": 3` oben in `katalog.json` erscheint als `nicht_lesbar` der Demo-Quelle in `GET /quellen` (nur die
Zahl; abspielen lassen sich die Titel weiter). Test `KandidatBildTests.hinweisUndNichtLesbar`.

```json
{"nicht_lesbar": 3, "titel": [{"id": "tit-2006", "titel": "…", "medium": "…", "laufzeit": 6000, "belege": [
  {"feld": "laufzeit", "quelle": "datei", "wert": 6600, "vergleich_quelle": "wikidata", "vergleich_wert": 6000,
   "toleranz": 180, "passt": null, "hinweis_code": "laufzeit_andere_fassung", "hinweis_werte": {"minuten": 10, "prozent": 10}}]}]}
```

Poster aus dem Kandidatenbild im Demo (Server-Sitzung 61, wie am Server seit Sitzung 60): ein Titel ohne
`poster/<titel-id>.png`, mit `"wikidata_id"` oder `"tmdb_id"` und Status `vorschlag` oder `bestaetigt`, zeigt unter
`GET /titel/{id}/bilder/poster` das Bild des Kandidaten mit derselben Kennung (`kandidaten/<kandidat>.png`, Kennung
wie im Pfad: Wikidata-ID oder `tmdb-<id>`). `bilder.poster_herkunft` und `poster_herkunft` der Titelliste sind dann
`kandidat`, mit `poster/<titel-id>.png` `abgleich`. Den Bildnachweis (`bilder.poster_nachweis`) traegt der Kandidat in
`katalog.json`:

```json
{"id": "tit-2001", "titel": "…", "medium": "h264-1080p23976-sdr", "status": "vorschlag", "wikidata_id": "Q9000001",
 "kandidaten": [{"wikidata_id": "Q9000001", "titel": "…", "jahr": 2021, "punkte": 0.86,
   "bild_nachweis": {"quelle": "commons", "seite": "https://commons.wikimedia.org/wiki/File:Beispiel.png",
                     "lizenz": "CC BY-SA 4.0", "lizenz_url": "https://creativecommons.org/licenses/by-sa/4.0", "urheber": "…"}}]}
```

Bild aus dem Film im Demo (Server-Sitzung 64, Befund 19 der App): `<ordner>/vorschaubild/<titel-id>.png` (Querformat,
z. B. eine Kopie von `hintergrund/<titel-id>.png`) steht fuer das Poster eines Titels ohne `poster/<titel-id>.png`, vor
dem Kandidatenbild und unabhaengig vom Status. `bilder.poster_herkunft` und `poster_herkunft` der Titelliste sind dann
`vorschaubild`, `bilder.poster_nachweis` ist `{"quelle": "umwandler"}`, wie am Server nach einem Auftrag
`vorschaubild`. Dazu `"poster_grund": "bild_foto"` (oder `bild_ohne_bezug`, `bild_ungeprueft`) am Titel in
`katalog.json`: erscheint als `bilder.poster_grund`, solange der Titel kein Poster hat (am Server seit Sitzung 64, wenn
das Bild des Kandidaten ein Foto und kein Plakat ist). Test `KandidatBildTests.vorschaubildUndPosterGrund`.

Offene Titel, Kandidaten mit anderer Kennung und Kandidaten ohne Bilddatei bekommen kein Poster (404 `kein_bild`), wie
am Server. Test `KandidatBildTests.posterAusDemKandidatenbild`.

Kandidaten der Pruefliste (`kandidaten` je Titel in `katalog.json`, mit `jahr`, `quelle`, `punkte`, `gruende` wie am
Server): Bild aus `<ordner>/kandidaten/<kandidat>.png` (`kandidat` = Wikidata-ID, sonst `tmdb-<id>`) unter
`GET /titel/{id}/kandidaten/{kandidat}/bild`; `bild` steht nur an Kandidaten, fuer die es die Datei gibt (oder wenn
`katalog.json` es nennt). Unbekannter Kandidat `404 kandidat_unbekannt`, ohne Bild `404 kein_bild`.

Untertitel erkennen (`untertitel_erkennen`, wie am Server): `--umwandler-demo` startet einen simulierten Umwandler,
der jeden neuen Auftrag abholt, Fortschritt in fuenf Schritten meldet und das Ergebnis als WebVTT-Spur ab 10001
ablegt (`<name>.<sprache>.ocr.vtt`, `GET /dateien/{id}/untertitel`). `--umwandler-ohne-tesseract` meldet stattdessen
`fehlt: ["tesseract"]` in `GET /auftraege/uebersicht`, der Auftrag wartet. Ohne einen der Schalter wartet er wie
bisher. Im Demo-Katalog bekommt ein Titel mit `"bilduntertitel": [{"spur": 3, "format": "pgs", "sprache": "ger"}]`
eine Bildspur, die man erkennen lassen kann (die MKV-Testmedien haben keine).

Fehler und Pruefliste tragen dieselben Codes wie der Server (`detail_code`/`detail_werte`, `grund_code`,
`meldung_code`), damit Clients am Beispielserver dieselben Texte uebersetzen.

Neu fuer alle Laeufe: `GET /fortschritt` (Weiterschauen, zuletzt geaendert zuerst), `limit` bis 500 wie in
`protokoll/openapi.yaml` (vorher 100 bei `/titel` und `/pruefen`), `GET /pruefen?titel=…` (Filter), `GET /ich` (Name und Rechte des eigenen Tokens), Testmedien mit
`film_bildrate` bei Pulldown.

Plattformen: macOS 14, iOS 17, tvOS 17 (fuer die App, die den Kern ohne `SocketHTTP` einbindet),
Linux mit dem Static Linux SDK:

```bash
TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl --scratch-path .build/linux
```

Nach einer Aenderung an Werkzeugen oder Schemas Abschnitt 5 von `protokoll/mcp.md` neu schreiben:

```bash
swift run mcp-beispielserver --werkzeuge | python3 scripts/werkzeuge-nach-mcp-md.py ../protokoll/mcp.md
```

Unter Linux nur `FoundationEssentials` (ohne ICU), wie der Server und `FilmhortProtokoll`. Ersetzt
sind `NSLock` (`Sperre` auf pthread-Mutex), `String(format:)` (`hex`), `Thread` (`starteFaden`),
`trimmingCharacters` und `folding` (eigene Tabelle fuer lateinische Akzente), `FileHandle` (`fputs`).
`mcp-beispielserver`, statisch fuer aarch64-musl, release:

| | ungestrippt | gestrippt |
|---|---|---|
| vorher (volle Foundation, ICU) | 143,8 MB | 55,7 MB |
| nachher (FoundationEssentials) | 61,7 MB | 11,8 MB |
| dazu REST-Schicht (`Beispielrest`) | 62,4 MB | 11,9 MB |

Offen:

- Linux: baut, ist aber nirgends gestartet worden (kein Linux-Rechner, kein Container hier).
  Swift Testing fehlt im Static Linux SDK, die Tests laufen nur auf macOS.
- Abbruch eines laufenden Werkzeugs, wenn der Client in 2026-07-28 den Strom schliesst (der Server
  merkt es erst beim naechsten Schreiben).

Hintergruende im Demo-Katalog: `<ordner>/hintergrund/<titel-id>.png` unter `GET /titel/{id}/bilder/hintergrund`,
erzeugt mit `python3 scripts/demo-hintergrund.py <ordner> tit-2001 tit-2002`. `bilder` nennt nur Bilder, die als Datei da sind.
