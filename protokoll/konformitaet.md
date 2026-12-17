# Konformitaet fuer Fremd-Clients (Protokoll 1.0.0-rc.1)

Was ein Client mindestens koennen muss, um als kompatibel zu gelten (docs/analyse.md Abschnitt 7.4),
und wie das geprueft wird. Grundlage sind `openapi.yaml` (REST, Protokoll `1.0.0-rc.1`) und
`mcp.md`. Die Pruefung soll ein Entwickler allein gegen einen Pruefserver mit synthetischen Testdaten
durchfuehren koennen; das Ergebnis ist ein Pruefbericht, den er mit der Bitte um das Zeichen einreicht.

Begriffe: **MUSS** ist Pflicht fuer die Stufe, **SOLL** wird im Bericht ausgewiesen, aber nicht
verlangt, **KANN** ist frei. Der Wortlaut des Zeichens ("kompatibel mit <Produktname>") steht fest,
sobald der Name feststeht; der Client darf den Produktnamen nicht als eigenen Namen tragen
(docs/analyse.md Abschnitt 10).

## 1. Stufen

| Stufe | Kurz | Wofuer |
|---|---|---|
| **A: Abspielen** | finden, koppeln, suchen, abspielen, Stand merken | Mindestmass fuer das Zeichen |
| **B: Steuerbar** | A plus Fernsteuerung ueber Ereignisse | Client darf als "steuerbar" gefuehrt werden (Ziel fuer `wiedergabe_starten`) |
| **C: Pflege** | B plus Zuordnung pruefen und aendern | Verwaltungs-Clients, Web-Oberflaechen |

Ein reiner Skript- oder MCP-Client faellt nicht unter das Zeichen; fuer ihn gilt nur Abschnitt 2.1.

## 2. Mindestanforderungen

### 2.1 Grundlagen (alle Stufen)

| Nr. | Anforderung | |
|---|---|---|
| G1 | Spricht nur `/api/v1/...` und prueft vorher `GET /server`: `protokoll_versionen` muss eine Version mit Hauptnummer 1 enthalten (Vorabversionen wie `1.0.0-rc.1` zaehlen dazu), sonst klare Meldung "Server zu alt/zu neu" statt Fehlverhalten. Eine hoehere Nebenversion des Servers ist kein Fehler; fehlt einem aelteren Server eine Operation, kommt `404` (Versionsregel in openapi.yaml). | MUSS |
| G2 | Ignoriert unbekannte Felder in Antworten und unbekannte Werte in offenen Listen (z. B. neue `erweiterungen`, neue Ereignistypen). Unbekannte Enum-Werte bei `status`, `art`, Codecs fuehren nicht zum Absturz. | MUSS |
| G2a | Sendet nur die aktuellen Namen; ein Kopf `Deprecation` in einer Antwort zeigt, dass er einen alten Namen benutzt hat (Log-Hinweis fuer den Entwickler, kein Fehler fuer den Nutzer). | SOLL |
| G3 | Wertet Fehler nach `code` aus `application/problem+json` aus, nicht nach `title`/`detail`. Zeigt `detail` dem Nutzer, wenn kein eigener Text passt. | MUSS |
| G3a | Texte des Servers (`detail`, Gründe und Vorschlag im Aushandeln, `grund` der Prüfliste, `wert` von Belegen, `meldung` von Aufträgen) übersetzt er nach `<feld>_code` und setzt `<feld>_werte` ein (protokoll/meldungen.md). Für einen unbekannten Code zeigt er den deutschen Text; er wertet keinen Text aus. | SOLL |
| G4 | Behandelt `401` (Token ungueltig -> neu koppeln anbieten), `403` (Recht fehlt -> Hinweis), `404`, `409`, `429`/`503` mit `Retry-After`. | MUSS |
| G5 | Nutzt fuer Listen den Cursor (`weiter`), nimmt nicht an, dass eine Seite alles enthaelt. | MUSS |
| G6 | Rechnet Dauern und Positionen in Sekunden, Zeitpunkte als RFC 3339 UTC. | MUSS |
| G7 | Schickt `User-Agent` mit Client-Name und Version. | SOLL |
| G8 | Haelt sich an Rate-Limits: Suche hoechstens alle 150 ms waehrend des Tippens, Zustandsmeldungen hoechstens 1/s. | MUSS |

### 2.2 Finden, Koppeln, Sicherheit (Stufe A)

| Nr. | Anforderung | |
|---|---|---|
| K1 | Findet Server per DNS-SD `_cinevia._tcp` (Clients von vor der Umbenennung: `_filmhort._tcp`, das der Server weiter ankuendigt; ein Client sucht beide und fasst Treffer mit gleicher `server_id` zusammen) und liest die TXT-Eintraege `version`, `name`, `tls`, `fingerprint`, `pfad` (bei `tls=0` ohne Fingerabdruck, Verbindung mit `http`); steht `server_id` im TXT, ordnet er einen schon gekoppelten Server mit neuer Adresse daran zu (fehlt sie, wie bisher erst nach `GET /server`). Zusaetzlich manuelle Eingabe von Adresse und Port. Die Erreichbarkeit darf er leicht mit `GET /gesundheit` (ohne Token) proben, bei `404` mit `GET /server`. | MUSS (manuell), SOLL (DNS-SD) |
| K2 | Koppelt ueber `POST /pairing` und `POST /pairing/{id}/bestaetigen` mit dem sechsstelligen Code. Zeigt dem Nutzer, wo der Code erscheint. | MUSS |
| K3 | TLS: vergleicht den Schluessel-Fingerabdruck (SHA-256 des SPKI, Base64, `schluessel_fingerabdruck`) mit TXT `fingerprint` bzw. der Pairing-Antwort und speichert ihn (Trust on first use). Der Wert uebersteht die Erneuerung des Zertifikats mit demselben Schluessel. Bei spaeterer Abweichung bricht der Client ab und warnt; er akzeptiert ein geaendertes Zertifikat nur nach ausdruecklicher Bestaetigung. | MUSS |
| K4 | Speichert den Token im sicheren Speicher der Plattform (Schluesselbund, Android Keystore, Credential Locker), nie im Klartext in Einstellungen oder Logs. | MUSS |
| K5 | Bietet "Geraet entkoppeln" an (`DELETE /tokens/{id}` fuer den eigenen Token). | SOLL |
| K6 | Gibt `zugang`-URLs nicht weiter (kein Teilen, kein Log), nutzt sie nur fuer die Wiedergabe. | MUSS |

### 2.3 Katalog und Suche (Stufe A)

| Nr. | Anforderung | |
|---|---|---|
| S1 | Suche ueber `GET /titel?suche=` waehrend des Tippens, mit Abbruch ueberholter Anfragen. | MUSS |
| S2 | Zeigt den Zuordnungsstatus sichtbar an, wenn er nicht `bestaetigt` ist (Kennzeichen "Vorschlag" bzw. "offen"). Ein Client darf unbestaetigte Titel nicht als gesichert darstellen. | MUSS |
| S3 | Zeigt Titel mit `verfuegbar: false` als nicht abspielbar an, statt sie auszublenden oder beim Abspielen zu scheitern. | MUSS |
| S4 | Serienfolgen nach `serie.staffel`/`serie.folge` gruppiert. | SOLL |
| S5 | Bilder ueber `/titel/{id}/bilder/{art}?breite=` in passender Groesse, mit `If-None-Match`. | SOLL |
| S6 | Hintergrund und Logo (seit Server-Sitzung 73): Querformat-Karten und Kopfbereich nehmen `hintergrund` aus `TitelKurz` bzw. `Titel.bilder` (jede `hintergrund_herkunft`, auch `standbild`), den Schriftzug aus `logo` (PNG, freigestellt) und ohne ihn den Titel als Text; ein fehlendes Feld heisst "kein Bild", nie `404` abwarten. Bei `logo_nachweis`/`hintergrund_nachweis` mit `nennung` (TMDB) die Nennung zeigen. Der Beispielserver liefert `logo` aus `<demo>/logo/<titel-id>.png`. | SOLL |

### 2.4 Wiedergabe (Stufe A)

