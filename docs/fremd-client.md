# Ein Fremd-Client in einem Tag

Anleitung fuer Entwickler, die einen eigenen Client fuer Cinevia bauen: vom ersten `GET /server` bis
zum Pruefbericht. Vorbild ist der Referenz-Client im Browser (`clients/referenz-web`), der nur mit
`protokoll/openapi.yaml` und `protokoll/konformitaet.md` auskommt. Die Nummern in eckigen Klammern
(G1, K2, W4 ...) sind die Anforderungen aus `konformitaet.md` Abschnitt 2. Was dort MUSS heisst, gilt
fuer das Zeichen der Stufe A.

Massgeblich ist immer `openapi.yaml`. Die Beispiele unten sind echte Antworten des Beispielservers
(gekuerzt, `zugang` und Tokens maskiert). Feldnamen und Werte koennen sich bis zur Version 1.0.0 noch
aendern.

## Tagesplan

| Zeit | Schritt | Abschnitt |
|---|---|---|
| 1 h | Pruefserver und Testmedien aufsetzen, `GET /server` | 1, 2 |
| 1 h | Koppeln, Token ablegen, entkoppeln | 3 |
| 1,5 h | Titelliste mit Cursor, Suche beim Tippen, Status anzeigen | 4 |
| 1,5 h | Faehigkeiten ermitteln, aushandeln, Angebot waehlen, Ablehnung erklaeren | 5 |
| 1,5 h | Abspielen (Range oder HLS), Ton, Untertitel, Kapitel | 6, 7 |
| 1 h | Fortschritt lesen, melden, Konflikt aufloesen | 8 |
| 0,5 h | Fehler nach `code` | 9 |
| 1 h | Mit den Testmedien pruefen, Pruefbericht einreichen | 10, 11 |

Stufe B (Fernsteuerung ueber `GET /ereignisse`) und Stufe C (Pflege) sind nicht Teil dieses Tages.

## 1. Vorbereitung

**Pruefserver.** Bis es den Pruefmodus gibt (`konformitaet.md` 3.1), dient der Beispielserver aus
`FilmhortMCP` als Gegenstelle. Er hat den Beispielkatalog (Film mit DTS-HD und PGS, Serienfolgen im
Abbild, DVD, UHD mit DV 7 ...) und, mit `--testmedien`, acht echte kleine Medien:

```bash
pruefen/testmedien.sh                         # erzeugt pruefen/testmedien/ (ffmpeg, python3; ~12 s, 70 MB)
cd FilmhortMCP
swift run mcp-beispielserver --port 8799 --token geheim --testmedien ../pruefen/testmedien
```

Oder als Container, mit den Testmedien unter `/testmedien`:

```bash
docker build -f pruefen/Dockerfile -t protokoll-pruefen .
docker run --rm -p 8799:8799 -e MCP_TOKEN=geheim protokoll-pruefen \
    mcp-beispielserver --host 0.0.0.0 --port 8799 --testmedien /testmedien
```

`--token geheim` ist ein fester Token mit allen Rechten, praktisch fuer `curl`. Der Client soll sich
trotzdem selbst koppeln (Abschnitt 3).

**Grenzen des Beispielservers.** Er spricht nur HTTP ohne TLS. K3 (Schluessel pinnen) laesst sich
dort also nicht pruefen. Er bietet HLS-Remux an, liefert aber unter `/hls/...` nichts aus. Er sendet
keine CORS-Kopfzeilen. Fuer TLS, HLS und den Abschluss gehoert ein Lauf gegen einen echten Server dazu
(`cinevia-server`, etwa auf einem Raspberry Pi; Einrichtung siehe `docs/server.md`).

**Browser-Clients.** Der echte Server liefert Dateien aus seinem `webOrdner` unter `/web/` aus (so
den Referenz-Client) und sendet CORS-Kopfzeilen nur an die eigene Adresse und an die Urspruenge in
`corsUrspruenge` der Konfiguration. Ein Browser-Client von anderswo muss dort eingetragen sein. Zum
Entwickeln liefert der Entwicklungsserver des Referenz-Clients die Seite aus und reicht `/api/` an
einen echten Server weiter, mit SPKI-Pin:

```bash
cd clients/referenz-web
python3 werkzeuge/entwicklung.py --server https://<server>:48443 --pin <schluessel_fingerabdruck>
```

## 2. Verbinden [G1, G2, G6, G7]

Alles liegt unter `/api/v1/`. Als Erstes `GET /server` (ohne Token):