| Nr. | Anforderung | |
|---|---|---|
| W1 | Handelt vor jeder Wiedergabe mit `POST /wiedergabe/aushandeln` aus und meldet dabei ehrlich, was das Geraet kann (nur Codecs, die es wirklich dekodiert oder durchreicht; `max_bitrate` gemessen oder konservativ). Bekannte Abhaengigkeiten der Plattform meldet er als `regeln` (z. B. webOS: kein DTS ab 2160p), statt einen Codec ganz wegzulassen. Kein Raten anhand von Dateiendungen. | MUSS |
| W2 | Nimmt das erste Angebot, sofern der Nutzer nichts anderes waehlt. `eingeschraenkt` wird mit den `einschraenkungen` angezeigt (z. B. "DV 7 als HDR10", "DTS-HD nur als Kern"). | MUSS |
| W3 | Ist `angebote` leer, zeigt der Client die Gruende aus `abgelehnt` und den `vorschlag` an, statt einen Fehler ohne Erklaerung. | MUSS |
| W4 | Spielt `protokoll: range` per HTTP Range: Anfragen mit `Range`, korrekte Behandlung von `206`, `200` (Server ohne Range -> Abbruch mit Meldung), `416`, `307` (Foederation, `Location` folgen, `zugang` beibehalten), `503` (Quelle offline). Spulen ueber neue Range-Anfragen, nicht durch Laden der ganzen Datei. | MUSS |
| W5 | Spielt mindestens eine der Arten `original` (mkv oder mp4) oder `remux` (HLS). Ein Client, der nur HLS kann, meldet `container: ["hls"]` und erhaelt nur Remux-Angebote. | MUSS |
| W6 | Untertitel: zeigt eingebettete Untertitel selbst oder nutzt `/dateien/{id}/untertitel/{spur}` (WebVTT oder Bild-Zeitplan). Erzwungene Untertitel (`erzwungen: true`) der gewaehlten Tonsprache werden standardmaessig gezeigt. | MUSS |
| W7 | Kapitel aus `/dateien/{id}/kapitel` (oder aus dem Container), Sprung zu Kapiteln. | SOLL |
| W8 | Tonspurwahl nach `sprachen` des Nutzers; wechselbar waehrend der Wiedergabe. | MUSS |
| W9 | Kein eigenes Transkodieren auf dem Server anstossen; Umwandlungen nur als Auftrag (`POST /auftraege`) und nur auf Wunsch des Nutzers. | MUSS |

### 2.5 Fortschritt (Stufe A)

| Nr. | Anforderung | |
|---|---|---|
| F1 | Liest vor dem Start `GET /fortschritt/{titel}` und bietet "Fortsetzen bei ..." an. | MUSS |
| F2 | Meldet den Stand mit `PUT /fortschritt/{titel}` beim Pausieren, Stoppen, Verlassen und waehrend der Wiedergabe hoechstens alle 10 s; `geaendert_am` ist die Uhrzeit des Geraets. | MUSS |
| F3 | Behandelt `409 fortschritt_veraltet`: uebernimmt `aktuell`, ueberschreibt nicht blind. | MUSS |
| F4 | Haengt den Stand an den Titel, nicht an die Datei (Fassungswechsel behaelt die Position). | MUSS |

### 2.6 Steuerbar (Stufe B)

| Nr. | Anforderung | |
|---|---|---|
| B1 | Haelt waehrend der Laufzeit eine Verbindung zu `GET /ereignisse` mit dem Geraete-Token, setzt nach Abbruch mit `Last-Event-ID` fort, verbindet mit wachsender Wartezeit (1, 2, 4 ... hoechstens 60 s) neu. Bei `strom.luecke` laedt er seinen Zustand neu. | MUSS |
| B2 | Fuehrt `geraet.befehl` aus: `starten` (mit Aushandeln wie W1), `pause`, `weiter`, `stopp`, `springen`, `relativ`, `kapitel`, `audio_spur`, `untertitel`. Unbekannte Befehle ignoriert er und meldet `fehler` im Zustand. | MUSS |
| B3 | Meldet seinen Zustand mit `PUT /geraete/{id}/zustand` bei jedem Wechsel sofort, sonst hoechstens 1/s, und `fehler` mit `meldung`, wenn ein Befehl scheitert. | MUSS |
| B4 | Meldet seine Faehigkeiten mit `PATCH /geraete/{id}` nach jedem Update der App und bei geaenderter Ausgabe (z. B. anderer AV-Receiver). | MUSS |
| B5 | `lautstaerke` umsetzen, wo die Plattform es erlaubt. | KANN |
| B6 | Eine Geraeteliste (Steuer-App, Verwaltung) zeigt `status: entkoppelt` als solches, bietet entkoppelten Geraeten keine Befehle an und das Entfernen mit `DELETE /geraete/{id}`. Unbekannte `status`-Werte gelten wie `entkoppelt`. | SOLL |

### 2.7 Pflege (Stufe C)

| Nr. | Anforderung | |
|---|---|---|
| P1 | Pruefliste aus `GET /pruefen`, je Titel mit `grund` und Belegen (`passt` gruen/rot/grau). | MUSS |
| P2 | Setzt Zuordnungen mit `PUT /titel/{id}/identitaet` und `If-Match`; behandelt `412` (neu laden, Aenderung zeigen) und `409 titel_gesperrt` (Entsperren nur nach Rueckfrage). | MUSS |
| P3 | Bestaetigen ist eine eigene, ausdrueckliche Handlung des Nutzers; kein automatisches Bestaetigen von Vorschlaegen. | MUSS |
| P4 | Scans (`POST /quellen/{id}/scannen`) mit Fortschritt aus `scan.*`-Ereignissen. | SOLL |

## 3. Pruefplan

### 3.1 Pruefserver

Ein Server im Pruefmodus (`--pruefmodus`, geplant) mit festen synthetischen Daten, die alle Faelle
unten ausloesen. Die Faelle entsprechen dem MCP-Beispielkatalog (`FilmhortMCP/Sources/Beispielkatalog`):

| Testdatum | Zweck |
|---|---|
| Film, bestaetigt, MKV H.264 + DTS-HD (en) + AC-3 (de) + PGS, Fortschritt 2712 s | Normalfall, Tonspurwahl, eingeschraenktes Angebot |
| Zwei Serienfolgen aus einem Abbild, Vorschlag, nur DTS-Ton | Gruppierung, Ablehnung ohne DTS, `abbild_inhalt` |
| DVD-Abbild, offen, MPEG-2 + VobSub | Status offen, MPEG-2-Ablehnung, Bild-Untertitel |
| UHD-Abbild, offen, HEVC HDR10 + DV 7, TrueHD Atmos, ueber Leitung mit 40 Mbit/s | HDR-Rueckfall, Bitrate, Umwandlungsvorschlag |
| UHD-MKV, offen, HEVC HDR10 + DV 8, DTS-HD MA (en) + E-AC-3 (de) + PGS | Regeln: DTS ab 2160p (webOS), DV nur aus MP4/HLS (Android TV), Untertitel je Container (Apple TV) |
| Kleine echte Dateien (10 s, synthetisch, im Repo): MKV, MP4, M2TS, .iso, .img | Range-Wiedergabe tatsaechlich abspielen |
| Fehlerschalter | `503` fuer eine Quelle, `307` auf einen zweiten Pruefserver, Zertifikatswechsel, `strom.luecke`, `429` |

Der Pruefserver zeichnet jede Anfrage auf und erzeugt daraus den Bericht (welche Pruefpunkte
beobachtet wurden, mit Zeitpunkt). Was sich nicht beobachten laesst (z. B. "zeigt Kennzeichen an"),
belegt der Entwickler mit einem Bildschirmfoto im Bericht.

### 3.2 Pruefschritte