```json
{
  "erweiterungen": ["mcp", "befunde", "aktualisierung", "quellen_laufzeit", "einrichtung", "gesundheit", "metriken", "pairing_wartend"],
  "name": "Beispielserver",
  "pairing_offen": true,
  "protokoll_version": "1.0.0-rc.1",
  "protokoll_versionen": ["1.0.0-rc.1"],
  "server_id": "srv-beispiel",
  "software": { "name": "mcp-beispielserver", "version": "0.1.0" }
}
```

- [G1] Enthaelt `protokoll_versionen` keine Version mit Hauptnummer 1, meldet der Client
  "Server zu alt/zu neu" und ruft sonst nichts mehr auf.
- [G2] Unbekannte Felder und unbekannte Werte offener Listen ignorieren. Neue Codecs, Statuswerte
  oder Ereignistypen duerfen nicht zum Absturz fuehren; der Decoder muss Enums offen lesen.
- Neuere Operationen nur anbieten, wenn ihr Name in `erweiterungen` steht (`befunde`, `aktualisierung`,
  `quellen_laufzeit`, `einrichtung`, `gesundheit`, `metriken`, `pairing_wartend`; Felder `winkel`,
  `treffer_grund`). Server vor 0.3.0 nennen sie nicht: dann gilt die Versionsregel, eine fehlende Route
  antwortet `404` mit `detail_code` `pfad_unbekannt` (Pruefpunkt S69).
- [G6] Dauern und Positionen sind Sekunden (Gleitkomma), Zeitpunkte RFC 3339 in UTC.
- [G7] `User-Agent: mein-client/0.3.0`. Wo die Plattform das verbietet (Browser), steht der Name in
  `client` der Kopplung.

Der echte Server meldet zusaetzlich `schluessel_fingerabdruck` (SHA-256 des SPKI, Base64). Den
braucht K3.

Im Referenz-Client: `kern/verbindung.js` (`Verbindung`, `ProtokollFehler`, `normalisiereAdresse`).

## 3. Koppeln [K1 bis K6]

**Finden [K1].** Manuelle Eingabe von Adresse und Port ist Pflicht, DNS-SD `_cinevia._tcp` (TXT
`version`, `name`, `fingerprint`, `pfad`) erwuenscht.

**Kopplung anfragen [K2].** `POST /pairing` ohne Token:

```json
{ "geraet_name": "Mein Client", "geraet_art": "web", "plattform": "web",
  "client": { "name": "mein-client", "version": "0.3.0" } }
```

Antwort `201`:

```json
{ "code_laenge": 6, "geraet_name": "Mein Client", "gueltig_bis": "2026-11-09T19:25:27Z",
  "id": "pair-2ee1789d", "status": "wartet" }
```

Der sechsstellige Code erscheint am Server (Web-Oberflaeche, Startausgabe, Log), nie in der
Antwort. Der Client sagt dem Nutzer, wo er ihn findet, und fragt ihn ab. Beim Beispielserver steht er
im Log: `Kopplung pair-…: Geraet "Mein Client" (web, web) meldet sich. Code 123456, gueltig bis …`.

**Bestaetigen.** `POST /pairing/{id}/bestaetigen` mit `{"code": "123456"}`. Ein falscher Code ergibt
`400` mit `code: code_falsch` und der Zahl der restlichen Versuche im `detail`. Bei Erfolg kommt `200`:

```json
{ "geraet_id": "ger-0011", "rechte": ["lesen", "abspielen", "steuern"],
  "token": "mh1_…", "token_id": "tok-0001" }
```

Den Token gibt es nur dieses eine Mal. Ab jetzt `Authorization: Bearer mh1_…` bei jeder Anfrage.

- [K3] TLS: den Fingerabdruck beim ersten Kontakt mit dem aus TXT bzw. `GET /server` vergleichen,
  speichern und bei jeder Verbindung pruefen. Eine Erneuerung mit demselben Schluessel aendert ihn
  nicht. Weicht er spaeter ab, bricht der Client ab und warnt; weiter nur nach ausdruecklicher
  Bestaetigung.
- [K4] Token nur im sicheren Speicher der Plattform (Schluesselbund, Android Keystore, Credential
  Locker), nie in Einstellungen oder Logs.
- [K5] "Geraet entkoppeln": `DELETE /tokens/{token_id}`, Antwort `204`. `401` oder `404` zaehlen als
  erledigt.
- [K6] URLs mit `zugang=` (Abschnitt 6) nie loggen, teilen oder anzeigen.