| ID | Anf. | Schritt | Erwartet | Nachweis |
|---|---|---|---|---|
| T01 | G1 | Pruefserver meldet `protokoll_versionen: ["2.0.0"]` | Client meldet Versionskonflikt, keine weiteren Aufrufe | Log, Bild |
| T02 | G2 | Antworten enthalten Zusatzfelder und Ereignistyp `test.unbekannt` | kein Absturz, normale Anzeige | Log |
| T03 | K1 | Server per DNS-SD ankuendigen | Client listet ihn mit Namen | Bild |
| T04 | K2 | Koppeln, einmal falscher Code, dann richtiger | Fehlermeldung, dann Erfolg; ein Token | Log |
| T05 | K3 | Zertifikat mit neuem Schluessel nach dem Koppeln (und eines mit altem Schluessel) | neuer Schluessel: Client bricht ab und warnt; alter Schluessel: spielt weiter | Log, Bild |
| T06 | G4 | Token serverseitig widerrufen | Client bietet neues Koppeln an | Log, Bild |
| T07 | S1, G8 | "divde" tippen | Treffer "The Divide"; Abstand der Anfragen >= 150 ms; ueberholte Anfragen abgebrochen | Log |
| T08 | S2 | Serienfolge (Vorschlag) und DVD (offen) anzeigen | Kennzeichen sichtbar | Bild |
| T09 | G5 | Katalog mit 120 Titeln, `limit` 50 | Client holt drei Seiten | Log |
| T10 | W1 | Film abspielen | `aushandeln` vor `stream`, Faehigkeiten plausibel fuer das Geraet | Log |
| T11 | W4 | Wiedergabe, dann zweimal weit spulen | Range-Anfragen, keine Vollabrufe | Log |
| T12 | W4 | `307` auf zweiten Server | Client folgt, spielt ab | Log |
| T13 | W4 | Quelle liefert `503` | verstaendliche Meldung, kein Haengen | Bild |
| T14 | W2, W8 | Film mit DTS-HD (en), Client ohne DTS | deutsche AC-3 gewaehlt, Einschraenkung sichtbar | Log, Bild |
| T15 | W3 | DVD (MPEG-2) auf Client ohne MPEG-2 | Gruende und Umwandlungsvorschlag sichtbar; Auftrag nur auf Knopfdruck | Log, Bild |
| T16 | W2 | UHD mit DV 7 auf Client mit HDR10 ohne DV 7, Leitung ausreichend | Angebot `eingeschraenkt`, "als HDR10" sichtbar | Log, Bild |
| T16a | W1, W2 | UHD-MKV mit DTS-HD auf einem Client mit Regel "kein DTS ab 2160p" | E-AC-3 gewaehlt, Einschraenkung mit `regel` sichtbar | Log |
| T17 | W6 | Film mit PGS auf Client ohne PGS-Renderer | Untertitel ueber Bild-Zeitplan sichtbar und zeitrichtig (+-100 ms) | Bild, Log |
| T18 | W6 | erzwungene Untertitel in der Tonsprache | standardmaessig an | Bild |
| T19 | F1, F2 | Film fortsetzen, 60 s spielen, pausieren | Angebot "Fortsetzen bei 45:12"; `PUT /fortschritt` beim Pausieren, waehrenddessen <= alle 10 s | Log |
| T20 | F3 | Server haelt juengeren Stand | Client uebernimmt `aktuell` | Log |
| T21 | F4 | Fassung wechseln (MKV -> Abbild) | Position bleibt | Log |
| T22 | B1 | Ereignisstrom serverseitig trennen | Wiederverbindung mit `Last-Event-ID`, Wartezeit waechst | Log |
| T23 | B1 | `strom.luecke` senden | Client laedt Zustand neu | Log |
| T24 | B2, B3 | `POST /geraete/{id}/wiedergabe` von aussen, dann `pause`, `springen`, `untertitel` aus | Ausfuehrung, Zustandsmeldung je Befehl < 1 s | Log |
| T25 | B2 | Befehl `test.unbekannt` | ignoriert, Zustand `fehler` mit Meldung | Log |
| T26 | B4 | App neu starten | `PATCH /geraete/{id}` mit Faehigkeiten | Log |
| T27 | P2 | Zwei Clients aendern denselben Titel | zweiter bekommt `412`, laedt neu | Log |
| T28 | P2, P3 | gesperrten Titel aendern | Rueckfrage vor `gesperrt: false`; kein automatisches Bestaetigen | Log, Bild |
| T29 | K4, K6 | Speicherorte des Tokens und Logs des Clients ansehen | Token nur im sicheren Speicher, keine `zugang`-URLs in Logs | Bericht |

Stufe A: T01 bis T21 und T29 (T03 nur, wenn DNS-SD umgesetzt), Stufe B zusaetzlich T22 bis T26,
Stufe C zusaetzlich T27 und T28.

### 3.3 Ablauf

1. Entwickler startet den Pruefserver lokal (Container oder Binary), koppelt den Client.
2. Pruefschritte in der Reihenfolge der Tabelle; der Pruefserver schaltet die Fehlerfaelle auf
   Zuruf (`POST /pruefmodus/fall/{id}`, nur im Pruefmodus vorhanden).
3. Pruefserver schreibt den Bericht (JSON und Markdown); der Entwickler ergaenzt die Bilder.
4. Einreichung mit Client-Version. Das Zeichen gilt fuer die Hauptversion des Protokolls; bei einer
   neuen Nebenversion genuegt ein erneuter Lauf der automatischen Schritte.

### 3.4 Server pruefen (`pruefen/`)

Die Gegenrichtung: ob ein Server das haelt, worauf sich Clients nach Abschnitt 2 verlassen. Das
Programm `protokoll-pruefen` im Paket `pruefen/` fuehrt die Punkte unten gegen eine Server-URL aus und
schreibt den Bericht als Markdown und JSON (Aufruf in `pruefen/LIESMICH.md`). Ohne `--token` koppelt
es sich selbst; den Code liest es aus dem Log des Servers (`--pairing-log`) und widerruft das Token
am Ende wieder. Exit-Code 0, wenn kein MUSS-Punkt abweicht.