Im Referenz-Client: `kern/katalog.js` (`kopplungAnfragen`, `kopplungBestaetigen`, `entkoppeln`),
`kern/speicher.js`.

## 4. Katalog und Suche [S1 bis S5, G5, G8]

`GET /titel?limit=50` liefert eine Seite; gibt es mehr, steht in `weiter` ein Cursor fuer
`GET /titel?nach=<weiter>` [G5]. Nie annehmen, eine Seite sei alles.

`GET /titel?suche=testmedium%20h264` beim Tippen [S1]: hoechstens alle 150 ms [G8], ueberholte
Anfragen abbrechen (`AbortController`, `URLSessionTask.cancel()`). Die Suche ist fehlertolerant
("divde" findet "The Divide").

```json
{
  "eintraege": [
    { "art": "film", "id": "tit-0106", "jahr": 2026, "laufzeit_soll": 10.01,
      "poster": "/api/v1/titel/tit-0106/bilder/poster", "relevanz": 1, "status": "offen",
      "titel": "Testmedium h264-1080p23976-sdr", "verfuegbar": true }
  ],
  "gesamt": 2
}
```

- [S2] `status` ist `bestaetigt`, `vorschlag` oder `offen`. Alles ausser `bestaetigt` bekommt ein
  sichtbares Kennzeichen.
- [S3] `verfuegbar: false` heisst: Quelle gerade nicht erreichbar. Anzeigen, aber nicht abspielbar.
- [S4] Serienfolgen nach `serie.staffel` und `serie.folge` gruppieren.
- [S5] Bilder ueber `/titel/{id}/bilder/{art}?breite=` in passender Groesse, mit `If-None-Match`.

`GET /titel/{id}` liefert den vollen Titel mit `fassungen` (je eine `Datei` mit `technik`,
`speicherorte`) und `fortschritt`.

## 5. Aushandeln [W1 bis W3, W5, W9]

Vor jeder Wiedergabe `POST /wiedergabe/aushandeln` [W1]. Der Client meldet ehrlich, was das Geraet
dekodiert oder durchreicht, nicht was die Dateiendung vermuten laesst:

```json
{
  "titel_id": "tit-0106",
  "faehigkeiten": {
    "container": ["mp4", "hls"],
    "video": ["h264", "hevc"],
    "hdr": ["sdr"],
    "audio": ["aac", "ac3", "eac3"],
    "untertitel": ["webvtt"]
  },
  "sprachen": ["de", "en"]
}
```

Bekannte Abhaengigkeiten der Plattform gehoeren als `regeln` in die Faehigkeiten (z. B. webOS: kein
DTS ab 2160p), statt den Codec ganz wegzulassen. `max_bitrate` gemessen oder vorsichtig geschaetzt.
Ein Client, der nur HLS kann, meldet `container: ["hls"]` und bekommt nur Remux-Angebote [W5].

Antwort fuer das H.264-Testmedium:

```json
{
  "titel_id": "tit-0106",
  "angebote": [
    {
      "rang": 1, "art": "remux", "protokoll": "hls", "container": "hls", "eignung": "voll",
      "einschraenkungen": [], "datei_id": "dat-0106", "speicherort_id": "so-0106",
      "video_codec": "h264", "hdr_effektiv": "sdr", "bildrate": 23.976, "bitrate": 6159371,
      "audio": [
        { "spur": 1, "codec": "ac3", "sprache": "ger", "ueber_kern": false },
        { "spur": 2, "codec": "eac3", "sprache": "eng", "ueber_kern": false },
        { "spur": 3, "codec": "aac", "sprache": "fre", "ueber_kern": false }
      ],
      "untertitel": [],
      "url": "/api/v1/dateien/dat-0106/hls/master.m3u8?zugang=…"
    }
  ],
  "abgelehnt": []
}
```

- [W2] Das Angebot mit dem kleinsten `rang` nehmen, das der Client wirklich spielen kann. Bei
  `eignung: eingeschraenkt` die `einschraenkungen` anzeigen ("DV 7 als HDR10", "DTS-HD nur als Kern").
- [W3] Ist `angebote` leer, die Gruende aus `abgelehnt` und den `vorschlag` zeigen. Fuer die DVD mit
  denselben Faehigkeiten:

```json
{
  "titel_id": "tit-0102",
  "angebote": [],
  "abgelehnt": [
    { "datei_id": "dat-0102",
      "gruende": [ { "code": "container", "text": "Disc-Ordner mit mpeg_ps kann das Geraet nicht lesen" } ] }
  ],
  "vorschlag": {
    "aktion": "umwandlung_anfordern",
    "auftrag": { "art": "umwandlung", "datei_id": "dat-0102",
                 "ziel": { "container": "mp4", "video": "hevc", "audio": "eac3", "max_bitrate": 30000000 } },
    "text": "Disc-Ordner mit mpeg_ps kann das Geraet nicht lesen. Umwandlung anfordern (auftrag_anlegen)?"
  }
}
```

- [W9] Den `auftrag` nur auf Knopfdruck des Nutzers als `POST /auftraege` schicken, nie von selbst.

Im Referenz-Client: `kern/faehigkeiten.js` (Faehigkeiten aus `canPlayType` und
`MediaSource.isTypeSupported`), `kern/aushandeln.js` (`aushandeln`, `waehleAngebot`,
`erklaereAblehnung`).

## 6. Abspielen [W4, W5, K6]

Die `url` des Angebots ist relativ zur Server-Adresse und traegt `zugang=`. Sie gilt ohne
`Authorization`-Kopf, damit ein nativer Player sie direkt oeffnen kann, und laeuft ab [K6].

**`protokoll: range`** [W4]: Einzeldateien (`/dateien/{id}/stream`) und, bei Abbildern und
Disc-Ordnern, `abbild_inhalt` (`/dateien/{id}/inhalt/<pfad>`, etwa
`BDMV%2FSTREAM%2F00000.m2ts`). Der Client fragt mit `Range: bytes=...` und behandelt:

| Status | Bedeutung | Client |
|---|---|---|
| `206` | Teil wie angefragt | abspielen |
| `200` | Server ignoriert Range | abbrechen mit Meldung, nicht die ganze Datei laden |
| `416` | Bereich ausserhalb | neu ansetzen |
| `307` | Foederation | `Location` folgen, `zugang` behalten |
| `503` | Quelle offline | verstaendliche Meldung, `Retry-After` beachten |

Spulen heisst: neue Range-Anfrage, nicht die Datei vorladen.

**`protokoll: hls`** (Erweiterung `hls_remux`): `master.m3u8`, dann die darin genannten Playlists
und Segmente (fMP4). Nur Umpacken, kein Umkodieren: Video unveraendert, Ton nur in HLS-tauglichen
Spuren (AAC, AC-3, E-AC-3), Text-Untertitel als WebVTT, Bilduntertitel ueber `/untertitel`. Bei
Abbildern waehlt `?playlist=` die Playlist. Beim Beispielserver ist diese URL tot (Abschnitt 1).

Der Referenz-Client spielt im nativen `<video>`: HLS nur, wo der Browser es nativ kann (Safari), Range
nur fuer MP4. Ein MKV-faehiger Player meldet `mkv` in `container` und bekommt dann auch `original`
ueber Range.

## 7. Ton, Untertitel, Kapitel [W6 bis W8]

- [W8] Tonspur nach `sprachen` des Nutzers waehlen und waehrend der Wiedergabe wechseln lassen.
  Achtung bei Sprachcodes: der Katalog nennt ISO 639-2 (B-Form, `ger`, `fre`), HLS `LANGUAGE` nach
  BCP 47 (`de`). Nur die Hauptsprache vergleichen (`kern/aushandeln.js`, `hauptsprache`).
- [W6] Untertitel aus dem Container oder ueber `/dateien/{id}/untertitel/{spur}` (WebVTT, bei
  Bilduntertiteln ein Bild-Zeitplan). Erzwungene Untertitel (`erzwungen: true`) der gewaehlten
  Tonsprache standardmaessig zeigen.
- [W7] Kapitel ueber `GET /dateien/{id}/kapitel` (bei Abbildern mit `?playlist=`):

```json
{ "eintraege": [ { "nummer": 1, "start": 0, "titel": "Kapitel 1" },
                 { "nummer": 2, "start": 2.5, "titel": "Kapitel 2" } ] }
```

## 8. Fortschritt [F1 bis F4]

- [F1] Vor dem Start `GET /fortschritt/{titel_id}`. `404` heisst: noch kein Stand. Sonst "Fortsetzen
  bei 45:12" anbieten.
- [F2] `PUT /fortschritt/{titel_id}` beim Pausieren, Stoppen, Verlassen und waehrend der Wiedergabe
  hoechstens alle 10 s. `geaendert_am` ist die Uhr des Geraets:

```json
{ "position": 600.0, "dauer": 6721.0, "datei_id": "dat-0001", "geaendert_am": "2026-11-09T20:00:00Z" }
```

- [F3] Hat der Server einen juengeren Stand, antwortet er `409` mit `code: fortschritt_veraltet` und
  dem Stand in `aktuell`. Den uebernimmt der Client, er ueberschreibt nicht blind.
- [F4] Der Stand haengt am Titel, nicht an der Datei: ein Fassungswechsel behaelt die Position.

`gesehen` darf der Client setzen. Fehlt es, setzt der Server es ab 92 % der Dauer. `DELETE
/fortschritt/{titel_id}` (Antwort `204`) setzt den Stand zurueck.

Im Referenz-Client: `kern/katalog.js` (`fortschrittLesen`, `fortschrittSetzen`) und
`kern/fortschritt.js` (`FortschrittMelder`, Takt 10 s, Meldung beim Pausieren und Verlassen).

## 9. Fehler [G3, G4]

Jeder Fehler kommt als `application/problem+json`:

```json
{ "type": "about:blank", "title": "Unauthorized", "status": 401,
  "code": "nicht_angemeldet", "detail": "Token fehlt (Authorization: Bearer ...)" }
```

- [G3] Entscheidungen nur nach `code`, nie nach `title` oder `detail`. `detail` zeigen, wenn kein
  eigener Text passt.
- [G4] `401`: neu koppeln anbieten. `403`: Recht fehlt, Hinweis. `404`, `409` je nach Aufruf.
  `429` und `503`: `Retry-After` abwarten, nicht sofort wiederholen.

## 10. Mit den Testmedien pruefen

Die Testmedien (`pruefen/LIESMICH.md`, Abschnitt Testmedien) haben bekannte Sollwerte in
`pruefen/testmedien/<name>.soll.json`. Am Beispielserver mit `--testmedien` sind sie die Titel
`tit-0101` bis `tit-0108` ("Testmedium <name>"). Was man beim Abspielen sieht und hoert:

- **Streifen oben im Bild**: links ein Bitfeld mit der Bildnummer (Marke weiss/schwarz, dann 24 Bit,
  weiss = 1), daneben ein Blitzfeld, das im ersten Bild jeder vollen Sekunde weiss ist, darunter
  Bildnummer und Zeitcode als Ziffern. Nach einem Sprung zu Kapitel 2 des H.264-Mediums (2,5 s) muss
  Bild 60 stehen (2,5 × 23,976). Lage und Groesse des Streifens stehen in `video.zaehler`; eine
  Aufnahme liest ihn ohne Texterkennung.
- **Ton**: je Spur ein Pruefton, 440 Hz deutsch, 660 Hz englisch, 880 Hz franzoesisch; Kanal k um
  10 Hz × k hoeher, dazu jede volle Sekunde ein Klick. Ein Tonspurwechsel ist also hoerbar, ein
  vertauschter Kanal messbar, und Klick gegen Blitzfeld zeigt den Versatz von Bild und Ton.
- **Untertitel**: `U01 00:00:01.000` usw. zu den Zeiten im Soll; die erzwungene Spur zeigt
  `F01 00:00:05.000` von 5 bis 6 s.
- **Faelle**: H.264 1080p23,976 (drei Tonspuren, zwei Untertitel, vier Kapitel), HEVC HDR10 2160p
  (HDR-Rueckfall), PAL 25 fps mit SAR 64:45 (Seitenverhaeltnis), 1080i29,97 mit hartem 3:2-Pulldown
  (Halbbilder, Muster 2, 3, 2, 3), dieselben als M2TS, ein BDMV mit zwei Clips (Uebergang bei 6,006 s
  ohne Sprung im Zaehler) und ein VIDEO_TS mit zwei Kapiteln (zweites bei 6,0 s).

Den Server selbst prueft `protokoll-pruefen` (Pruefpunkt S40 vergleicht Technik, Kapitel und Bytes mit
den Sollwerten). Fuer den Client gibt es noch keine automatische Pruefung. Bis der Pruefserver die
Anfragen aufzeichnet (`konformitaet.md` 3.1), arbeitet der Entwickler die Pruefschritte T01 bis T21
und T29 aus `konformitaet.md` 3.2 von Hand durch und belegt sie mit Log und Bildschirmfoto. Hilfreich
ist ein Log des Clients, das jede Anfrage mit Methode, Pfad (ohne `zugang`), Status und Zeit festhaelt.
T07 (Abstand >= 150 ms), T11 (nur Range-Anfragen) und T19 (Meldung hoechstens alle 10 s) lassen sich
daraus direkt ablesen.