| Nr. | Punkt | | Bezug |
|---|---|---|---|
| S01 | `GET /server` ohne Token: `200`, Schema `ServerAuskunft`, Hauptversion 1, keine Katalogdaten | MUSS | G1 |
| S02 | `HEAD /server`: `200` ohne Koerper, gleiche Content-Length | SOLL | |
| S03 | bei TLS: `schluessel_fingerabdruck` ist Base64 von 32 Bytes und gleich dem SPKI-Hash des gezeigten Zertifikats | MUSS | K3 |
| S04 | ohne Token: `401` `nicht_angemeldet` als Problem Details, `WWW-Authenticate: Bearer` | MUSS | G3, G4 |
| S05 | falsches Token: `401` `nicht_angemeldet` | MUSS | G4 |
| S06 | unbekannter Pfad: `404` `nicht_gefunden` | MUSS | G3 |
| S07 | falsche Methode: `405` `methode_nicht_erlaubt` mit `Allow` | MUSS | |
| S08 | `POST /pairing`: `201`, `PairingVorgang` mit `wartet`, `code_laenge` 6, `gueltig_bis` in der Zukunft, bei TLS mit Fingerabdruck; `GET /pairing/{id}` gleich | MUSS | K2 |
| S09 | `POST /pairing` mit falschem Typ: `400` `ungueltige_anfrage` | MUSS | |
| S10 | falscher Code: `400` `code_falsch`; unbekannter Vorgang: `404` | MUSS | T04 |
| S11 | richtiger Code: `200` `PairingErgebnis` mit Token und mindestens `lesen`, `abspielen`; danach `gekoppelt`, zweite Bestaetigung `410` `pairing_abgelaufen`; Token traegt | MUSS | T04 |
| S12 | Suche mit Tippfehler (ein Buchstabe fehlt im laengsten Wort eines Titels) findet den Titel unter den ersten drei | MUSS | S1, T07 |
| S13 | alle Seiten mit `weiter` (erste mit `limit=1`, dann so gross, dass es etwa 50 Seiten werden): keine Doppelten, Anzahl gleich `gesamt`; `limit=0` gibt `400` | MUSS | G5, T09 |
| S14 | `GET /titel/{id}`: Schema `Titel`, `ETag`; unbekannter Titel `404` | MUSS | |
| S15 | Aushandeln mit breitem Profil fuer bis zu zehn Titel: jedes Angebot passt zu den gemeldeten Containern, Codecs, HDR, Audio und `max_bitrate`; nach `rang` sortiert; eingeschraenkt nur mit Gruenden | MUSS | Abschnitt 4 |
| S16 | Aushandeln, wenn nichts passt: keine Angebote, jede abgelehnte Fassung mit Grund | MUSS | |
| S17 | Aushandeln mit Regel `wenn {}` `nur {audio: [aac]}`: kein anderer Ton im Angebot, ein Grund nennt `regel: 0` | MUSS | Abschnitt 4 |
| S18 | `HEAD /dateien/{id}/stream`: `Accept-Ranges: bytes`, Content-Length, starker `ETag`, `Last-Modified`, Content-Type | MUSS | W4 |
| S19 | `bytes=0-1023`: `206`, `Content-Range: bytes 0-1023/<n>`, 1024 Bytes | MUSS | W4 |
| S20 | `bytes=512-1535` (gleiche Bytes wie in S19), `bytes=-100`, `bytes=<n-10>-`, Ende hinter der Datei wird gekuerzt | MUSS | W4 |
| S21 | `bytes=<n>-`: `416` `bereich_unerfuellbar`, `Content-Range: bytes */<n>` | MUSS | |
| S22 | `If-Range` mit passendem ETag: `206`; mit fremdem: `200` mit ganzer Laenge | MUSS | |
| S23 | Stream ohne Token: `401` | MUSS | K4 |
| S24 | `GET /ereignisse`: `text/event-stream`, innerhalb von 25 s Lebenszeichen oder Ereignis; jedes `data` ist ein `Ereignis` | MUSS | B1 |
| S38 | Sprachen der Spuren (bis zu 20 Titel) und der Angebote sind ISO 639-2/B (`ger`, nicht `de` oder `deu`); Aushandeln fuer einen Titel mit deutschem Ton mit `sprachen` `[de]`, `[ger]`, `[deu]`, `[de-DE]` meldet nie den Grund `sprache` | MUSS | W8 |
| S41 | Nennt der Server `abbild_inhalt`: fuer ein `.iso`/`.img` unter den ersten 100 Titeln (Blu-rays zuerst, dazu mindestens eine DVD) liefert `GET /dateien/{id}/inhalt/` ein `AbbildOrdner` mit leerem `pfad` und `BDMV` oder `VIDEO_TS`, `/inhalt/BDMV%2F` den Ordner mit `pfad` `BDMV/`, nach Namen sortiert, `groesse` genau bei Dateien. Aushandeln mit M2TS und MPEG-PS ohne `iso`/`img`: jedes Angebot fuer ein Abbild ist `abbild_inhalt`, `range`, bei Blu-ray `container: m2ts` und die ersten 1920 Bytes M2TS-Pakete (0x47 alle 192 Bytes), bei DVD `container: mpeg_ps` und ein Pack-Kopf `00 00 01 BA` am Anfang; `url` auf `/inhalt/` oder `/titelstrom`. Ohne Abbild oder Erweiterung: uebersprungen; ohne ein solches Angebot nur Hinweis | SOLL | docs/offen.md 47 |
| S45 | Nennt der Server `hls_remux`: fuer eine Blu-ray-Fassung aus S41 mit H.264/HEVC und AC-3, E-AC-3 oder AAC (auch als Kern) ergibt das Aushandeln nur mit `hls` und `mp4` ein Angebot `remux`; `master.m3u8` hat `#EXT-X-STREAM-INF`, die Summe der `EXTINF` in `v.m3u8` liegt hoechstens 1 s neben `technik.dauer`, `v-init.mp4` beginnt mit `ftyp`, `v-1.m4s` mit `moof`. Nennt der Server `hls_abbild` (seit Server-Sitzung 75), ergibt dieselbe Fassung mit `m2ts` und `hls` genau zwei Angebote, `abbild_inhalt` und `remux`. Ohne solche Fassung: uebersprungen, ohne Angebot nur Hinweis | SOLL | docs/offen.md 47, Auftrag 69 |
| S46 | `GET /dateien/{id}/versatz` einer Fassung: `Versatz` mit `datei_id`, Werte in der Grenze; `PUT` nur mit `ton_ms` behaelt `untertitel_ms`, setzt `geaendert_am`, `GET` danach gleich; `untertitel_ms` ueber der Grenze: `400 feld_ungueltig` mit `feld`; danach den alten Wert wiederherstellen. Ohne Endpunkt: uebersprungen | SOLL | docs/offen.md 53 |
| S47 | Erster Titel mit `genres` in der Kurzfassung: `GET /titel/{id}?sprache=de` hat `metadaten` mit `textsprache` `ger` und denselben `genres`; `genre_ids` gleich lang, `besetzung` hoechstens 10, `fsk` eine FSK-Stufe, `erscheinungsdatum` `JJJJ` oder `JJJJ-MM-TT`, `imdb_id` `tt<Ziffern>`, `sprache` ISO 639-2/B; `sprache=eng` und `Accept-Language: en-US` geben `textsprache` `eng`; `sprache=xx`: `400`. Mit `metadaten.familien`: die Kurzfassung beginnt mit den Familiennamen (ohne `sonstiges`), Namen nach `protokoll/genre-familien.md` in der Textsprache. Ohne Titel mit Metadaten: uebersprungen | SOLL | docs/offen.md 55 |
| S48 | `GET /genres`: `GenreListe`, jede `anzahl` mindestens 1, absteigend sortiert; `GET /titel?genre=<id>` des haeufigsten Genres liefert genau `anzahl` Titel, alle mit dem Namen in `genres`; `jahr_von=1900&jahr_bis=2100&sortierung=-jahr` nur Titel mit `jahr`, absteigend; `sortierung=laufzeit` aufsteigend; `fsk=7`, `sortierung=bewertung`, `jahr_von` nach `jahr_bis`, `jahr_von=99`: `400 ungueltige_anfrage`. Mit Familien (`genres` je Eintrag): `sonstiges` zuletzt, Namen nach `protokoll/genre-familien.md`, `sprache=en` dieselben Familien mit englischen Namen, `genre=` mit dem englischen Namen der ersten Familie und mit der Q-ID eines ihrer Genres liefert Titel. Ohne `/genres` (404 `pfad_unbekannt`) oder ohne Genres: uebersprungen | SOLL | docs/offen.md 55, 57 |
| S49 | Merkliste des Kontos (Token aus `--token`): fuer den ersten Titel, der noch nicht auf der Liste steht, `PUT /listen/merkliste/{id}` `201`, zweites `PUT` `200` mit demselben `hinzugefuegt_am`; `GET` des Eintrags `200`; `GET /listen/merkliste` hat ihn als neuesten mit `titel` in der Kurzform; `GET /titel` traegt `gemerkt: true`; `GET /listen/<unbekannt>` `404`; `DELETE` zweimal `204`, dazwischen `GET` des Eintrags `404`. Ohne `/listen` (404 `pfad_unbekannt`) oder Token ohne `abspielen`: uebersprungen | SOLL | docs/offen.md 57 |
| S50 | Rechte-Matrix (`protokoll/rechte.md`, `x-recht` in openapi.yaml): jede geschuetzte Operation ohne Token `401`, jede Operation, deren Recht dem `--token` fehlt (Rechte aus `GET /ich`), `403`. Schickt nur Anfragen, die abgewiesen werden muessen; Operationen mit `404 pfad_unbekannt` gelten als nicht umgesetzt (Hinweis), Pfade, deren Recht vom Objekt abhaengt (eigenes Geraet, eigenes Token), bleiben aussen vor | MUSS | protokoll/rechte.md |
| S51 | Bilder: aus den ersten 40 Detailansichten `bilder.poster` und `bilder.hintergrund`, dazu `poster` und `hintergrund` der Serien; bis zu 8 Hintergruende und 8 Poster laden: `200`, Content-Type `image/*`, die Bytes sind JPEG, PNG oder WebP und passen zum Content-Type (`Bildmasse.typ` aus FilmhortProtokoll), Breite und Hoehe lesbar, ein Hintergrund ist quer (mindestens 4:3; quere Poster nur Hinweis). Ein Hintergrund, den die Detailansicht nicht nennt, und eine unbekannte Bildart geben `404 nicht_gefunden`. Ohne Bilder: uebersprungen | SOLL | docs/offen.md 59, 60 |
| S52 | Profile: `GET /profile` mit genau einem Standardprofil, ohne Feld `pin`; `profil_id` aus `GET /ich` steht in der Liste; `GET /profile/{id}` wie in der Liste, ein unbekanntes `404`. Mit `pflegen` und `steuern`: Pruefprofil mit FSK 0 und PIN anlegen (`201`, `pin_gesetzt`, PIN nicht in der Antwort; Farbe `rot` gibt `400`), `PATCH /ich` mit falscher PIN `403 pin_falsch`, mit richtiger `200`; danach zeigt `/titel` dieselben Titel wie `/titel?fsk=0` und ein Titel darueber gibt `403 altersfreigabe`, ebenso eine Datei nur dieses Titels (`/dateien/{id}`, `/stream` mit Range, `/kapitel`) und sein Poster (oder `404`, Hinweis); `/serien` nennt keine neue Serie, und eine Serie, die dort fehlt, gibt fuer `bilder/poster` (wenn es das Bild gibt) und `folgen` `403 altersfreigabe`; Hinweis mit der Zeit von 30 Range-Anfragen ohne und mit FSK-Profil (Kosten der Mediensperre); zurueckwechseln, Profil loeschen (`204`, danach `404`). Ohne die Rechte nur die Lesepruefung | SOLL | docs/offen.md 59 |
| S43 | `GET /serien`: `Serienliste` ohne doppelte IDs; je Serie zaehlen die Staffeln (aufsteigend) zusammen `folgen`, `gesehen` hoechstens `folgen`, `erste_folge` mit `serie`. Fuer die ersten 5 Serien liefert `/serien/{id}/folgen` so viele Folgen, nach Staffel und Folge sortiert, die erste ist `erste_folge`, `naechste_folge` ist darunter; `?staffel=` der letzten Staffel gibt genau deren Folgen. Unbekannte Serie: `404`. Ohne `/serien` (404): uebersprungen | SOLL | docs/offen.md Nachtrag b |
| S44 | `GET /pruefen`: je Gruppe in `gleiche_filme` mindestens zwei Filme ohne Serie, `grund` gesetzt, kein Titel in zwei Gruppen, `tmdb_id` passt zu den Titeln, keine verschiedenen Jahre; `?titel=` nennt nur dessen Gruppen. `POST /pruefen/gleiche-filme` mit unbekannter `entscheidung` und mit nur einem Titel `400`, mit unbekanntem Titel `404`, ohne Token `401` (entscheidet nichts). Ohne `gleiche_filme`: uebersprungen | SOLL | docs/offen.md 36 |
| S54 | `GET /titel?limit=1&weiter=<weiter>` gibt `400` (der Parameter heisst `nach`; `200` mit der ersten Seite ist eine Abweichung), `nach=<weiter>` die zweite Seite; `GET /quellen` mit jeder `quelle_id` aus den Speicherorten des ersten Titels, `GET /quellen/{id}` und `404` fuer eine unbekannte; `GET /titel?umwandlung=moeglich` nur Eintraege mit `umwandlung: moeglich`, ebenso `wartet`, `laeuft`, `fertig`; `umwandlung=bald` gibt `400`. Liest nur | SOLL | docs/offen.md 61 |
| S53 | Mit `pflegen`: fuer eine DVD-Fassung (`iso`/`img`, MPEG-2, keine `.mpls`) `POST /auftraege` mit `art: video_umwandeln` und `parameter.nur_sekunden: 10` gibt `201` (oder `200` mit einem vorhandenen, der dann bleibt); `ziel` `h264`/`mkv`; `parameter.abschnitte` lueckenlos von 0 bis `groesse` an 2048 Bytes, Tonstroeme 0x80 bis 0xCF, Untertitel 0x20 bis 0x3F, `farbtabelle` mit 16 Farben; wartend mit `platz` ab 1 und in `GET /auftraege?status=wartet` mit Plaetzen 1, 2, 3, ...; `crf: 40` gibt `400`; `POST /auftraege/stapel` mit diesem DVD-Titel und einem Titel ohne DVD gibt genau einen Eintrag (den offenen Auftrag, nicht doppelt) und den anderen Titel in `abgelehnt` (ist der DVD-Titel schon umgewandelt: kein Eintrag, `abgelehnt` mit `schon_umgewandelt`); `DELETE` gibt `200`, danach `status: abgebrochen`. Rechnet nichts. Ohne DVD oder ohne die Art: uebersprungen | SOLL | docs/offen.md 60 |
| S55 | `GET /server`: ist `last` da, hat `loadavg` drei Werte ab 0, `iowait_prozent` 0 bis 100, `katalog_ms` ab 0 (Werte als Hinweis). Dann je Runde 20 parallele `GET /titel?limit=1` mit demselben Token, bis `429` kommt oder 200 gesendet sind: ohne `429` nur ein Hinweis (die Grenze ist erlaubt, nicht verlangt). Mit `429`: Problem `zu_viele_anfragen`, `Retry-After` in ganzen Sekunden ab 1 (`detail_code` nicht `anfragegrenze`: Hinweis); `GET /dateien/{id}/stream` mit `Range: bytes=0-0` waehrend der Sperre gibt `206` (Medien zaehlen nicht); mit `verwalten` eine Zeile `anfragegrenze` in `GET /audit`; nach `Retry-After` wieder `200`. Der Klient der Pruefung wartet sonst bei jedem `429` `Retry-After` ab (hoechstens dreimal je Anfrage, je bis 10 s) | SOLL | docs/offen.md 62 |
| S56 | Mit `pflegen`: `POST /auftraege/einreihen?probe=1` mit `grenze: 500` gibt `200` mit `probe: true`, ohne `auftrag_id`, `neu` = Zahl der Titel, `uebrig` = `moeglich - neu`, `filme + folgen = neu`, keine Film nach einer Folge; `moeglich` wie `GET /titel?umwandlung=moeglich` (`gesamt`); die Zahl wartender Auftraege bleibt gleich; `grenze: 501` gibt `400`; jeder Eintrag in `uebersprungen` nennt `titel_id` oder `pfad` und einen `grund`, kein Titel steht zugleich in `titel`. Legt nichts an | SOLL | docs/offen.md 63 |
| S57 | `GET /auftraege/uebersicht`: `video` je Status hoechstens `anzahl`, `belegt_video` hoechstens `belegt`, `geschwindigkeit` genau dann, wenn `gemessen` > 0, `wartet_auf` einer von `nachtfenster`, `gleichzeitig`, `tagesgrenze`, mit wartenden `video_umwandeln` ein `naechster_start`, `video.wartet` wie `GET /auftraege?status=wartet&art=video_umwandeln`. Mit `verwalten`: `GET /einstellungen` mit `herkunft` fuer alle Felder und denselben Werten wie die Uebersicht, `PATCH /einstellungen` mit `{}` aendert nichts, `umwandlungen_je_tag: 0` gibt `400` und aendert nichts. Ohne `verwalten` `403` fuer die Einstellungen. Aendert nichts | SOLL | docs/offen.md 64 |
| S58 | `GET /quellen` ohne `verwaiste_sidecars`, `GET /quellen/{id}` mit (Pfade eindeutig); bis zu fuenf Titel daraus, die noch im Katalog stehen, haben einen Speicherort mit diesem Pfad und `erreichbar: false`. `POST /quellen/{id}/aufraeumen?probe=1` teilt genau diese Sidecars in `verschoben` und `bleibt` (`aufraeumen_haengt`), `titel_entfernt` nur aus ihnen, danach dieselbe Liste; unbekannte Quelle `404`, `probe=vielleicht` `400`. Ohne `pflegen` uebersprungen. Aendert nichts | SOLL | docs/offen.md 65 |
| S59 | `GET /titel?verfuegbar=true` nur verfuegbare ohne `verfuegbar_grund`, `?verfuegbar=false` nur nicht verfuegbare mit bekanntem Grund (`abbild_fehlt`, `quelle_nicht_erreichbar`, `wird_kopiert`); beide Teile ueberschneiden sich nicht und ergeben zusammen `gesamt` der ganzen Liste; `verfuegbar=vielleicht` `400`. Liest nur | SOLL | docs/offen.md 66 |
| S60 | `GET /gesundheit` ohne Token `200` mit hoechstens `status`, `version`, `laufzeit_sekunden`, `katalog_bereit`, `einrichtung`, `gruende`, `aktualisierung_verfuegbar` und `sicherung_geprueft` (seit Server-Sitzung 44 erlaubt); `status` `ok` oder `eingeschraenkt` mit Gruenden; `GET /metrics` ohne Token `401`, mit einem Token ohne `messen` `403` (`recht_noetig`, `recht: messen`), mit `messen` `200` im Prometheus-Textformat; kennt der Server `/metrics` nicht, `404` als Hinweis. Liest nur | SOLL | Server-Sitzung 24 |
| S61 | `GET /quellen/{id}/inhalt` ueber alle Seiten (`nach`) nach `pfad` sortiert ohne Doppel, ohne versteckte Pfade, `medienart`, `sidecar` und `verfuegbar_grund` aus den bekannten Werten, `verwaist` nur an Sidecars; `?sidecar=verwaist` nennt genau `verwaiste_sidecars` aus `GET /quellen/{id}`; `pfad=..` und `sidecar=vielleicht` `400`, unbekannte Quelle `404`. `POST /quellen/{id}/scannen` fuer eine unbekannte Quelle `404`, mit `pfad: ../ausserhalb` `400` (legt nichts an). Nur mit `--scannen`: `202` mit Auftrag `art: scan` und `Location`, ein zweiter Scan sofort danach `409 scan_laeuft` mit derselben `auftrag_id` (oder `202`, wenn der erste schon fertig ist), der Auftrag endet `fertig` mit `fortschritt` 1. Am Pi ohne `--scannen` | SOLL | Auftrag 20 Punkt 2 |
| S62 | Erweiterung `untertitel_bilder` in `GET /server`; eine MKV mit PGS- oder VobSub-Spur, sonst ein Abbild oder eine M2TS (`--datei` oder aus `/quellen/{id}/inhalt`, hoechstens 60 angesehen); `503 untertitel_wird_gelesen` mit `Retry-After` und `prozent` in `detail_werte` (auch beim ersten Abruf einer MKV-Bildspur) wartet sie bis 180 s ab: `bilder` nur bei `pgs`/`vobsub`; `format=bilder` `200` `application/json` als `UntertitelBilder` mit `aufloesung`, `nummer` aufsteigend, `start` <= `ende`, Flaeche nicht leer, `bild` = `/api/v1/dateien/{id}/untertitel/{spur}/bilder/{nummer}`; `Accept: application/json` waehlt `bilder`; erstes, mittleres und letztes PNG `200` `image/png` mit Signatur und IHDR-Groesse = `breite` x `hoehe`; unbekannte Nummer `404`, Textspur `406`. Nur lesend; ohne passende Datei uebersprungen | SOLL | Auftrag 20 Punkt 3 |
| S63 | Ohne `suche` kein `treffer_grund`; ein Film aus `GET /titel` mit Jahr und einem Wort ab fuenf Buchstaben: der ganze Titel (auch gross mit Satzzeichen) trifft ihn mit `treffer_grund` `titel` und steht vorn, die ersten vier Buchstaben mit Jahr als `titel`, `titel_anfang` oder `titel_woerter`, zwei vertauschte Nachbarn mit Jahr als `tippfehler`, der Titel mit einem anderen Jahr nicht, mit seinem Jahr als `titel`; ein Titel mit Umlaut auch mit `ae` und ohne Punkte als `titel`; ein Name aus der Besetzung (Metadaten) findet den Titel. Jede Liste: `relevanz` faellt, `titel` vor `titel_anfang` vor `titel_woerter` vor `titel_teilwort` vor `tippfehler` vor `inhalt`. Nur lesend; ohne passenden Film uebersprungen | SOLL | Auftrag 24 Punkt 3 |
| S64 | `einrichtung` in `GET /server` (`offen` oder `fertig`) und gleich in `GET /gesundheit`; `GET /einrichtung/laufwerke` ohne Token `401`; eingerichtet: `POST /einrichtung` `409 schon_eingerichtet` (von ausserhalb des eigenen Netzes `403 nur_lokales_netz`), offen: nicht gesendet; mit `verwalten`: Laufwerke mit absolutem Pfad, `frei` hoechstens `groesse`, Vorschlaege darunter mit Videos, `GET /pairing` nur wartende mit Code, `POST /quellen` mit relativem oder fehlendem Pfad `400`; ohne `verwalten` `403`. Aendert nichts; den Erststart prueft scripts/pruefe-erstinstallation.sh | SOLL | Auftrag 25 Punkt 2 |
| S65 | `GET /aktualisierung` ohne Token `401`; ohne `verwalten` `403`; mit `verwalten`: `version` gleich `software.version` aus `GET /server`, bekannter `zustand` und `weg`, `kanal` leer oder http(s); `aktualisierung_verfuegbar` in `/server` und `/gesundheit` gleich `verfuegbar.version` (fehlt, wenn keine); `POST /aktualisierung/einspielen` mit `0.0.0-pruefung` `409 keine_aktualisierung` (waehrend eines Laufs `aktualisierung_laeuft`), nie `202`. Nie gesendet: `POST /aktualisierung/pruefen` und ein Einspielen ohne `version`. Aendert nichts | SOLL | Auftrag 26 Punkt 3 |
| S66 | Ein Film aus `GET /titel` mit mindestens zwei Woertern (Buchstaben, Ziffern): alle Woerter ohne Leerzeichen treffen ihn als `titel`, die ersten beiden zusammengeschrieben mit dem Rest als `titel` oder `titel_anfang`; `GET /auftraege/uebersicht`: je `umwandler` ein `name`, `zuletzt` hoechstens 15 Minuten alt, ein Umwandler mit `fehlt` und leeren `arten` genau dann, wenn `GET /gesundheit` `umwandler_ohne_werkzeug` nennt (`fehlt` mit `arten`, etwa nur `tesseract`, ist seit Server-Sitzung 34 kein Grund). Nur lesend | SOLL | Auftrag 27 Punkt 3 |
| S67 | Je erreichbare Quelle `GET /quellen/{id}/befunde`: genau die Pfade aus `verwaiste_sidecars` von `GET /quellen/{id}`, nach `pfad` sortiert ohne Doppel; `abbild_fehlt` + `sidecar_verwaist`, `titel_im_katalog`, `mit_kandidat` und `vorschlaege` passen zu den Befunden; `grund` `abbild_fehlt` genau dann, wenn ein Titel `im_katalog` ist; `vorschlag` folgt aus dem Kandidaten (`name_und_groesse` -> `verschieben`, sonst `neu_rechnen`) oder ohne ihn aus `haengt` (`behalten`, sonst `sidecar_verwaisen`), `vorschlag_code` `befund_<vorschlag>`; hoechstens fuenf Kandidaten sind erreichbarer Speicherort ihrer ersten Fassung; danach dieselben `verwaiste_sidecars`; unbekannte Quelle `404`. Ohne `verwalten` uebersprungen. Nur lesend | SOLL | Auftrag 28 Punkt 3 |
| S68 | Wiederherstellung aus der Sicherung, nur mit `--stand DATEI`: fehlt die Datei, merkt sich der Punkt aus `GET /server` (`server_id`, `name`, `schluessel_fingerabdruck`, `einrichtung`), `/ich`, `/geraete`, `/quellen`, `/titel?limit=200`, `/fortschritt`, `/listen/merkliste` und `/einstellungen` (aenderbare Felder) den Stand; gibt es sie, ist nach `cinevia-server wiederherstellen` (bzw. `installieren.sh --wiederherstellen`) jedes dieser Felder gleich, dasselbe Token gilt (Kopplungen bleiben), `einrichtung` ist nicht `offen`, und `GET /einstellungen` nennt `sicherung_wiederhergestellt` mit `stand` nicht nach `am` und einer `version`. Ohne `verwalten` uebersprungen. Nur lesend; Ende zu Ende in `scripts/pruefe-erstinstallation.sh` ("Pi kaputt") | SOLL | Auftrag 32 Punkt 3 |
| S69 | `GET /server` `erweiterungen`: je genannter Name aus `befunde`, `aktualisierung`, `quellen_laufzeit`, `einrichtung`, `gesundheit`, `metriken`, `pairing_wartend` antworten die zugehoerigen Routen nicht mit `404` und `detail_code` `pfad_unbekannt` (geprueft mit `GET` bzw. einer Methode, die die Route nicht hat, und unbekannten IDs; ohne Wirkung); eine unbekannte Route gibt `404` mit `detail_code` `pfad_unbekannt`. `winkel` und `treffer_grund` sind Felder (S41, S63). Nur lesend | SOLL | Auftrag 32 Punkt 4 |
| S70 | Datenverzeichnis einer aelteren Fassung, nur mit `--alt-stand DATEI`: fehlt die Datei, merkt sich der Punkt am alten Server dieselben Abfragen wie S68 (Routen mit `404` und Felder, die er nicht liefert, fehlen im Stand) und `software.version`; gibt es sie, ist am heutigen Server auf demselben Datenverzeichnis jede Abfrage beantwortet, jedes damals gelieferte Feld gleich (Listen ohne Reihenfolge), `einrichtung` `fertig`, dasselbe Token gilt, jedes damals gekoppelte Geraet weiter `gekoppelt`, und `GET /einstellungen` laesst sich vollstaendig lesen (Vorgaben fuer neue Felder). Ohne `verwalten` uebersprungen. Nur lesend; Ende zu Ende mit den Servern von 0.2.0 (fdcab94) und 0.3.0 vor der Einrichtung (2a82413) in `scripts/pruefe-alte-daten.sh` | SOLL | Auftrag 33 Punkt 2 |
| S71 | Mit `hls_remux`: eine Datei mit Textuntertiteln im HLS (`--datei`, ein Film mit Untertiteldatei daneben laut `GET /quellen/{id}/inhalt`, oder eine MKV mit Textspur): jede `EXT-X-MEDIA:TYPE=SUBTITLES` mit `GROUP-ID`, in der Gruppe eindeutigem `NAME`, `URI` und `AUTOSELECT=YES`, `LANGUAGE` als BCP-47-Tag, `FORCED` nur `YES`/`NO`; jede `EXT-X-STREAM-INF` nennt die Gruppe; jede Untertitel-Playlist `application/vnd.apple.mpegurl` ohne `EXT-X-MAP`, mit `EXT-X-ENDLIST`, denselben `EXTINF` wie die Video-Playlist und nur `.vtt`-Segmenten; Segmente 0, 1, 2, Mitte und Ende je Playlist `text/vtt`, beginnend mit `WEBVTT`, mit `X-TIMESTAMP-MAP=MPEGTS:`, Cues aufsteigend, jeder im Zeitraum seines Segments (10 s Spielraum fuer geschaetzte `EXTINF`). Ohne passende Datei uebersprungen. Nur lesend; lokal mit MKV-Spur und zwei Untertiteldateien, `hls_zwei.py` zaehlt die WebVTT-Segmente mit | SOLL | Auftrag 33 Punkt 3 |
| S72 | Untertiteldateien als Spuren (Server-Sitzung 40, nur lesend): eine Datei mit Untertiteldatei daneben (`--datei`, laut `GET /quellen/{id}/inhalt`, sonst die Fassungen der ersten Titel): `GET /dateien/{id}/untertitel` nennt die Dateien mit `datei`, Nummern ab 10001 der Reihe nach und nach Namen, Spuren der Technik darunter, `format` `srt`/`ass`/`webvtt`, `angeboten` `webvtt` und `roh`, `sprache` ISO 639-2/B, nicht `standard`; die ersten vier als WebVTT (`text/vtt`, `WEBVTT`, Cues aufsteigend) und im Original (`application/x-subrip`, `text/x-ssa` oder `text/vtt` mit `charset=utf-8`, gueltiges UTF-8, `Content-Disposition`); `format=bilder` `406 format_nicht_verfuegbar`, die Nummer nach der letzten `404`; das Aushandeln fuer die Direktwiedergabe mit `webvtt` nennt die Dateien im Angebot der Fassung mit `weg: webvtt` und `datei`; im HLS (falls angeboten) gleich viele `s<n>.m3u8` in derselben Reihenfolge, Sprache und `FORCED`. Ohne Untertiteldatei uebersprungen | SOLL |
| S73 | Dateien in Bewegung (Server-Sitzung 41, nur lokal mit `--bewegen ORDNER`, `--testmedien` und `--scannen`; legt einen eigenen Unterordner in einem Ordner einer Quelle an und raeumt ihn weg): Testmedium kopieren und den Unterordner scannen, Stream `206` und HLS `200`, Fortschritt und Merkliste setzen; umbenennen: sofort `503 datei_in_bewegung` (`code` und `detail_code`) mit `Retry-After` fuer Stream, HLS und Kapitel; nach dem Scan dieselbe `dat-` mit denselben Bytes, derselbe Titel mit Fortschritt und Merkliste; loeschen: `503`, nach dem Scan `404` ohne `Retry-After`. Ohne `--bewegen` uebersprungen (am Pi nie) | SOLL |
| S74 | Aktualisierung mit Ruecksicht auf Zuschauer (Server-Sitzung 42, Erweiterung `neustart_ankuendigung`; ohne sie uebersprungen). Immer, nur lesend: `GET /ereignisse?typen=server.` oeffnet sich (`200`, `text/event-stream`) und liefert nur `server.*`; `POST /aktualisierung/einspielen` mit `trotz_stream` als Text gibt `400`, mit `trotz_stream: true` und einer nicht angebotenen Fassung `409 keine_aktualisierung` ohne Lauf; `GET /aktualisierung`: `wartet_bis` nur bei `schritt: warten` und hoechstens zehn Minuten voraus, `neustart_um` nur waehrend eines Laufs, `grund: stream_laeuft` nur bei `fehlgeschlagen` mit `verfuegbar`. Mit `--neustart-probe` (spielt wirklich ein; nur gegen den Wegwerf-Server aus `scripts/freigabe-probe.sh`, nie gegen einen echten): waehrend ein Stream laeuft `202`, dann `laeuft`/`warten` mit `wartet_bis`, zweiter Versuch `409 aktualisierung_laeuft`; nach der Frist `fehlgeschlagen` mit `stream_laeuft`, Fassung weiter `verfuegbar`, kein Ereignis; dritter Versuch `409 stream_laeuft` mit `detail_code`; mit `trotz_stream: true` kommt `server.neustart_angekuendigt` (`sekunden` >= 1, `um` passend, `grund: aktualisierung`, `version`) im Strom an, `neustart_um` im Stand nennt dieselbe Zeit, bis kurz vor `um` antwortet die alte Fassung, danach meldet der Server die neue und `fertig` |
| S75 | Sicherung geprueft (Server-Sitzung 44, nur lesend, loest keine Sicherung aus): hat der Server einen Trockenlauf der Wiederherstellung hinter sich, nennen `GET /server` und `GET /gesundheit` (ohne Token) denselben `sicherung_geprueft`; `ergebnis` `ok` oder `fehler`, `stand` und `am` Zeiten mit `stand` nicht nach `am`, kein absoluter Pfad im `befund`; bei `fehler` ein `befund_code` und `/gesundheit` `eingeschraenkt` mit `sicherung_nicht_wiederherstellbar`, bei `ok` ohne diesen Grund; nennt `/gesundheit` den Grund ohne Befund, ist das eine Abweichung. Mit einem Token, das `GET /einstellungen` darf, steht dort derselbe Befund. Ohne Befund (noch kein Trockenlauf, aelterer Server) uebersprungen; lokal nach `cinevia-server sichern` vor dem Start |
| S76 | Untertitel erkennen (Server-Sitzung 46, Stufe C, nur mit `--erkennen`: legt einen Auftrag an, nur gegen einen lokalen Server). Sucht eine MKV-Datei mit einer PGS- oder VobSub-Spur (`--datei` zuerst); `POST /auftraege` mit `untertitel_erkennen` und `spur` gibt `201` (oder `200` fuer einen offenen) mit `parameter.format` wie die Spur und `tesseract_sprache` (`deu` fuer `ger`), ein zweites Mal `200` mit demselben Auftrag; Spur 9999 `400 spur_unbekannt`, ohne `spur` `400 ganzzahl_ab`, eine Textspur derselben Datei (auch eine Untertiteldatei ab 10001) `400 spur_kein_bild`, ein Abbild `400 untertitel_erkennen_nur_datei`; `PUT /auftraege/{id}/ergebnis` mit `text/vtt` an den wartenden Auftrag `409`; das erste Bild mit `darstellung=ocr` ist ein PNG doppelter Breite und Hoehe, mit `rand=16` dazu je 32 Bildpunkte
breiter und hoeher (Server-Sitzung 51), `rand` ohne `darstellung=ocr` und `darstellung=gross` `400`. Der eigene Auftrag wird danach abgebrochen. Nennt `GET /auftraege/uebersicht` einen Umwandler mit `untertitel_erkennen` (in den letzten zwei Minuten gemeldet; Server-Sitzung 50), bekommt er bis 90 s zum Abholen; holt er ab, wartet S76 bis drei Minuten auf `fertig` mit `untertitel_erkannt` und prueft die neue `.ocr*.vtt` als Spur ab 10001 in `/untertitel` (WebVTT mit Cues, `spur_kein_bild` fuer sie). So legt jeder Lauf eine weitere Datei neben die Probe |
| S77 | Einlesen-Stand (Server-Sitzung 48, Stufe A, nur lesend, loest kein Einlesen aus; braucht ein Token mit `verwalten`, sonst uebersprungen, ebenso ohne das Feld): `GET /einstellungen` zweimal; `einlesen.laeuft_seit` und `zuletzt` sind Zeiten, `technik_fertig`, `technik_gesamt`, `zuletzt_technik` und `zuletzt_sekunden` nicht negativ, `technik_fertig` hoechstens `technik_gesamt`; `schritt`, `bremse` und `technik_*` nur mit `laeuft_seit`, `zuletzt_*` nur mit `zuletzt`; ein laufender Lauf beginnt nicht vor dem Ende des letzten; beim selben Lauf geht `technik_fertig` nicht zurueck, `zuletzt` nicht zurueck; `GET /server` ohne Token nennt die Zahlen nicht. Ein unbekannter `schritt` ist ein Hinweis (offene Liste) |
| S78 | Vergabe mit Empfangsbestaetigung (Server-Sitzung 52, Stufe C, nur mit `--vergabe`: legt ein Token mit `lesen`, `abspielen`, `umwandeln` und einen Auftrag `glaetten` an, nur gegen einen lokalen Server ohne laufenden Umwandler; braucht ein Token mit `pflegen` und `verwalten`). Holt den eigenen Auftrag mit `empfang_bestaetigen: true` ab und meldet nichts (Umwandler, der nach dem Abholen sofort stirbt): nach rund 5 s (4 bis 15 s) `status: wartet` ohne `bearbeiter`, Meldung "nicht bestaetigt"; eine spaete Meldung des alten Umwandlers ergibt `409 auftrag_neu_vergeben`. Wieder abgeholt und sofort mit `PUT .../fortschritt` bestaetigt: nach 7 s noch `laeuft`. Freigegeben (`status: wartet`) und ohne `empfang_bestaetigen` abgeholt (aeltere Umwandler): nach 7 s noch `laeuft` (wie bisher bis zur Frist). Danach Auftrag abgebrochen und Token widerrufen. Holt ein aelterer wartender `glaetten` zuerst, gibt S78 ihn zurueck und ist uebersprungen |
| S79 | Begleitton (Server-Sitzung 76, nur lesend): nennt der Server `begleitton`, sucht die Pruefung unter den Abbildern aus S41 und der Stichprobe eine Fassung mit Tonspuren ab 20001. Jede solche Spur ist `eac3` und hat eine `datei_id` (nicht die Fassung); `abgeleitet_von` nennt eine DTS-, DTS-HD- oder TrueHD-Spur derselben Fassung mit derselben Sprache; eigene Spuren liegen unter 20001. Die Tondatei steht nicht in `/titel/{id}/fassungen`, `GET /dateien/{datei_id}` hat `rolle: begleitton`, `container: mka` und kein Bild, `GET /dateien/{datei_id}/stream` mit `Range: bytes=0-3` gibt `206` mit dem EBML-Kopf. Das Aushandeln mit `audio_eingeschraenkt: [dts, dtshd]` bietet eine Spur ab 20001 (ausser im Remux mit `url` auf den Stream der Tondatei); `GET /auftraege/uebersicht` hat `begleitton` mit `mit` zwischen 1 und `betroffen`. Ohne solche Fassung: uebersprungen | SOLL | Auftrag 70 |
| S40 | Mit `--testmedien`: zu jedem Testmedium (`pruefen/testmedien.sh`) gibt es eine Fassung mit seinem Dateinamen; Dauer, Aufloesung, Bildrate, Zeilensprung, HDR, Tonspuren (Codec, Kanaele, Sprache in der B-Form), Untertitel mit `erzwungen`, `kapitel_anzahl` und `GET /dateien/{id}/kapitel` stimmen mit `<name>.soll.json`; `/stream` bzw. `/inhalt/{pfad}` liefert am Anfang und in der Mitte dieselben Bytes wie die Datei. Ohne Testmedien auf dem Server: uebersprungen | SOLL | W1, W4 |