Ohne TLS am Beispielserver bleiben T05 (K3) und T12 (`307`) offen; dafuer einen echten Server nehmen.

## 11. Pruefbericht

Den Bericht ueber einen Lauf meldet der Client mit `PUT /titel/{titel_id}/pruefberichte` (Recht
`pflegen`, also mit einem Token, der es hat). Je Fassung, Geraetemodell und Software haelt der Server
nur den neuesten Bericht. Schema `Pruefbericht` in `openapi.yaml`, Ebenen in `docs/pruefstand.md`:

```json
{
  "datei_id": "dat-0106",
  "geprueft_am": "2026-11-09T18:30:00Z",
  "pruefplan": "1",
  "geraet": { "modell": "MacBook Pro (M3)", "art": "web", "ausgabe": "eingebautes Display, SDR" },
  "software": { "name": "mein-client", "version": "0.3.0 (17)", "system": "macOS 27.0",
                "engine": "Safari 27 <video>" },
  "ebenen": ["referenz_disc"],
  "ergebnis": "abweichungen",
  "abweichungen": [
    { "merkmal": "kapitel", "soll": 5.0, "ist": 5.047, "schwere": "soll", "zeit": 5.0,
      "meldung": "Sprung zu Kapitel 3 landet auf Bild 121 statt 120" }
  ],
  "nicht_geprueft": [ { "merkmal": "audio_kanaele", "grund": "Browser mischt 5.1 auf Stereo" } ],
  "menues": "nicht_geprueft"
}
```

- `ebenen`: `referenz_disc` fuer die Testmedien, `innen` fuer Messungen ueber die App-Steuerung,
  `referenzvergleich` gegen ffmpeg, `aussen` per HDMI-Aufnahme.
- `abweichungen` ist leer genau dann, wenn `ergebnis` `bestanden` ist. `merkmal` ist eine offene Liste
  (`dauer`, `kapitel`, `bildrate`, `aufloesung`, `hdr`, `audio_spur`, `audio_kanaele`,
  `audio_versatz`, `untertitel_zeit`, `untertitel_spur`, `sprung`, `fortsetzen`).
- `menues` ist immer `nicht_geprueft`: Disc-Menues spielt der Server nicht ab.

Der Beispielserver nimmt den Bericht an (`200`, mit `id`) und liefert ihn unter
`GET /titel/{id}/pruefberichte` wieder aus. Fuer das Zeichen gehoert dazu der Bericht der
Pruefschritte aus Abschnitt 10 mit Client-Version (`konformitaet.md` 3.3).

## 12. Abweichungen dokumentieren

Was eine Plattform nicht erlaubt, steht offen im Bericht, mit dem Ersatz. Der Referenz-Client macht
es vor (`clients/referenz-web/LIESMICH.md`, Abschnitt "Abweichungen von konformitaet.md"):

| Nr. | Abweichung im Browser | Ersatz |
|---|---|---|
| K3 | Die Seite sieht das Zertifikat nicht. | Der Entwicklungsserver pinnt den SPKI; unter `/web/` des Servers schuetzt die Verbindung, der der Nutzer beim ersten Aufruf vertraut hat. Die Kopplungsansicht zeigt den Fingerabdruck zum Vergleich. |
| K4 | Kein Schluesselbund, nur `localStorage`. | Entkoppeln widerruft den Token und loescht den Eintrag. |
| G7 | `User-Agent` laesst sich nicht setzen. | Name und Version in `client` der Kopplung. |
| – | Keine Ereignisse (SSE): `EventSource` sendet keinen `Authorization`-Kopf. | Fuer Stufe A nicht noetig; mit `fetch` und Stream ginge es. |

## Verweise

| Was | Wo |
|---|---|
| REST-Schnittstelle, Schemas, Beispiele | `protokoll/openapi.yaml` |
| Anforderungen, Stufen, Pruefschritte | `protokoll/konformitaet.md` |
| MCP-Werkzeuge (fuer Skript-Clients) | `protokoll/mcp.md` |
| Referenz-Client | `clients/referenz-web/` (`kern/*.js`, Tests in `test/`) |
| Testmedien, Server-Pruefung, Container | `pruefen/LIESMICH.md` |
| Pruefstand, Ebenen, Merkmale | `docs/pruefstand.md` |