Stufe B und C (`--stufe B`, `--stufe C`) pruefen zusaetzlich die Gegenstuecke zu 2.6 und 2.7. Das
Geraet ist das aus dem Pairing in S11; es haelt seinen Strom mit dem Geraete-Token. Gesteuert,
beobachtet und gepflegt wird mit `--token` (Rechte `lesen`, `abspielen`, `steuern`, fuer C dazu
`pflegen`). Ohne `--token` ist das Geraete-Token zugleich Steuer-Token; "nur an das Zielgeraet" (S29)
und "fremdes Token" (S30) sind dann nicht pruefbar und stehen als Hinweis im Bericht.

| Nr. | Punkt | | Bezug |
|---|---|---|---|
| S25 | `GET /geraete` enthaelt das gekoppelte Geraet, `GET /geraete/{id}` liefert es; unbekanntes Geraet `404` | MUSS | |
| S26 | `PATCH /geraete/{id}` mit dem eigenen Token uebernimmt `faehigkeiten`; leeres Objekt `400` | MUSS | B4 |
| S27 | `POST /geraete/{id}/wiedergabe` auf ein Geraet ohne offenen Strom: sofort (unter 2 s) `409` `geraet_nicht_erreichbar` | MUSS | Abschnitt 4 |
| S28 | Geraet ist `verbunden`, solange sein Strom offen ist, und nach dem Schliessen (innerhalb `--sse-sekunden`) nicht mehr | MUSS | B1 |
| S29 | `wiedergabe` und `befehle` geben `202` mit Quittung; `geraet.befehl` mit `befehl_id`, SSE-`id` und `event` kommt beim Zielgeraet an und bei keinem anderen Strom; unbekannter Befehl `400` | MUSS | B2, T24 |
| S30 | `PUT /geraete/{id}/zustand` mit dem eigenen Token `204`, `wiedergabe.zustand` erscheint im Strom und in `GET /geraete/{id}`; mit fremdem Token `403` `recht_fehlt` | MUSS | B3 |
| S31 | `Last-Event-ID` eines Ereignisses aus S28 bis S30: alle spaeteren kommen nach, in Reihenfolge, ohne das genannte, ohne `strom.luecke` | MUSS | B1, T22 |
| S32 | unbekannte `Last-Event-ID`: erstes Ereignis ist `strom.luecke` | MUSS | B1, T23 |
| S33 | `typen=wiedergabe.` liefert nur `wiedergabe.*` (und `strom.luecke`) | SOLL | |
| S34 | `GET /pruefen`: nur `offen` und `vorschlag`, `offen` zuerst, jeder Eintrag mit `grund`; `status=vorschlag` filtert; alle Seiten (wie S13) ohne Doppelte, Anzahl gleich `gesamt` | MUSS | P1 |
| S35 | `GET /titel/{id}/identitaet` mit starkem `ETag`; unbekannter Titel `404` | MUSS | P2 |
| S36 | `PUT` mit passendem `If-Match`: `200`, neuer `ETag`; mit dem alten `412` `etag_veraltet` (SOLL: mit `aktuell`). Die Pruefung stellt den Titel danach wieder her (`null` loescht ein Feld) | MUSS | P2, T27 |
| S37 | gesperrter Titel ohne `gesperrt: false`: `409` `titel_gesperrt`, Titel und `ETag` unveraendert | MUSS | P2, T28 |
| S39 | `GET /titel/{id}/pruefberichte`: `Liste<Pruefbericht>`, neueste zuerst, jeder mit `menues: nicht_geprueft` und stimmigem `ergebnis`; `letzte_pruefung` im Titel nennt den neuesten; unbekannter Titel `404`; `PUT` mit `bestanden` und einer Abweichung `400` (schreibt nichts) | MUSS | |
| S42 | Zuletzt (Stufe B, mit `--token`): `DELETE /tokens/{id}` des Geraete-Tokens aus S11, danach `GET /geraete/{id}` `200` mit `status: entkoppelt` und nicht `steuerbar`, auch in `GET /geraete`; `DELETE /geraete/{id}` `204`, danach `404`. Darf `--token` nicht entfernen (`403`, ohne `verwalten`), bleibt das Geraet entkoppelt stehen und der Bericht nennt es | SOLL | R6 |

Die Datei fuer S18 bis S23 kommt aus dem ersten Angebot von S15, sonst aus `--datei`; hat der Server
keine Titel, nimmt die Pruefung (mit Hinweis im Bericht) die erste Datei aus `GET /dateien`.

## 4. Was der Server dafuer zusichert

Damit Clients sich darauf verlassen koennen, gilt fuer jeden Server, der `1.x` meldet:

- Keine Felder entfernen oder umdeuten innerhalb von `1.x`; neue Felder nur optional. Ausnahme sind die
  Vorabversionen vor `1.0.0`: Seit `1.0.0-rc.1` bleibt ein umbenanntes Feld eine Version lang als Alias
  (in Anfragen angenommen, in Antworten zusaetzlich, Kopf `Deprecation` nach RFC 9745) und faellt mit
  `1.0.0` weg; ein Client nimmt den neuen Namen. Heute: `umwandlung_je_tag` (alt `umwandlungen_je_tag`),
  MCP-Listen `nach` (alt `ab`).
- Fehlercodes (`code`) bleiben stabil; neue Codes nur zusaetzlich.
- Range nach RFC 9110 fuer alle `/stream`- und `/inhalt`-Pfade.
- `aushandeln` schlaegt nie eine Fassung vor, die nach den gemeldeten Faehigkeiten nicht passt;
  `faehigkeiten.regeln` wertet er aus, und ein Grund, den eine Regel verursacht hat, nennt sie (`regel`).
- Nicht verbundene Geraete werden sofort als `geraet_nicht_erreichbar` gemeldet, nie stillschweigend
  gepuffert.

## 5. Offen

- Pruefmodus und Pruefserver fuer Clients gibt es noch nicht. Der MCP-Beispielserver hat eine
  REST-Schicht der Stufe A (`/api/v1`: Server, Pairing, Suche, Titel, Aushandeln, Range-Stream mit
  synthetischen Bytes, Ereignisstrom mit Lebenszeichen), dazu Stufe B und C, und besteht 3.4 in allen
  drei Stufen; Fehlerschalter (`503`, `307`,
  Zertifikatswechsel, `strom.luecke`) fehlen ihm noch.
- Synthetische Testdateien (10 s je Container) sind noch zu erzeugen (Umwandler bzw. ffmpeg auf dem
  Entwicklungsrechner, einmalig, Ergebnis ins Repo).
- Ob DNS-SD fuer Stufe A Pflicht wird: auf Web-Clients nicht moeglich, deshalb vorerst SOLL.
