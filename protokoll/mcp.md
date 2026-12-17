# MCP-Schnittstelle (Protokoll 1.0.0-rc.1)

Der Server bietet unter `/mcp` einen MCP-Server an (Model Context Protocol, JSON-RPC 2.0 ueber
Streamable HTTP). Die Werkzeuge decken dieselben Funktionen ab wie die REST-API (`openapi.yaml`),
damit sich die Mediathek aus einem Sprachmodell heraus pflegen und steuern laesst, z. B. aus Claude
Code: "ordne The Divide der TMDB-ID 38541 zu und spiele ihn im Wohnzimmer ab" (docs/analyse.md
Abschnitt 8).

Werkzeug- und Ressourcennamen sind produktneutral. Referenzumsetzung: `FilmhortMCP/` (Kern) und
`FilmhortMCP/Sources/Beispielkatalog` (Werkzeuge gegen einen In-Memory-Katalog).

## 1. Transport

Der Server spricht zwei Aeren nebeneinander (Dual-Era nach MCP `basic/versioning`). Bevorzugt ist
die zustandslose Revision `2026-07-28`. Die Revisionen mit `initialize` und Sitzung bleiben als
Rueckfall fuer aeltere Clients.

| Punkt | Festlegung (beide Aeren) |
|---|---|
| Endpunkt | `https://<host>:<port>/mcp`, JSON-RPC 2.0 ueber Streamable HTTP |
| Protokollversionen | `2026-07-28` (bevorzugt, zustandslos), `2025-11-25`, `2025-06-18`, `2025-03-26` (mit Sitzung) |
| Anmeldung | `Authorization: Bearer <token>` mit einem Token aus dem Pairing bzw. `POST /api/v1/tokens` (siehe `openapi.yaml`). Ohne gueltigen Token: `401` mit `WWW-Authenticate: Bearer`. Die Rechte des Tokens gelten wie bei REST (Spalte "Recht" in Abschnitt 2); der Beispielserver kennt nur einen Token mit allen Rechten. OAuth nach MCP-Autorisierung ist nicht vorgesehen; ein Heimserver hat keinen Autorisierungsserver. |
| Origin | Anfragen mit `Origin`-Kopf werden nur von konfigurierten Origins angenommen (Standard: localhost, 127.0.0.1, [::1]), sonst `403`. Schutz gegen DNS-Rebinding; Anfragen ohne `Origin` (keine Browser) sind erlaubt. |
| Werkzeugfehler | Fachliche Fehler und ungueltige Werkzeug-Eingaben als Ergebnis mit `isError: true` und lesbarer Meldung, damit das Modell sich korrigieren kann. HTTP-Fehler ohne JSON-RPC-Bezug (Token, Origin, `Accept`, `Content-Type`) als `application/problem+json` mit `code`. |
| Bilder | Ein Werkzeug darf Bilder liefern (etwa das Bildschirmfoto einer App): je Bild ein `content`-Eintrag `{"type": "image", "data": "<Base64>", "mimeType": "image/png"}` nach der MCP-Spezifikation, hinter dem Text und vor dem JSON-Text der Struktur. Base64 ohne Zeilenumbrueche; bei leerem Text kommen nur die Bilder. Kern: `WerkzeugErgebnis.bilder` mit `WerkzeugBild(daten:mimeType:)` (Abschnitt 6.3). |
| Fortschritt | Schickt der Client ein `progressToken` und akzeptiert `text/event-stream`, antwortet der Server als SSE: erst `notifications/progress`, dann die Antwort, danach endet der Strom. Sonst `application/json`. |

### 1.1 Revision 2026-07-28 (zustandslos)

| Punkt | Festlegung |
|---|---|
| Erkennung | Eine Anfrage gehoert zu `2026-07-28`, wenn `params._meta` den Schluessel `io.modelcontextprotocol/protocolVersion` traegt (oder die Methode `server/discover` bzw. `subscriptions/listen` ist). `initialize` fuehrt immer in die alte Aera. |
| Kein Handshake, keine Sitzung | Kein `initialize`, keine `Mcp-Session-Id`, kein `ping`, kein `logging/setLevel`, kein `resources/subscribe`, kein GET-Strom, kein `DELETE` (beides `405` ohne Sitzung). |
| `_meta` je Anfrage | Pflicht: `io.modelcontextprotocol/protocolVersion`, `io.modelcontextprotocol/clientCapabilities`. Empfohlen: `io.modelcontextprotocol/clientInfo` (der Name landet in `gesperrt_von`, z. B. `MCP (claude-code)`). `io.modelcontextprotocol/logLevel` wird angenommen, der Beispielserver sendet aber keine Log-Meldungen. Fehlt ein Pflichtschluessel: `400` mit `-32602`. |
| Kopfzeilen je Anfrage | `MCP-Protocol-Version` (gleich der Version in `_meta`), `Mcp-Method` (gleich `method`), bei `tools/call` und `resources/read` zusaetzlich `Mcp-Name` (Werkzeugname bzw. URI). Werte ausserhalb von ASCII als `=?base64?<Base64>?=`. Fehlt eine Kopfzeile oder passt sie nicht zum Koerper: `400` mit `-32020` (HeaderMismatch). |
| Methoden | `server/discover`, `tools/list`, `tools/call`, `resources/list`, `resources/templates/list`, `resources/read`, `subscriptions/listen`, `prompts/list`, `prompts/get`. Jede andere Methode: `404` mit `-32601`. |
| `server/discover` | Liefert `supportedVersions` (alle vier, neueste zuerst), `capabilities` (wie unten, ohne `logging`), `instructions` und `_meta["io.modelcontextprotocol/serverInfo"]` (`name: "cinevia"`). Darf vor jeder anderen Anfrage oder gar nicht aufgerufen werden. |
| Ergebnisse | Jedes Ergebnis traegt `resultType: "complete"` und `_meta["io.modelcontextprotocol/serverInfo"]`. |
| Zwischenspeichern | `ttlMs` und `cacheScope` bei: `server/discover` 3 600 000 / `public`, `tools/list`, `resources/templates/list` und `prompts/list` 300 000 / `public`, `resources/list` 30 000 / `private`, `resources/read` 0 / `private` (Katalogdaten aendern sich jederzeit und haengen am Token). |
| `subscriptions/listen` | Ersetzt GET-Strom und `resources/subscribe`. Antwort ist ein SSE-Strom; erste Nachricht `notifications/subscriptions/acknowledged` mit `_meta["io.modelcontextprotocol/subscriptionId"]` (= ID der Anfrage) und dem angenommenen Filter. Der Server nimmt nur `resourceSubscriptions` an (Liste von URIs); `toolsListChanged`, `promptsListChanged` und `resourcesListChanged` fallen weg, weil sich die Listen nicht aendern. Danach `notifications/resources/updated` mit derselben `subscriptionId`, Lebenszeichen alle 15 s als SSE-Kommentar. Beim geordneten Ende (Server faehrt herunter) kommt die Antwort auf `subscriptions/listen` mit `resultType: "complete"`. |
| SSE | Keine Ereignis-IDs, keine Wiederaufnahme. `X-Accel-Buffering: no`, damit Vermittler nicht puffern. Schliesst der Client den Strom, gilt die Anfrage als abgebrochen (im Beispielserver noch nicht umgesetzt, siehe `mcp-test.md`). |
| Protokollfehler | `-32700` Parse, `-32600` ungueltig, `-32601` Methode unbekannt (`404`), `-32602` Parameter (unbekanntes Werkzeug, unbekannte Ressource, fehlende `_meta`), `-32020` Kopfzeile passt nicht (`400`), `-32022` Version nicht unterstuetzt (`400`, `data: {supported, requested}`). |
| Rueckfall | Ein Client, der nur alte Revisionen kann, schickt `initialize` und bekommt die alte Aera. Ein Client nach `2026-07-28` sieht bei einem alten Server `400` ohne bekannten Fehlercode und faellt selbst auf `initialize` zurueck. |

### 1.2 Revisionen 2025-11-25, 2025-06-18, 2025-03-26 (mit Sitzung)

| Punkt | Festlegung |
|---|---|
| Version | Der Server antwortet bei `initialize` mit der gewuenschten Version, wenn er sie kann, sonst mit `2025-11-25`. Ein `MCP-Protocol-Version`-Kopf mit einer unbekannten Version ergibt `400`. |
| Sitzung | `initialize` liefert `Mcp-Session-Id`; alle weiteren Anfragen tragen sie. Fehlt sie: `400`, unbekannt oder abgelaufen (1 h ohne Aktivitaet und ohne offenen Strom): `404`, der Client initialisiert neu. `DELETE /mcp` beendet die Sitzung (`204`). |
| POST | Eine JSON-RPC-Nachricht (bei `2025-03-26` auch ein Batch). Nur Benachrichtigungen oder Antworten: `202` ohne Inhalt. |
| GET | `Accept: text/event-stream` oeffnet den Strom fuer Nachrichten vom Server (`notifications/resources/updated`, `notifications/message`). Lebenszeichen alle 15 s als SSE-Kommentar. Ohne `text/event-stream` im `Accept`: `405`. Keine Wiederaufnahme ueber `Last-Event-ID` (Ereignis-IDs sind trotzdem gesetzt). |
| Protokollfehler | Wie oben, aber unbekannte Methode mit `200`/`-32601` und unbekannte Ressource mit `-32002`. |

Faehigkeiten (`capabilities` in `server/discover` bzw. in der `initialize`-Antwort):

```json
{
  "tools": { "listChanged": false },
  "resources": { "subscribe": true, "listChanged": false },
  "prompts": { "listChanged": false },
  "logging": {}
}
```

`logging` nur in der alten Aera, `prompts` nur am Server (Abschnitt 2.3), nicht im Beispielkatalog. Dazu `serverInfo` (`name: "cinevia"`) und `instructions` mit dem
empfohlenen Ablauf (siehe 4).

Claude Code 2.1.319 beginnt mit `server/discover` und arbeitet danach in `2026-07-28` (siehe
`mcp-test.md`, Test 2).

## 2. Werkzeuge im Ueberblick

| Werkzeug | REST-Gegenstueck | Recht | Art |
|---|---|---|---|
| `titel_suchen` | `GET /titel` (suche, genre, jahr_von, jahr_bis, fsk, sortierung, sprache, umwandlung, verfuegbar) | lesen | nur lesend |
| `titel_pruefen` | `GET /titel/{id}` (mit Metadaten, `sprache`) und `GET /fortschritt/{titel_id}` | lesen | nur lesend |
| `zuordnung_setzen` | `PUT /titel/{id}/identitaet` (ohne `status`) | pflegen | aendernd, idempotent |
| `zuordnung_bestaetigen` | `PUT /titel/{id}/identitaet` mit `status: bestaetigt` | pflegen | aendernd, idempotent |
| `quelle_scannen` | `POST /quellen/{id}/scannen` | pflegen | aendernd, meldet Fortschritt |
| `wiedergabe_starten` | `POST /wiedergabe/aushandeln` + `POST /geraete/{id}/wiedergabe` | steuern | aendernd |
| `wiedergabe_steuern` | `POST /geraete/{id}/befehle` | steuern | aendernd |
| `offene_zuordnungen` | `GET /pruefen` | lesen | nur lesend |
| `auftrag_anlegen` | `POST /auftraege` | pflegen | aendernd |
| `auftraege_anlegen` | `POST /auftraege/stapel` | pflegen | aendernd, idempotent |
| `dvds_einreihen` | `POST /auftraege/einreihen` (`?probe=1`) | pflegen | aendernd, idempotent |
| `einstellungen_lesen` | `GET /einstellungen` | verwalten | nur lesend |
| `einstellungen_setzen` | `PATCH /einstellungen` | verwalten | aendernd, idempotent |
| `quelle_aufraeumen` | `POST /quellen/{id}/aufraeumen` (`?probe=1`) | pflegen | aendernd, idempotent |
| `quelle_inhalt` | `GET /quellen/{id}/inhalt` (pfad, medienart, sidecar, nach) | verwalten | nur lesend |
| `quelle_befunde` | `GET /quellen/{id}/befunde` (verwaiste Sidecars mit Kandidat und Vorschlag) | verwalten | nur lesend |
| `pruefbericht_lesen` | `GET /titel/{id}/pruefberichte` | lesen | nur lesend |
| `genres_auflisten` | `GET /genres` | lesen | nur lesend |
| `serien_auflisten` | `GET /serien` | lesen | nur lesend |
| `serie_folgen` | `GET /serien/{id}/folgen` | lesen | nur lesend |
| `versatz_lesen` | `GET /dateien/{id}/versatz` | lesen | nur lesend |
| `versatz_setzen` | `PUT /dateien/{id}/versatz` | abspielen | aendernd, idempotent |
| `gleiche_filme_entscheiden` | `POST /pruefen/gleiche-filme` | pflegen | aendernd |
| `merkliste_lesen` | `GET /listen/merkliste` | lesen | nur lesend |
| `merkliste_setzen` | `PUT`/`DELETE /listen/merkliste/{titel_id}` | abspielen | aendernd, idempotent |
| `profile_auflisten` | `GET /profile` | lesen | nur lesend |
| `auftraege_uebersicht` | `GET /auftraege/uebersicht` | lesen | nur lesend |
| `auftrag_abbrechen` | `DELETE /auftraege/{id}` | pflegen | aendernd |
| `auftrag_wiederholen` | `POST /auftraege/{id}/wiederholen` | pflegen | aendernd, idempotent |

`untertitel_erkennen` (Bildspur per OCR als Text, Entwurf aus Server-Sitzung 34, umgesetzt in 46, docs/umwandler.md
11) steht beim Server in der `art`-Aufzaehlung von `auftrag_anlegen` (Eingabe `datei_id`, `parameter.spur`,
`parameter.sprache`); der Beispielserver kennt die Art nicht und bietet sie nicht an.

Der Server (`/mcp` am echten Katalog) bietet alle Werkzeuge ausser `wiedergabe_starten` und
`wiedergabe_steuern`; der Beispielserver alle. `auftraege_anlegen` legt Auftraege je Titel einer
Liste oder je Folge einer Serie an (Folgen-DVDs), `dvds_einreihen` fuer alle DVD-Titel mit `umwandlung:
moeglich` (Filme zuerst, Grenze je Aufruf, Vorschau mit `probe`; mit `vorschaubilder: true` dazu je DVD-Titel
ohne Poster ein Auftrag `vorschaubild`, der Beispielserver legt keine an), `einstellungen_lesen`/`_setzen` Nachtfenster,
Reihenfolge und Grenzen des Umwandlers (der Beispielserver haelt sie nur im Speicher), `auftraege_uebersicht`,
`auftrag_abbrechen` und `auftrag_wiederholen` die Warteschlange wie die REST-Wege. Die Werkzeuge ab
`genres_auflisten`, `auftraege_anlegen`, `dvds_einreihen`, die Einstellungs- und die drei Auftrags-Werkzeuge haben Schema, Beschreibung und
Recht an einer Stelle (`Werkzeugdaten.Schema` und `Werkzeugdaten.gemeinsam` in FilmhortProtokoll),
ein Test am Server prueft, dass er sie genau so anbietet. `tools/list` des Servers liegt als
Golden-Datei in `Tests/FilmhortServerTests/Golden/mcp-tools-list.json`; Aenderungen fallen im Diff
auf (`FILMHORT_GOLDEN=schreiben swift test --filter MCPGoldenTests` schreibt sie neu).

Regeln, die fuer alle gelten:

- Ein Werkzeug bestaetigt nie von selbst. `zuordnung_setzen` ergibt immer `vorschlag`; nur
  `zuordnung_bestaetigen` setzt `bestaetigt` (und sperrt). Passen Belege nicht, lehnt es ab, ausser
  `trotz_widerspruch: true` (das Modell soll vorher den Nutzer fragen).
- Gesperrte Titel aendert `zuordnung_setzen` nur mit `entsperren: true`.
- `gleiche_filme_entscheiden` nur nach Rueckfrage; Kandidaten stehen in `offene_zuordnungen` unter
  `gleiche_filme` (wie `GET /pruefen`).
- Listen (`titel_suchen`, `serien_auflisten`, `serie_folgen`, `merkliste_lesen`) liefern `weiter`, wenn es
  mehr gibt; die naechste Seite holt `nach` mit diesem Wert (wie `nach` bei REST). `ab` (Zahl der schon
  gelesenen Eintraege) ist seit 1.0.0-rc.1 veraltet (`deprecated: true` im Schema), gilt noch bis 1.0.0;
  kommen beide, gilt `nach`.
- `gesperrt_von` ist bei MCP `MCP (<clientInfo.name>)`, damit nachvollziehbar bleibt, wer bestaetigt hat.
- `wiedergabe_starten` handelt die Fassung mit den gespeicherten Faehigkeiten des Geraets aus
  (gleiche Regeln wie `POST /wiedergabe/aushandeln`, einschliesslich `faehigkeiten.regeln`, z. B. kein
  DTS ab 2160p auf webOS; ein durch eine Regel verursachter Grund nennt `regel`). Passt nichts, ist das Ergebnis ein Fehler mit
  Begruendung und Umwandlungsvorschlag; nicht verbundene Geraete melden "nicht erreichbar" sofort.
- Jedes Ergebnis hat einen kurzen Text fuer Menschen und `structuredContent` nach `outputSchema`;
  das JSON steht zusaetzlich als zweiter Textblock im `content` (fuer Clients vor `2025-06-18`).
- Geraete werden per ID oder Name angesprochen (Gross-/Kleinschreibung und Umlaute egal).
- Ein- und Ausgaben sind Typen aus `FilmhortProtokoll` (`Werkzeugdaten.TitelSuchenEingabe` usw.);
  wo es ein REST-Gegenstueck gibt, ist die Ausgabe dessen Schema (`titel_suchen` liefert
  `Suchergebnis` mit `eintraege`, `offene_zuordnungen` liefert `Pruefliste`). Ein Test im Paket
  `FilmhortMCP` prueft, dass Schemas und Typen dieselben Felder nennen.

### 2.1 Paritaet mit REST

Jede Operation aus `openapi.yaml` hat ein MCP-Gegenstueck (Werkzeug oder Ressource) oder eine begruendete
Ausnahme; beides steht an der Operation (`x-mcp`, `x-mcp-ausnahme`). `ruby scripts/protokoll-abgleich.rb`
prueft das in der CI (Job `testen:protokoll`) zusammen mit der Einheitlichkeit der Beschreibung (Rechte,
401/403, `nach`/`weiter`, `*_werte`, veraltete Namen, Version) und schreibt mit `--schreiben` diese Tabelle.
Die Ausnahmen folgen drei Linien: Medien und Bilder sind Bytes fuer Player und Bildschirm; Koppeln,
Tokens, Profile mit PIN und Altersfreigabe bleiben beim Menschen am Geraet; Wege fuer andere Programme
(Umwandler, Pruefgeraet, Healthcheck, Prometheus, Ereignisstrom) haben ihr eigenes Gegenueber.

<!-- paritaet:anfang (erzeugt: ruby scripts/protokoll-abgleich.rb --schreiben; Quelle x-mcp/x-mcp-ausnahme in openapi.yaml) -->
98 Operationen: 44 mit Werkzeug, 6 nur mit Ressource, 48 begruendete Ausnahmen, 0 Luecken.
37 Werkzeuge (35 im Server), 8 Ressourcen und Vorlagen.

| Operation | Recht | MCP-Gegenstueck oder Ausnahme |
|---|---|---|
| `GET /server` | keine | Ausnahme: Selbstauskunft vor dem Koppeln; ein MCP-Client bekommt seine in server/discover bzw. initialize |
| `GET /gesundheit` | keine | Ausnahme: Betriebs-Endpunkt fuer Healthchecks und Erreichbarkeitsproben, nichts fuer ein Sprachmodell |
| `POST /einrichtung` | keine | Ausnahme: Stellt das erste Token mit allen Rechten aus; nur aus dem Browser im eigenen Netz, nichts fuer ein Sprachmodell |
| `GET /einrichtung/laufwerke` | verwalten | Ausnahme: Einrichtung im Browser; Laufwerke und Ordner des Rechners braucht ein Sprachmodell nicht |
| `GET /aktualisierung` | verwalten | `aktualisierung_pruefen` |
| `POST /aktualisierung/pruefen` | verwalten | `aktualisierung_pruefen` |
| `POST /aktualisierung/einspielen` | verwalten | `aktualisierung_einspielen` |
| `GET /aktualisierung/kanal/zertifikat` | verwalten | Ausnahme: Einem Zertifikat trauen entscheidet ein Mensch, der den Fingerabdruck selbst verglichen hat; ein Sprachmodell soll das weder vorbereiten noch setzen |
| `PUT /aktualisierung/kanal/vertrauen` | verwalten | Ausnahme: Einem Zertifikat trauen entscheidet ein Mensch, der den Fingerabdruck selbst verglichen hat; ein Sprachmodell soll das weder vorbereiten noch setzen |
| `DELETE /aktualisierung/kanal/vertrauen` | verwalten | Ausnahme: Einem Zertifikat trauen entscheidet ein Mensch, der den Fingerabdruck selbst verglichen hat; ein Sprachmodell soll das weder vorbereiten noch setzen |
| `GET /metrics` | messen | Ausnahme: Betriebsdaten fuer Prometheus mit eigenem Recht messen, gehoert nicht zum Protokoll |
| `GET /pairing` | verwalten | `kopplungen_wartend` |
| `POST /pairing` | keine | Ausnahme: Koppeln braucht den Code am Geraet und stellt ein Token aus; ein Sprachmodell soll keine Geraete koppeln |
| `GET /pairing/{pairing_id}` | keine | Ausnahme: Koppeln braucht den Code am Geraet und stellt ein Token aus; ein Sprachmodell soll keine Geraete koppeln |
| `POST /pairing/{pairing_id}/bestaetigen` | keine | Ausnahme: Koppeln braucht den Code am Geraet und stellt ein Token aus; ein Sprachmodell soll keine Geraete koppeln |
| `POST /pairing/{pairing_id}/freigeben` | verwalten | Ausnahme: Freigeben koppelt ein Geraet; das entscheidet ein Mensch, der die Kennung am Geraet verglichen hat (Weg A: MCP liest nur) |
| `GET /ich` | token | Ausnahme: Auskunft ueber das eigene Token; bei MCP nennt jeder Werkzeugfehler die Rechte, profile_auflisten das aktive Profil (aktiv) |
| `PATCH /ich` | steuern | Ausnahme: Profilwechsel mit PIN gehoert an den Bildschirm des Geraets; die PIN stuende sonst im Verlauf des Modells |
| `GET /profile` | lesen | `profile_auflisten` |
| `POST /profile` | pflegen | Ausnahme: Profile mit Altersfreigabe und PIN legt der Nutzer am Geraet an; ein Modell soll keine Freigabe aendern |
| `GET /profile/{profil_id}` | lesen | `profile_auflisten` |
| `PATCH /profile/{profil_id}` | pflegen | Ausnahme: Profile mit Altersfreigabe und PIN aendert der Nutzer am Geraet; ein Modell soll keine Freigabe aendern |
| `DELETE /profile/{profil_id}` | pflegen | Ausnahme: Profil loeschen nimmt Fortschritt und Merkliste mit; nur der Nutzer am Geraet |
| `POST /ich/erneuern` | token | Ausnahme: Erneuert das Token des Aufrufers; das macht der Client selbst vor Ablauf, nicht das Modell |
| `GET /audit` | verwalten | Ausnahme: Sicherheitsprotokoll mit Adressen und Token-Namen; bleibt ausserhalb des Verlaufs eines Modells, auch mit verwalten |
| `GET /tokens` | verwalten | Ausnahme: Tokens ausstellen und widerrufen nur der Mensch: ein Modell, das sich selbst Tokens ausstellt, weitet seine Rechte aus |
| `POST /tokens` | verwalten | Ausnahme: Tokens ausstellen und widerrufen nur der Mensch: ein Modell, das sich selbst Tokens ausstellt, weitet seine Rechte aus |
| `DELETE /tokens/{token_id}` | token, eigenes oder verwalten | Ausnahme: Tokens ausstellen und widerrufen nur der Mensch: ein Modell, das sich selbst Tokens ausstellt, weitet seine Rechte aus |
| `GET /titel` | lesen | `titel_suchen`, `mediathek://katalog` |
| `GET /export` | verwalten | Ausnahme: Ganzer Katalog als Datei fuer Umzug und Sicherung (Megabytes); den Ueberblick gibt die Ressource mediathek://katalog |
| `GET /einstellungen` | verwalten | `einstellungen_lesen` |
| `PATCH /einstellungen` | verwalten | `einstellungen_setzen` |
| `GET /genres` | lesen | `genres_auflisten` |
| `GET /serien` | lesen | `serien_auflisten` |
| `GET /serien/{serie_id}/folgen` | lesen | `serie_folgen` |
| `GET /serien/{serie_id}/bilder/{bild_art}` | lesen | Ausnahme: Bilder sind Bytes fuer die Anzeige, kein Gespraechsinhalt; die Adressen stehen in den Listen (poster, hintergrund, logo) |
| `GET /titel/{titel_id}` | lesen | `titel_pruefen`, `mediathek://titel/{titel_id}` |
| `GET /titel/{titel_id}/identitaet` | lesen | `titel_pruefen` |
| `PUT /titel/{titel_id}/identitaet` | pflegen | `zuordnung_setzen`, `zuordnung_bestaetigen` |
| `GET /titel/{titel_id}/pruefberichte` | lesen | `pruefbericht_lesen` |
| `PUT /titel/{titel_id}/pruefberichte` | pflegen | Ausnahme: Pruefberichte meldet ein Geraet im Pruefmodus mit seinen Messwerten; ein Modell hat keine |
| `GET /titel/{titel_id}/fassungen` | lesen | `titel_pruefen` |
| `GET /titel/{titel_id}/bilder/{bild_art}` | lesen | Ausnahme: Bilder sind Bytes fuer die Anzeige, kein Gespraechsinhalt; die Adressen stehen in den Listen (poster, hintergrund, logo) |
| `GET /titel/{titel_id}/kandidaten/{kandidat}/bild` | lesen | Ausnahme: Bilder sind Bytes fuer die Anzeige, kein Gespraechsinhalt; die Adresse steht in der Pruefliste (kandidaten[].bild) |
| `GET /pruefen` | lesen | `offene_zuordnungen`, `mediathek://pruefliste` |
| `POST /pruefen/gleiche-filme` | pflegen | `gleiche_filme_entscheiden` |
| `GET /dateien/{datei_id}` | lesen | `titel_pruefen`, `mediathek://dateien/{datei_id}/sidecar` (nur Beispielserver) |
| `GET /dateien/{datei_id}/stream` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `HEAD /dateien/{datei_id}/stream` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/inhalt/{innerer_pfad}` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/titelstrom` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/hls/{hls_pfad}` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/untertitel` | abspielen | `titel_pruefen` |
| `GET /dateien/{datei_id}/untertitel/{spur}` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/untertitel/{spur}/bilder/{nummer}` | abspielen | Ausnahme: Medien (Bytes per Range) spielt ein Player ab, nicht ein Sprachmodell; wiedergabe_starten schickt sie an ein Geraet |
| `GET /dateien/{datei_id}/kapitel` | abspielen | Ausnahme: Kapitelmarken braucht der Player; titel_pruefen nennt je Fassung kapitel_anzahl |
| `GET /dateien/{datei_id}/versatz` | lesen | `versatz_lesen` |
| `PUT /dateien/{datei_id}/versatz` | abspielen | `versatz_setzen` |
| `GET /quellen` | lesen | `mediathek://quellen` |
| `POST /quellen` | verwalten | Ausnahme: Ordner am Server waehlt der Betreiber bei der Einrichtung im Browser, nicht ein Sprachmodell |
| `GET /quellen/{quelle_id}` | lesen | `mediathek://quellen` |
| `DELETE /quellen/{quelle_id}` | verwalten | Ausnahme: Ordner am Server waehlt der Betreiber bei der Einrichtung im Browser, nicht ein Sprachmodell |
| `POST /quellen/{quelle_id}/aufraeumen` | pflegen | `quelle_aufraeumen` |
| `GET /quellen/{quelle_id}/inhalt` | verwalten | `quelle_inhalt` |
| `GET /quellen/{quelle_id}/befunde` | verwalten | `quelle_befunde` |
| `GET /standbilder` | verwalten | `standbilder_offen` |
| `GET /standbilder/{titel_id}/bild` | verwalten | Ausnahme: Bilder sind Bytes fuer die Anzeige, kein Gespraechsinhalt; die Adresse steht in standbilder_offen (bild) |
| `POST /standbilder/{titel_id}/freigeben` | verwalten | `standbild_freigeben` |
| `POST /standbilder/{titel_id}/verwerfen` | verwalten | `standbild_verwerfen` |
| `POST /quellen/{quelle_id}/scannen` | pflegen | `quelle_scannen` |
| `POST /wiedergabe/aushandeln` | abspielen | `wiedergabe_starten` (nur Beispielserver) |
| `GET /geraete` | lesen | `mediathek://geraete` (nur Beispielserver) |
| `GET /geraete/{geraet_id}` | lesen | `mediathek://geraete` (nur Beispielserver) |
| `PATCH /geraete/{geraet_id}` | lesen, eigenes oder verwalten | Ausnahme: Geraete benennt der Nutzer; ein Modell braucht nur die Liste (mediathek://geraete) |
| `DELETE /geraete/{geraet_id}` | lesen, eigenes oder verwalten | Ausnahme: Entkoppeln widerruft die Tokens des Geraets; nur der Nutzer |
| `POST /geraete/{geraet_id}/wiedergabe` | steuern | `wiedergabe_starten` (nur Beispielserver) |
| `POST /geraete/{geraet_id}/befehle` | steuern | `wiedergabe_steuern` (nur Beispielserver) |
| `PUT /geraete/{geraet_id}/zustand` | token, nur das Geraet selbst | Ausnahme: Meldet nur das Geraet selbst (sein eigenes Token) |
| `GET /fortschritt` | lesen | Ausnahme: Die Weiterschauen-Liste zeigt die App; je Titel nennt titel_pruefen den Fortschritt |
| `GET /fortschritt/{titel_id}` | lesen | `titel_pruefen` |
| `PUT /fortschritt/{titel_id}` | abspielen | Ausnahme: Fortschritt meldet der Player waehrend der Wiedergabe; ein Modell setzt ihn nicht |
| `DELETE /fortschritt/{titel_id}` | abspielen | Ausnahme: Fortschritt meldet der Player waehrend der Wiedergabe; ein Modell setzt ihn nicht |
| `GET /listen/{liste}` | lesen | `merkliste_lesen` |
| `GET /listen/{liste}/{titel_id}` | lesen | `merkliste_lesen` |
| `PUT /listen/{liste}/{titel_id}` | abspielen | `merkliste_setzen` |
| `DELETE /listen/{liste}/{titel_id}` | abspielen | `merkliste_setzen` |
| `GET /ereignisse` | lesen | Ausnahme: Ereignisstrom (SSE) fuer Clients; MCP-Clients abonnieren Ressourcen (subscriptions/listen bzw. resources/subscribe) |
| `GET /auftraege` | lesen | `mediathek://auftraege` |
| `POST /auftraege` | pflegen | `auftrag_anlegen` |
| `GET /auftraege/{auftrag_id}` | lesen | `mediathek://auftraege` |
| `DELETE /auftraege/{auftrag_id}` | pflegen | `auftrag_abbrechen` |
| `POST /auftraege/{auftrag_id}/wiederholen` | pflegen | `auftrag_wiederholen` |
| `POST /auftraege/abholen` | umwandeln | Ausnahme: Weg des Umwandlers (Recht umwandeln) zwischen zwei Programmen, kein Fall fuer ein Sprachmodell |
| `POST /auftraege/stapel` | pflegen | `auftraege_anlegen` |
| `POST /auftraege/einreihen` | pflegen | `dvds_einreihen` |
| `GET /auftraege/uebersicht` | lesen | `auftraege_uebersicht` |
| `PUT /auftraege/{auftrag_id}/fortschritt` | umwandeln | Ausnahme: Weg des Umwandlers (Recht umwandeln) zwischen zwei Programmen, kein Fall fuer ein Sprachmodell |
| `PUT /auftraege/{auftrag_id}/ergebnis` | umwandeln | Ausnahme: Weg des Umwandlers (Recht umwandeln) zwischen zwei Programmen, kein Fall fuer ein Sprachmodell |
<!-- paritaet:ende -->

### 2.2 Nur am Server: Hilfe fuer den Betrieb (Auftrag 77)

Diese Werkzeuge gibt es nur am echten Server, nicht im Beispielkatalog (`Werkzeugdaten.Name.nurServer`; Schemas in
`FilmhortProtokoll/Werkzeugschemas.swift`). `zustand` (Abschnitt 2.3) braucht das Recht `lesen`, die drei hier das Recht
`verwalten`; keines aendert etwas; `diagnose` und
`bericht_erstellen` geben keine Geheimnisse heraus, `kopplungen_wartend` (unten) gibt Kopplungscodes heraus und ist
deshalb per Vorgabe aus. Fuer Nutzer beschrieben in `docs/installation.md`, Abschnitt "Hilfe per MCP".

| Werkzeug | Eingabe | Ergebnis |
|---|---|---|
| `diagnose` | keine | `version`, `system`, `zeit`, `probleme`, `hinweise`, `punkte` (je `bereich` system/dienst/ordner/netz/bonjour/speicher/log, `name`, `stand` ok/hinweis/problem, `text`, `naechster_schritt`) und `warnungen` (letzte 15 Warnungen und Fehler des Logs, geschwaerzt). Text: ein Satz mit den ersten drei Problemen, dann alle Punkte. |
| `bericht_erstellen` | `beschreibung` (optional, in den Worten des Nutzers) | `titel` (Vorschlag fuer das Issue) und `text`: Markdown mit Beschreibung, Umgebung, Diagnose als Tabelle und Log-Auszug. Geschwaerzt: Tokens (`mh1_***`), Bearer-Werte, Kopplungscodes, Schluesselwerte, Nutzernamen in `/home/...` und `/Users/...`, der Rechnername (`<rechner>`), IPv4 bis auf das erste Byte. Das Modell zeigt den Text und laesst den Nutzer selbst einreichen. |

Dasselbe ohne laufenden Dienst am Rechner: `cinevia-server diagnose` (Exit 2 bei Problemen), `--json` (Form wie das
Werkzeug), `--bericht [--beschreibung TEXT]`. Der Befehl liest zusaetzlich `systemctl is-active cinevia-server` und
die Warnungen im Journal (als root).

**`kopplungen_wartend`** (Weg A, Owner-Ja 26.11., Server-Sitzung 86; Recht `verwalten`, nur lesend, ohne Eingabe): die
Geraete, die gerade auf ihren Code warten, wie `GET /pairing` (`eintraege` je `id`, `geraet_name`, `geraet_art`,
`plattform`, `code`, `kennung`, `gueltig_bis`, `freigegeben`). Text: je Geraet Name, Code, Kennung und Restzeit. Das
Modell nennt Code und Kennung; der Nutzer vergleicht die Kennung mit der auf dem Geraet und tippt den Code dort ein.
Freigeben oder koppeln kann das Werkzeug nicht (`POST /pairing/{id}/freigeben` bleibt beim Menschen). Weil der Code
zum Koppeln reicht, ist das Werkzeug am Server **per Vorgabe aus**: `"mcpKopplung": true` in konfiguration.json und
Neustart schalten es ein; sonst antwortet es mit einem Werkzeugfehler, der das und `sudo cinevia-server kopplung`
nennt. Jedes Lesen steht im Audit (`kopplungen_gelesen_mcp`).

### 2.3 Einstieg: `zustand`, Prompts und Hilfe (Auftrag 87)

Damit sich Cinevia vollstaendig per MCP erklaeren, einrichten und bedienen laesst, hat der Server einen Einstieg fuer
Modelle und Menschen. Alles mit dem Recht `lesen`, ohne Geheimnisse, Sprache `de` oder `en`: Argument `sprache`
(bzw. `?sprache=en` an der Hilfe-URI), sonst `Accept-Language` der HTTP-Anfrage, sonst `de`. Fuer Nutzer beschrieben in
[docs/mcp-einstieg.md](../docs/mcp-einstieg.md).

**`zustand`** (nur lesend, Eingabe `sprache`): `version`, `einrichtung` (`fertig`/`offen` wie `GET /server`), `quellen`
(je `id`, `name`, `erreichbar`, `dateien`), `titel` (Zahl), `zu_pruefen` (Status offen oder vorschlag),
`kopplungen_wartend` (Zahl, **ohne** Code), `begleitton` (`automatisch`, `mit`, `betroffen`), `hinweise` (Punkte der
Diagnose mit `stand` problem oder hinweis, Probleme zuerst, ohne Log-Auszug, geschwaerzt wie `bericht_erstellen`) und
`naechste_schritte` (Saetze in der gewaehlten Sprache: Probleme beheben, einrichten, Quelle waehlen, Geraet koppeln,
Begleitton, Zuordnungen pruefen). Text: eine Zeile Ueberblick, Hinweise, nummerierte Schritte.

**Prompts** (`prompts/list`, `prompts/get`; Faehigkeit `prompts` mit `listChanged: false`, in `2026-07-28` mit
`ttlMs` 300000 und `cacheScope` public fuer die Liste; `prompts/get` braucht dort `Mcp-Name` mit dem Prompt-Namen):

| Prompt | Argumente | Nachricht (eine, Rolle `user`) |
|---|---|---|
| `cinevia_einfuehrung` | `sprache` | Was Cinevia ist, was ein Assistent hier kann, wie er vorgeht (Zustand erklaeren, `naechste_schritte` einzeln anbieten, vor Aenderungen fragen), Liste der Hilfe-Ressourcen; darunter der aktuelle Text von `zustand`. |
| `cinevia_fehlersuche` | `beschreibung` (Worte des Nutzers, geschwaerzt), `sprache` | Ablauf: `diagnose`, Probleme vor Hinweisen, je Punkt Ursache und `naechster_schritt`, Hilfe-Ressourcen, zum Schluss `bericht_erstellen` zeigen und den Nutzer selbst einreichen lassen. Hat das Token kein `verwalten`, nennt der Prompt den Weg am Rechner (`sudo cinevia-server diagnose`). Darunter der Text von `zustand`. |

Unbekannter Prompt, fehlendes Pflicht-Argument oder ein Argument, das kein Text ist: JSON-RPC-Fehler -32602.

**Hilfe-Ressourcen** (`text/markdown`): `cinevia://hilfe/{thema}` als Vorlage und je Thema in `resources/list`; Themen
`koppeln`, `quellen`, `begleitton`, `sicherung`, `aktualisierung`, `datenschutz`. Kurzfassungen von
`docs/installation.md` (de), `installation.en.md` (en) und `betrieb.md`; `HilfeTests` prueft, dass Befehle,
Einstellungen und Werkzeuge in den Texten dort stehen bzw. existieren. Unbekanntes Thema: wie jede unbekannte Ressource.

## 3. Ressourcen

| URI | Inhalt |
|---|---|
| `mediathek://katalog` | `{stand, titel}`: alle Titel in Kurzform (`TitelKurz`) |
| `mediathek://pruefliste` | wie `offene_zuordnungen` (`Pruefliste`) bis 500 Eintraege |
| `mediathek://geraete` | Liste `{eintraege}` der Geraete mit `verbunden`, Faehigkeiten und Wiedergabezustand |
| `mediathek://quellen` | Liste `{eintraege}` der Quellen mit Erreichbarkeit und gemessener Bandbreite |
| `mediathek://auftraege` | Liste `{eintraege}` der Auftraege, neueste zuerst |
| `mediathek://titel/{titel_id}` (Vorlage) | Titel wie `titel_pruefen.titel` |
| `mediathek://dateien/{datei_id}/sidecar` (Vorlage, je Datei auch in `resources/list`) | Inhalt der Sidecar-Datei, die neben der Datei liegt (ein Abbild mit mehreren Folgen: eine Sidecar mit allen Titeln) |
| `cinevia://hilfe/{thema}` (Vorlage, je Thema auch in `resources/list`; nur am Server) | Hilfe als Markdown (Abschnitt 2.3) |

Alle als `application/json`, die Hilfe als `text/markdown`. Abonnieren geht in `2026-07-28` ueber `subscriptions/listen` mit
`resourceSubscriptions`, in der alten Aera ueber `resources/subscribe`; Aenderungen (Zuordnung, Scan,
Wiedergabezustand) kommen als `notifications/resources/updated` ueber den jeweiligen Strom. Bei grossen
Katalogen listet `resources/list` die Sidecars nicht einzeln, sondern nur die Vorlage.

Sidecar (portable Zuordnung, ueberlebt Umzuege der Dateien): eine Datei je Video oder Abbild, darin
`datei` (Art, Groesse, optional SHA-256, alle Pfade derselben Bytes) und eine Liste `titel`. Ein Film hat
einen Eintrag, ein Abbild mit mehreren Folgen einen je Folge mit `playlist` (entschieden 08.11.2026).

```json
{
  "format": "mediathek-sidecar",
  "version": 1,
  "datei": { "art": "img", "groesse": 46871150592, "pfade": ["Serien/Game of Thrones/S01_D1.img"] },
  "titel": [
    { "titel_id": "tit-0002", "art": "folge", "playlist": "00001.mpls", "dauer": 3711,
      "identitaet": { "tmdb_id": 1399, "titel": "Winter Is Coming", "jahr": 2011, "status": "bestaetigt",
                      "serie": { "tmdb_id": 1399, "titel": "Game of Thrones", "staffel": 1, "folge": 1 },
                      "herkunft": "bestand", "gesperrt": true, "belege": [ "..." ] } },
    { "titel_id": "tit-0003", "art": "folge", "playlist": "00002.mpls", "dauer": 3358,
      "identitaet": { "titel": "The Kingsroad", "status": "vorschlag", "herkunft": "disc", "gesperrt": false,
                      "serie": { "titel": "Game of Thrones", "staffel": 1, "folge": 2 }, "belege": [ "..." ] } }
  ],
  "geschrieben_am": "2026-11-08T17:59:36Z"
}
```

Vollstaendig als Beispiel des Schemas `Sidecar` in `openapi.yaml`.

Dateiname der Sidecar: `<Datei>.mediathek.json` neben der Videodatei bzw. dem Abbild, z. B.
`The Divide (2011).mkv.mediathek.json` oder `S01_D1.img.mediathek.json` (entschieden 08.11.2026;
produktneutral, damit eine Umbenennung des Produkts die Dateien nicht beruehrt; ersetzt
`<Titel>.filmhort.json` aus docs/analyse.md). Schema `Sidecar` in `openapi.yaml`.

## 4. Empfohlener Ablauf (steht auch in `instructions`)

0. Am Anfang eines Gespraechs `zustand` (am Server); Erklaerungen aus `cinevia://hilfe/{thema}`
1. `titel_suchen` -> ID
2. `titel_pruefen` -> Belege und Hinweise lesen
3. `zuordnung_setzen` -> Status `vorschlag`, neue Belege
4. Belege dem Nutzer zeigen; erst dann `zuordnung_bestaetigen`
5. Wiedergabe: `wiedergabe_starten` mit Geraetename, danach `wiedergabe_steuern`
6. Passt keine Fassung: `auftrag_anlegen` mit `art: umwandlung` anbieten (der Server transkodiert nie)
7. Schlaegt das Aushandeln `glaetten_anfordern` vor (Geraet mit `bildrate_glaettung: vorab`, noch keine
   geglaettete Fassung): `auftrag_anlegen` mit `art: glaetten` und dem `auftrag` aus dem Vorschlag anbieten.
   Gibt es die Fassung schon, kommt ein Werkzeugfehler (REST: 409 `fassung_vorhanden`); neu rechnen nur auf
   ausdruecklichen Wunsch mit `parameter.erneuern: true`. Fehlt einer Fassung eine Sprache, die eine
   andere Datei hat, haengt das Angebot sie als `audio[].datei_id`/`url` an; einen eigenen Tonauftrag
   (`art: ton_umwandeln`) braucht es nur, wenn kein abspielbarer Codec vorliegt.

Umwandler (cinevia-umwandler, Pi mit ffmpeg) holen ihre Auftraege ueber REST (`POST /auftraege/abholen`
mit `kann.arten`); MCP legt sie nur an. Fertige Auftraege melden sich als Ereignis `auftrag.fertig`, die
Ressource `mediathek://auftraege` und der Titel aendern sich (`notifications/resources/updated`).
Ein Auftrag, der in `mediathek://auftraege` kurz `laeuft` und dann wieder `wartet` mit der Meldung "Umwandler
hat den Empfang nicht bestaetigt, wartet wieder", ist kein Fehler: der Umwandler endete, waehrend er ihn abholte,
und der Server vergibt ihn neu (`empfang_bestaetigen`, Server-Sitzung 52). Ein Modell muss nichts tun, auch nicht
wiederholen; der Beispielserver (`--umwandler-demo`) bestaetigt den Empfang wie der echte Umwandler.

## 5. Werkzeuge im Einzelnen

Die folgenden Schemas sind aus `tools/list` des Referenzservers erzeugt, also genau das, was ein
Client sieht:

```bash
cd FilmhortMCP
swift run mcp-beispielserver --werkzeuge | python3 scripts/werkzeuge-nach-mcp-md.py ../protokoll/mcp.md
```

### `titel_suchen` (Titel suchen)

Sucht Filme und Serienfolgen ueber alle Quellen, tolerant (Gross/Klein, Umlaute und Akzente, Satzzeichen und Artikel egal, Wortanfaenge, Teilwoerter, ein Tippfehler ab vier Zeichen, auch zusammengeschrieben wie "bladerunner2049"). Durchsucht Titel, Originaltitel, Serie, Folgentitel, Besetzung, Regie und Beschreibung; ein Jahr in suche filtert ("Running Man 1987"), s01e02 filtert Folgen. Treffer nach Guete geordnet, treffer_grund je Eintrag (titel, titel_anfang, titel_woerter, titel_teilwort, originaltitel, serie, besetzung, regie, tippfehler, inhalt). Ohne suche: alle Titel. Filter genre (aus genres_auflisten), jahr_von, jahr_bis, fsk, sortierung, umwandlung und verfuegbar wie GET /titel; weitere Seiten mit nach (der Wert weiter der Antwort). Liefert Kurzform mit id, Status der Zuordnung, Verfuegbarkeit, Genres und Laufzeit.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "ab": {
      "default": 0,
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: ab dem wievielten Eintrag. Neu: nach",
      "minimum": 0,
      "type": "integer"
    },
    "absteigend": {
      "default": false,
      "type": "boolean"
    },
    "art": {
      "enum": [
        "film",
        "folge",
        "extra"
      ],
      "type": "string"
    },
    "fsk": {
      "description": "Nur Titel mit bekannter FSK bis einschliesslich",
      "enum": [
        0,
        6,
        12,
        16,
        18
      ],
      "type": "integer"
    },
    "genre": {
      "description": "Genre-Familie aus genres_auflisten (id oder name, z. B. science-fiction oder Komödie) oder ein Genre daraus (Q-ID, z. B. Q471839)",
      "type": "string"
    },
    "jahr_bis": {
      "type": "integer"
    },
    "jahr_von": {
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "nach": {
      "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)",
      "type": "string"
    },
    "sortierung": {
      "description": "Ohne: mit suche nach Relevanz, sonst nach Name",
      "enum": [
        "name",
        "jahr",
        "hinzugefuegt",
        "laufzeit"
      ],
      "type": "string"
    },
    "sprache": {
      "default": "de",
      "description": "Sprache der Texte (Genres, Beschreibung)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    },
    "status": {
      "description": "Nur Titel mit diesem Zuordnungsstatus",
      "items": {
        "enum": [
          "bestaetigt",
          "vorschlag",
          "offen"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "suche": {
      "description": "Suchtext, z. B. \"divide\" oder \"thrones 2011\"; findet auch Besetzung, Regie und Beschreibung",
      "type": "string"
    },
    "umwandlung": {
      "description": "Nur DVD-Titel in diesem Stand; moeglich findet die, fuer die sich auftrag_anlegen mit video_umwandeln lohnt",
      "items": {
        "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
        "enum": [
          "moeglich",
          "wartet",
          "laeuft",
          "fertig"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "verfuegbar": {
      "description": "true: nur abspielbare Titel; false: nur die anderen, mit verfuegbar_grund",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "art": {
            "enum": [
              "film",
              "folge",
              "extra"
            ],
            "type": "string"
          },
          "gemerkt": {
            "description": "Auf der Merkliste des Kontos",
            "type": "boolean"
          },
          "genres": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "jahr": {
            "type": "integer"
          },
          "laufzeit": {
            "description": "Sekunden, aus den Metadaten",
            "type": "number"
          },
          "laufzeit_soll": {
            "type": "number"
          },
          "originaltitel": {
            "type": "string"
          },
          "poster": {
            "type": "string"
          },
          "relevanz": {
            "type": "number"
          },
          "serie": {
            "type": "object"
          },
          "status": {
            "enum": [
              "bestaetigt",
              "vorschlag",
              "offen"
            ],
            "type": "string"
          },
          "titel": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "treffer_grund": {
            "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
            "enum": [
              "titel",
              "titel_anfang",
              "titel_woerter",
              "titel_teilwort",
              "originaltitel",
              "serie",
              "besetzung",
              "regie",
              "tippfehler",
              "inhalt",
              "jahr"
            ],
            "type": "string"
          },
          "umwandlung": {
            "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
            "enum": [
              "moeglich",
              "wartet",
              "laeuft",
              "fertig"
            ],
            "type": "string"
          },
          "verfuegbar": {
            "type": "boolean"
          },
          "verfuegbar_grund": {
            "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
            "enum": [
              "abbild_fehlt",
              "quelle_nicht_erreichbar",
              "wird_kopiert"
            ],
            "type": "string"
          }
        },
        "required": [
          "id",
          "art",
          "titel",
          "status",
          "verfuegbar"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gesamt": {
      "type": "integer"
    },
    "weiter": {
      "type": "string"
    }
  },
  "required": [
    "eintraege",
    "gesamt"
  ],
  "type": "object"
}
```

### `titel_pruefen` (Titel pruefen)

Zeigt einen Titel vollstaendig: Identitaet mit Status und Belegen (z. B. Jahr Bestand gegen TMDB, Laufzeit Playlist gegen TMDB), Metadaten (Beschreibung, Genres, Regie, Besetzung, FSK) in sprache, alle Fassungen mit Speicherorten und Technik, Wiedergabestand. Dazu eine Bewertung mit Hinweisen, was zu tun ist.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "sprache": {
      "default": "de",
      "description": "Sprache der Texte (Genres, Beschreibung)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "titel_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "bewertung": {
      "properties": {
        "belege_ohne_vergleich": {
          "type": "integer"
        },
        "hinweise": {
          "items": {
            "type": "string"
          },
          "type": "array"
        },
        "passende_belege": {
          "type": "integer"
        },
        "status": {
          "enum": [
            "bestaetigt",
            "vorschlag",
            "offen"
          ],
          "type": "string"
        },
        "unpassende_belege": {
          "type": "integer"
        }
      },
      "required": [
        "status",
        "hinweise"
      ],
      "type": "object"
    },
    "fortschritt": {
      "description": "Gespeicherter Wiedergabestand (openapi.yaml, Schema Fortschritt)",
      "properties": {
        "datei_id": {
          "type": "string"
        },
        "dauer": {
          "type": "number"
        },
        "geaendert_am": {
          "type": "string"
        },
        "geraet_id": {
          "type": "string"
        },
        "gesehen": {
          "type": "boolean"
        },
        "position": {
          "type": "number"
        },
        "titel_id": {
          "type": "string"
        }
      },
      "required": [
        "titel_id",
        "position",
        "gesehen",
        "geaendert_am"
      ],
      "type": "object"
    },
    "titel": {
      "properties": {
        "art": {
          "type": "string"
        },
        "fassungen": {
          "items": {
            "type": "object"
          },
          "type": "array"
        },
        "id": {
          "type": "string"
        },
        "identitaet": {
          "description": "Identitaet wie in openapi.yaml (Schema Identitaet)",
          "properties": {
            "belege": {
              "items": {
                "type": "object"
              },
              "type": "array"
            },
            "gesperrt": {
              "type": "boolean"
            },
            "gesperrt_am": {
              "type": "string"
            },
            "gesperrt_von": {
              "type": "string"
            },
            "herkunft": {
              "type": "string"
            },
            "jahr": {
              "type": "integer"
            },
            "laufzeit_soll": {
              "type": "number"
            },
            "originaltitel": {
              "type": "string"
            },
            "serie": {
              "type": "object"
            },
            "status": {
              "enum": [
                "bestaetigt",
                "vorschlag",
                "offen"
              ],
              "type": "string"
            },
            "titel": {
              "type": "string"
            },
            "tmdb_id": {
              "type": "integer"
            },
            "wikidata_id": {
              "type": "string"
            }
          },
          "required": [
            "titel",
            "status",
            "belege",
            "gesperrt"
          ],
          "type": "object"
        },
        "metadaten": {
          "description": "Metadaten wie in openapi.yaml (Schema Metadaten): beschreibung, genres, laufzeit, regie, besetzung, fsk, quellen ...",
          "type": "object"
        }
      },
      "required": [
        "id",
        "art",
        "identitaet",
        "fassungen"
      ],
      "type": "object"
    }
  },
  "required": [
    "titel",
    "bewertung"
  ],
  "type": "object"
}
```

### `zuordnung_setzen` (Zuordnung setzen)

Setzt die Identitaet eines Titels (TMDB-ID, Wikidata-ID, Titel, Jahr, bei Folgen serie mit staffel/folge). Der Server holt die Daten nach und erneuert die Belege. Ergebnis ist immer Status vorschlag, nie bestaetigt: danach Belege pruefen und zuordnung_bestaetigen aufrufen. Gesperrte Titel nur mit entsperren: true.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "entsperren": {
      "default": false,
      "description": "Noetig, wenn der Titel bestaetigt und gesperrt ist",
      "type": "boolean"
    },
    "jahr": {
      "maximum": 2100,
      "minimum": 1880,
      "type": "integer"
    },
    "notiz": {
      "description": "Begruendung, erscheint als Beleg",
      "type": "string"
    },
    "originaltitel": {
      "type": "string"
    },
    "serie": {
      "description": "Nur bei Serienfolgen",
      "properties": {
        "folge": {
          "minimum": 0,
          "type": "integer"
        },
        "folgentitel": {
          "type": "string"
        },
        "staffel": {
          "minimum": 0,
          "type": "integer"
        },
        "titel": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        }
      },
      "required": [
        "titel",
        "staffel",
        "folge"
      ],
      "type": "object"
    },
    "titel": {
      "type": "string"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    },
    "tmdb_id": {
      "description": "TMDB-ID des Films bzw. der Serie",
      "minimum": 1,
      "type": "integer"
    },
    "wikidata_id": {
      "description": "z. B. Q12345",
      "type": "string"
    }
  },
  "required": [
    "titel_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "hinweis": {
      "type": "string"
    },
    "identitaet": {
      "description": "Identitaet wie in openapi.yaml (Schema Identitaet)",
      "properties": {
        "belege": {
          "items": {
            "type": "object"
          },
          "type": "array"
        },
        "gesperrt": {
          "type": "boolean"
        },
        "gesperrt_am": {
          "type": "string"
        },
        "gesperrt_von": {
          "type": "string"
        },
        "herkunft": {
          "type": "string"
        },
        "jahr": {
          "type": "integer"
        },
        "laufzeit_soll": {
          "type": "number"
        },
        "originaltitel": {
          "type": "string"
        },
        "serie": {
          "type": "object"
        },
        "status": {
          "enum": [
            "bestaetigt",
            "vorschlag",
            "offen"
          ],
          "type": "string"
        },
        "titel": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        },
        "wikidata_id": {
          "type": "string"
        }
      },
      "required": [
        "titel",
        "status",
        "belege",
        "gesperrt"
      ],
      "type": "object"
    },
    "titel_id": {
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "identitaet"
  ],
  "type": "object"
}
```

### `zuordnung_bestaetigen` (Zuordnung bestaetigen)

Bestaetigt die vorgeschlagene Identitaet eines Titels und sperrt sie (Standard), damit Scans und Anreicherung sie nicht mehr aendern. Lehnt ab, wenn der Status offen ist oder Belege nicht passen (dann trotz_widerspruch: true, nur nach Rueckfrage beim Nutzer).

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "sperren": {
      "default": true,
      "type": "boolean"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    },
    "trotz_widerspruch": {
      "default": false,
      "description": "Auch bestaetigen, wenn Belege nicht passen",
      "type": "boolean"
    }
  },
  "required": [
    "titel_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "identitaet": {
      "description": "Identitaet wie in openapi.yaml (Schema Identitaet)",
      "properties": {
        "belege": {
          "items": {
            "type": "object"
          },
          "type": "array"
        },
        "gesperrt": {
          "type": "boolean"
        },
        "gesperrt_am": {
          "type": "string"
        },
        "gesperrt_von": {
          "type": "string"
        },
        "herkunft": {
          "type": "string"
        },
        "jahr": {
          "type": "integer"
        },
        "laufzeit_soll": {
          "type": "number"
        },
        "originaltitel": {
          "type": "string"
        },
        "serie": {
          "type": "object"
        },
        "status": {
          "enum": [
            "bestaetigt",
            "vorschlag",
            "offen"
          ],
          "type": "string"
        },
        "titel": {
          "type": "string"
        },
        "tmdb_id": {
          "type": "integer"
        },
        "wikidata_id": {
          "type": "string"
        }
      },
      "required": [
        "titel",
        "status",
        "belege",
        "gesperrt"
      ],
      "type": "object"
    },
    "titel_id": {
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "identitaet"
  ],
  "type": "object"
}
```

### `quelle_scannen` (Quelle scannen)

Liest eine Quelle (oder einen Unterordner) neu ein und legt einen Scan-Auftrag an. Wartet auf das Ende und meldet unterwegs Fortschritt (notifications/progress), wenn der Client ein progressToken schickt. Quellen: Ressource mediathek://quellen.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "pfad": {
      "description": "Nur diesen Unterordner, relativ zur Quelle",
      "type": "string"
    },
    "pruefsummen": {
      "default": false,
      "description": "SHA-256 neu berechnen (langsam)",
      "type": "boolean"
    },
    "quelle_id": {
      "description": "z. B. qu-raid-zuhause oder qu-ferienhaus",
      "type": "string"
    }
  },
  "required": [
    "quelle_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "auftrag": {
      "properties": {
        "angelegt_am": {
          "type": "string"
        },
        "art": {
          "type": "string"
        },
        "bearbeiter": {
          "type": "string"
        },
        "datei_id": {
          "type": "string"
        },
        "ergebnis_datei_id": {
          "type": "string"
        },
        "fortschritt": {
          "type": "number"
        },
        "id": {
          "type": "string"
        },
        "meldung": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "quelle_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "wartet",
            "laeuft",
            "fertig",
            "fehler",
            "abgebrochen"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "ziel": {
          "type": "object"
        }
      },
      "required": [
        "id",
        "art",
        "status",
        "angelegt_am"
      ],
      "type": "object"
    }
  },
  "required": [
    "auftrag"
  ],
  "type": "object"
}
```

### `wiedergabe_starten` (Wiedergabe starten)

Startet einen Titel auf einem Geraet (z. B. "Wohnzimmer"). Der Server handelt die passende Fassung mit den Faehigkeiten des Geraets aus (Original zuerst, nie Transkodieren) und schickt den Befehl. Fehler, wenn das Geraet nicht verbunden ist oder keine Fassung passt; dann steht im Ergebnis, warum, und ob eine Umwandlung helfen wuerde.

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "audio_sprache": {
      "description": "Jede Form: de, ger, deu oder de-DE; Antworten nennen ISO 639-2/B (ger)",
      "type": "string"
    },
    "datei_id": {
      "description": "Bestimmte Fassung erzwingen",
      "type": "string"
    },
    "geraet": {
      "description": "Geraete-ID oder Name, z. B. \"Wohnzimmer\" (Liste: Ressource mediathek://geraete)",
      "type": "string"
    },
    "position": {
      "description": "Sekunden; weglassen = gespeicherter Stand, 0 = von vorn",
      "minimum": 0,
      "type": [
        "number",
        "null"
      ]
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    },
    "untertitel_sprache": {
      "description": "Wie audio_sprache",
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "geraet"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "angebot": {
      "description": "Gewaehltes Angebot aus dem Faehigkeitsabgleich (openapi.yaml, Schema Angebot)",
      "type": "object"
    },
    "befehl_id": {
      "type": "string"
    },
    "geraet_id": {
      "type": "string"
    },
    "titel": {
      "type": "string"
    },
    "zustand": {
      "properties": {
        "audio_spur": {
          "type": "integer"
        },
        "datei_id": {
          "type": "string"
        },
        "dauer": {
          "type": "number"
        },
        "lautstaerke": {
          "type": "number"
        },
        "position": {
          "type": "number"
        },
        "status": {
          "enum": [
            "leer",
            "laedt",
            "spielt",
            "pausiert",
            "beendet",
            "fehler"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "untertitel_spur": {
          "type": "integer"
        },
        "zeit": {
          "type": "string"
        }
      },
      "required": [
        "status",
        "zeit"
      ],
      "type": "object"
    }
  },
  "required": [
    "befehl_id",
    "geraet_id",
    "angebot",
    "zustand"
  ],
  "type": "object"
}
```

### `wiedergabe_steuern` (Wiedergabe steuern)

Steuert die laufende Wiedergabe auf einem Geraet: pause, weiter, stopp, springen (position in s), relativ (sekunden, negativ = zurueck), kapitel (Nummer), audio_spur (spur), untertitel (spur, null = aus), lautstaerke (wert 0..1).

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "befehl": {
      "enum": [
        "pause",
        "weiter",
        "stopp",
        "springen",
        "relativ",
        "kapitel",
        "audio_spur",
        "untertitel",
        "lautstaerke"
      ],
      "type": "string"
    },
    "geraet": {
      "description": "Geraete-ID oder Name, z. B. \"Wohnzimmer\" (Liste: Ressource mediathek://geraete)",
      "type": "string"
    },
    "kapitel": {
      "minimum": 1,
      "type": "integer"
    },
    "position": {
      "minimum": 0,
      "type": "number"
    },
    "sekunden": {
      "type": "number"
    },
    "spur": {
      "minimum": 0,
      "type": [
        "integer",
        "null"
      ]
    },
    "wert": {
      "maximum": 1,
      "minimum": 0,
      "type": "number"
    }
  },
  "required": [
    "geraet",
    "befehl"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "befehl_id": {
      "type": "string"
    },
    "geraet_id": {
      "type": "string"
    },
    "zustand": {
      "properties": {
        "audio_spur": {
          "type": "integer"
        },
        "datei_id": {
          "type": "string"
        },
        "dauer": {
          "type": "number"
        },
        "lautstaerke": {
          "type": "number"
        },
        "position": {
          "type": "number"
        },
        "status": {
          "enum": [
            "leer",
            "laedt",
            "spielt",
            "pausiert",
            "beendet",
            "fehler"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "untertitel_spur": {
          "type": "integer"
        },
        "zeit": {
          "type": "string"
        }
      },
      "required": [
        "status",
        "zeit"
      ],
      "type": "object"
    }
  },
  "required": [
    "befehl_id",
    "geraet_id",
    "zustand"
  ],
  "type": "object"
}
```

### `offene_zuordnungen` (Offene Zuordnungen)

Liste der Titel, die noch zu pruefen sind (Status offen und/oder vorschlag), offen zuerst, darin unpassende Belege zuerst. Mit Grund je Titel. Dazu gleiche_filme: Titel, die moeglicherweise derselbe Film sind (gleiche ID, anderer Dateiname), fuer gleiche_filme_entscheiden.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "limit": {
      "default": 50,
      "maximum": 200,
      "minimum": 1,
      "type": "integer"
    },
    "status": {
      "default": [
        "offen",
        "vorschlag"
      ],
      "items": {
        "enum": [
          "offen",
          "vorschlag"
        ],
        "type": "string"
      },
      "type": "array"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "grund": {
            "type": "string"
          },
          "titel": {
            "properties": {
              "art": {
                "enum": [
                  "film",
                  "folge",
                  "extra"
                ],
                "type": "string"
              },
              "gemerkt": {
                "description": "Auf der Merkliste des Kontos",
                "type": "boolean"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "jahr": {
                "type": "integer"
              },
              "laufzeit": {
                "description": "Sekunden, aus den Metadaten",
                "type": "number"
              },
              "laufzeit_soll": {
                "type": "number"
              },
              "originaltitel": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevanz": {
                "type": "number"
              },
              "serie": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "bestaetigt",
                  "vorschlag",
                  "offen"
                ],
                "type": "string"
              },
              "titel": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "treffer_grund": {
                "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
                "enum": [
                  "titel",
                  "titel_anfang",
                  "titel_woerter",
                  "titel_teilwort",
                  "originaltitel",
                  "serie",
                  "besetzung",
                  "regie",
                  "tippfehler",
                  "inhalt",
                  "jahr"
                ],
                "type": "string"
              },
              "umwandlung": {
                "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
                "enum": [
                  "moeglich",
                  "wartet",
                  "laeuft",
                  "fertig"
                ],
                "type": "string"
              },
              "verfuegbar": {
                "type": "boolean"
              },
              "verfuegbar_grund": {
                "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
                "enum": [
                  "abbild_fehlt",
                  "quelle_nicht_erreichbar",
                  "wird_kopiert"
                ],
                "type": "string"
              }
            },
            "required": [
              "id",
              "art",
              "titel",
              "status",
              "verfuegbar"
            ],
            "type": "object"
          },
          "unpassende_belege": {
            "type": "integer"
          }
        },
        "required": [
          "titel",
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gesamt": {
      "type": "integer"
    },
    "gleiche_filme": {
      "items": {
        "properties": {
          "grund": {
            "type": "string"
          },
          "grund_code": {
            "type": "string"
          },
          "grund_werte": {
            "type": "object"
          },
          "titel": {
            "items": {
              "properties": {
                "art": {
                  "enum": [
                    "film",
                    "folge",
                    "extra"
                  ],
                  "type": "string"
                },
                "gemerkt": {
                  "description": "Auf der Merkliste des Kontos",
                  "type": "boolean"
                },
                "genres": {
                  "items": {
                    "type": "string"
                  },
                  "type": "array"
                },
                "id": {
                  "type": "string"
                },
                "jahr": {
                  "type": "integer"
                },
                "laufzeit": {
                  "description": "Sekunden, aus den Metadaten",
                  "type": "number"
                },
                "laufzeit_soll": {
                  "type": "number"
                },
                "originaltitel": {
                  "type": "string"
                },
                "poster": {
                  "type": "string"
                },
                "relevanz": {
                  "type": "number"
                },
                "serie": {
                  "type": "object"
                },
                "status": {
                  "enum": [
                    "bestaetigt",
                    "vorschlag",
                    "offen"
                  ],
                  "type": "string"
                },
                "titel": {
                  "type": "string"
                },
                "tmdb_id": {
                  "type": "integer"
                },
                "treffer_grund": {
                  "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
                  "enum": [
                    "titel",
                    "titel_anfang",
                    "titel_woerter",
                    "titel_teilwort",
                    "originaltitel",
                    "serie",
                    "besetzung",
                    "regie",
                    "tippfehler",
                    "inhalt",
                    "jahr"
                  ],
                  "type": "string"
                },
                "umwandlung": {
                  "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
                  "enum": [
                    "moeglich",
                    "wartet",
                    "laeuft",
                    "fertig"
                  ],
                  "type": "string"
                },
                "verfuegbar": {
                  "type": "boolean"
                },
                "verfuegbar_grund": {
                  "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
                  "enum": [
                    "abbild_fehlt",
                    "quelle_nicht_erreichbar",
                    "wird_kopiert"
                  ],
                  "type": "string"
                }
              },
              "required": [
                "id",
                "art",
                "titel",
                "status",
                "verfuegbar"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "wikidata_id": {
            "type": "string"
          }
        },
        "required": [
          "titel",
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "je_status": {
      "properties": {
        "offen": {
          "type": "integer"
        },
        "vorschlag": {
          "type": "integer"
        }
      },
      "type": "object"
    }
  },
  "required": [
    "eintraege",
    "gesamt",
    "je_status"
  ],
  "type": "object"
}
```

### `auftrag_anlegen` (Auftrag anlegen)

Legt einen Hintergrundauftrag an: umwandlung (fuer den optionalen Umwandler, z. B. MPEG-2 oder VC-1 nach HEVC/H.264, oder UHD fuer schmale Leitungen; ziel optional), glaetten (Zwischenbilder auf ziel.bildrate, z. B. 59.94, ergibt eine zweite MP4-Fassung neben dem Original; parameter.modus hoheQualitaet|niedrigeLatenz, parameter.erneuern rechnet eine vorhandene Fassung neu), ton_umwandeln (Tonspuren ziel.spuren nach ziel.audio eac3|aac in eine eigene MKA-Datei), video_umwandeln (DVD-Abbild mit MPEG-2 nach H.264 in MKV; parameter.crf 10 bis 30, parameter.nur_sekunden fuer eine Probe), import (parameter.format bestand_csv|nfo|jellyfin, parameter.pfad), anreicherung (Metadaten neu holen), pruefsumme (SHA-256). Ohne datei_id nimmt glaetten, ton_umwandeln, video_umwandeln und umwandlung das Original des Titels. Scans ueber quelle_scannen.

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "art": {
      "enum": [
        "umwandlung",
        "glaetten",
        "ton_umwandeln",
        "video_umwandeln",
        "import",
        "anreicherung",
        "pruefsumme"
      ],
      "type": "string"
    },
    "datei_id": {
      "type": "string"
    },
    "parameter": {
      "description": "Artspezifisch",
      "type": "object"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    },
    "ziel": {
      "additionalProperties": false,
      "description": "Bei umwandlung, glaetten (bildrate Pflicht) und ton_umwandeln (audio Pflicht)",
      "properties": {
        "audio": {
          "description": "Ziel-Codec des Tons; bei ton_umwandeln eac3 oder aac",
          "enum": [
            "aac",
            "ac3",
            "eac3",
            "alac",
            "pcm"
          ],
          "type": "string"
        },
        "bildrate": {
          "description": "Ziel-Bildrate fuer glaetten, z. B. 59.94 oder 50",
          "maximum": 120,
          "minimum": 1,
          "type": "number"
        },
        "container": {
          "enum": [
            "mp4",
            "mkv",
            "hls"
          ],
          "type": "string"
        },
        "max_bitrate": {
          "minimum": 500000,
          "type": "integer"
        },
        "spuren": {
          "description": "Tonspuren fuer ton_umwandeln, ohne Angabe alle",
          "items": {
            "minimum": 1,
            "type": "integer"
          },
          "type": "array"
        },
        "video": {
          "enum": [
            "hevc",
            "h264",
            "av1"
          ],
          "type": "string"
        }
      },
      "type": "object"
    }
  },
  "required": [
    "art"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "auftrag": {
      "properties": {
        "angelegt_am": {
          "type": "string"
        },
        "art": {
          "type": "string"
        },
        "bearbeiter": {
          "type": "string"
        },
        "datei_id": {
          "type": "string"
        },
        "ergebnis_datei_id": {
          "type": "string"
        },
        "fortschritt": {
          "type": "number"
        },
        "id": {
          "type": "string"
        },
        "meldung": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "quelle_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "wartet",
            "laeuft",
            "fertig",
            "fehler",
            "abgebrochen"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "ziel": {
          "type": "object"
        }
      },
      "required": [
        "id",
        "art",
        "status",
        "angelegt_am"
      ],
      "type": "object"
    }
  },
  "required": [
    "auftrag"
  ],
  "type": "object"
}
```

### `auftraege_anlegen` (Auftraege fuer mehrere Titel anlegen)

Wie auftrag_anlegen, aber je Titel einer Liste (titel_ids) oder je Folge einer Serie (serie_id: serie.id einer Folge aus titel_suchen oder id aus GET /serien, wahlweise nur staffel) ein Auftrag, in Spielreihenfolge. Fuer DVD-Serien: art video_umwandeln mit serie_id und staffel wandelt jede Folge (je DVD-Titel) einzeln um; Folgen mit Fassung umgewandelt oder ohne DVD-Fassung stehen in abgelehnt mit Grund. Offene gleiche Auftraege werden nicht doppelt angelegt. Hoechstens 500 Titel.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "art": {
      "enum": [
        "glaetten",
        "ton_umwandeln",
        "video_umwandeln"
      ],
      "type": "string"
    },
    "parameter": {
      "description": "wie auftrag_anlegen, fuer jeden Titel gleich",
      "type": "object"
    },
    "serie_id": {
      "description": "id der Serie (serie.id einer Folge), z. B. ser-1408; statt titel_ids",
      "type": "string"
    },
    "staffel": {
      "description": "Nur diese Staffel (mit serie_id)",
      "minimum": 0,
      "type": "integer"
    },
    "titel_ids": {
      "items": {
        "description": "Titel-ID aus titel_suchen, z. B. tit-12",
        "type": "string"
      },
      "maxItems": 500,
      "type": "array"
    },
    "ziel": {
      "description": "wie auftrag_anlegen",
      "type": "object"
    }
  },
  "required": [
    "art"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "abgelehnt": {
      "items": {
        "properties": {
          "grund": {
            "type": "string"
          },
          "grund_code": {
            "type": "string"
          },
          "grund_werte": {
            "type": "object"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "titel_id",
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "eintraege": {
      "items": {
        "properties": {
          "angelegt_am": {
            "type": "string"
          },
          "art": {
            "type": "string"
          },
          "bearbeiter": {
            "type": "string"
          },
          "datei_id": {
            "type": "string"
          },
          "ergebnis_datei_id": {
            "type": "string"
          },
          "fortschritt": {
            "type": "number"
          },
          "id": {
            "type": "string"
          },
          "meldung": {
            "type": "string"
          },
          "parameter": {
            "type": "object"
          },
          "quelle_id": {
            "type": "string"
          },
          "status": {
            "enum": [
              "wartet",
              "laeuft",
              "fertig",
              "fehler",
              "abgebrochen"
            ],
            "type": "string"
          },
          "titel_id": {
            "type": "string"
          },
          "ziel": {
            "type": "object"
          }
        },
        "required": [
          "id",
          "art",
          "status",
          "angelegt_am"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "neu": {
      "type": "integer"
    }
  },
  "required": [
    "eintraege",
    "neu",
    "abgelehnt"
  ],
  "type": "object"
}
```

### `einstellungen_lesen` (Einstellungen des Umwandlers lesen)

Wann und wie viel der Umwandler rechnet (wie GET /einstellungen): Nachtfenster, Reihenfolge der Warteschlange, wie viele video_umwandeln gleichzeitig und wie viele je Tag, dazu die taegliche Sicherung des Datenverzeichnisses; herkunft sagt je Feld, ob der Wert aus konfiguration.json, aus der API oder der Standard ist. Braucht das Recht verwalten.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "einlesen": {
      "description": "Nur lesend: Stand des Einlesens (laeuft_seit, schritt dateien/technik/abschluss, technik_fertig, technik_gesamt, bremse stream/last/stream_und_last, zuletzt, zuletzt_sekunden, zuletzt_technik)",
      "type": "object"
    },
    "herkunft": {
      "description": "je Feld standard, konfiguration oder api",
      "type": "object"
    },
    "nachtfenster_offen": {
      "type": "boolean"
    },
    "naechste_sicherung": {
      "description": "Beginn der naechsten taeglichen Sicherung (ISO 8601); fehlt, wenn aus",
      "type": "string"
    },
    "sicherung_geprueft": {
      "description": "Nur lesend: Trockenlauf der Wiederherstellung des neuesten Standes (stand, am, ergebnis ok oder fehler, befund, befund_code); fehlt, solange keiner lief",
      "type": "object"
    },
    "sicherung_letzte": {
      "description": "Zeit und Ordner der letzten taeglichen Sicherung seit dem Start",
      "type": "string"
    },
    "sicherung_taeglich": {
      "description": "HH:MM: taeglich um diese Zeit das Datenverzeichnis sichern (7 Staende); fehlt = aus",
      "type": "string"
    },
    "sicherung_wiederhergestellt": {
      "description": "Nur lesend: aus welchem Stand (stand, am, version; ISO 8601) das Datenverzeichnis zuletzt wiederhergestellt wurde; fehlt, wenn nie",
      "type": "object"
    },
    "umwandlung_gleichzeitig": {
      "description": "hoechstens so viele video_umwandeln gleichzeitig; fehlt = ohne Grenze",
      "type": "integer"
    },
    "umwandlung_je_tag": {
      "description": "hoechstens so viele video_umwandeln beginnen je Tag (mit Nachtfenster je Nacht); fehlt = ohne Grenze",
      "type": "integer"
    },
    "umwandlung_nachtfenster": {
      "description": "z. B. 23:00-06:30 (Ortszeit des Servers); fehlt = jederzeit",
      "type": "string"
    },
    "umwandlung_reihenfolge": {
      "enum": [
        "weiterschauen",
        "angelegt"
      ],
      "type": "string"
    },
    "umwandlungen_je_tag": {
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: alter Name von umwandlung_je_tag",
      "type": "integer"
    }
  },
  "required": [
    "umwandlung_reihenfolge",
    "herkunft"
  ],
  "type": "object"
}
```

### `einstellungen_setzen` (Einstellungen des Umwandlers aendern)

Aendert die Einstellungen des Umwandlers sofort und dauerhaft (wie PATCH /einstellungen): fehlende Felder bleiben, null schaltet aus (kein Nachtfenster, keine Grenze); zuruecksetzen true verwirft alle ueber die API gesetzten Werte (dann gilt konfiguration.json). Laufende Umwandlungen rechnen zu Ende. Nur aendern, wenn der Nutzer es will. Braucht das Recht verwalten.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "sicherung_taeglich": {
      "description": "HH:MM (Ortszeit), z. B. 03:30; null = keine taegliche Sicherung",
      "type": [
        "string",
        "null"
      ]
    },
    "umwandlung_gleichzeitig": {
      "description": "null = ohne Grenze",
      "maximum": 16,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "umwandlung_je_tag": {
      "description": "null = ohne Grenze",
      "maximum": 1000,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "umwandlung_nachtfenster": {
      "description": "HH:MM-HH:MM, z. B. 23:00-06:30; null = jederzeit",
      "type": [
        "string",
        "null"
      ]
    },
    "umwandlung_reihenfolge": {
      "enum": [
        "weiterschauen",
        "angelegt"
      ],
      "type": "string"
    },
    "umwandlungen_je_tag": {
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: alter Name von umwandlung_je_tag",
      "maximum": 1000,
      "minimum": 1,
      "type": [
        "integer",
        "null"
      ]
    },
    "zuruecksetzen": {
      "description": "Werte aus der API verwerfen, vor den anderen Feldern",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "einlesen": {
      "description": "Nur lesend: Stand des Einlesens (laeuft_seit, schritt dateien/technik/abschluss, technik_fertig, technik_gesamt, bremse stream/last/stream_und_last, zuletzt, zuletzt_sekunden, zuletzt_technik)",
      "type": "object"
    },
    "herkunft": {
      "description": "je Feld standard, konfiguration oder api",
      "type": "object"
    },
    "nachtfenster_offen": {
      "type": "boolean"
    },
    "naechste_sicherung": {
      "description": "Beginn der naechsten taeglichen Sicherung (ISO 8601); fehlt, wenn aus",
      "type": "string"
    },
    "sicherung_geprueft": {
      "description": "Nur lesend: Trockenlauf der Wiederherstellung des neuesten Standes (stand, am, ergebnis ok oder fehler, befund, befund_code); fehlt, solange keiner lief",
      "type": "object"
    },
    "sicherung_letzte": {
      "description": "Zeit und Ordner der letzten taeglichen Sicherung seit dem Start",
      "type": "string"
    },
    "sicherung_taeglich": {
      "description": "HH:MM: taeglich um diese Zeit das Datenverzeichnis sichern (7 Staende); fehlt = aus",
      "type": "string"
    },
    "sicherung_wiederhergestellt": {
      "description": "Nur lesend: aus welchem Stand (stand, am, version; ISO 8601) das Datenverzeichnis zuletzt wiederhergestellt wurde; fehlt, wenn nie",
      "type": "object"
    },
    "umwandlung_gleichzeitig": {
      "description": "hoechstens so viele video_umwandeln gleichzeitig; fehlt = ohne Grenze",
      "type": "integer"
    },
    "umwandlung_je_tag": {
      "description": "hoechstens so viele video_umwandeln beginnen je Tag (mit Nachtfenster je Nacht); fehlt = ohne Grenze",
      "type": "integer"
    },
    "umwandlung_nachtfenster": {
      "description": "z. B. 23:00-06:30 (Ortszeit des Servers); fehlt = jederzeit",
      "type": "string"
    },
    "umwandlung_reihenfolge": {
      "enum": [
        "weiterschauen",
        "angelegt"
      ],
      "type": "string"
    },
    "umwandlungen_je_tag": {
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: alter Name von umwandlung_je_tag",
      "type": "integer"
    }
  },
  "required": [
    "umwandlung_reihenfolge",
    "herkunft"
  ],
  "type": "object"
}
```

### `dvds_einreihen` (Alle DVDs zum Umwandeln einreihen)

Legt video_umwandeln fuer alle DVD-Titel mit umwandlung moeglich an (wie POST /auftraege/einreihen): zuerst Filme (angefangene, dann nach Jahr, neuere zuerst), dann Serien Staffel fuer Staffel in Spielreihenfolge; hoechstens grenze Titel je Aufruf (Standard 100, hoechstens 500), eine Staffel wird nicht geteilt. Mit probe true wird nur gezaehlt und die Reihenfolge gezeigt. Die Auftraege holt der Umwandler nur im Nachtfenster (nachtfenster in der Antwort). uebrig sagt, wie viele DVD-Titel danach noch bleiben (naechster Aufruf). Mit vorschaubilder true zusaetzlich je DVD-Titel ohne Poster einen Auftrag vorschaubild (ein Bild bei 10 % der Laufzeit als Poster-Rueckfall; ohne Grenze und Nachtfenster, dauert Sekunden).

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "grenze": {
      "description": "Hoechstens so viele Titel (Standard 100)",
      "maximum": 500,
      "minimum": 1,
      "type": "integer"
    },
    "parameter": {
      "description": "wie auftrag_anlegen fuer video_umwandeln (crf, preset), fuer jeden Titel gleich",
      "type": "object"
    },
    "probe": {
      "description": "Nur zaehlen und die Reihenfolge zeigen, nichts anlegen",
      "type": "boolean"
    },
    "vorschaubilder": {
      "description": "Zusaetzlich vorschaubild fuer alle DVD-Titel ohne Poster",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "abgelehnt": {
      "items": {
        "properties": {
          "grund": {
            "type": "string"
          },
          "grund_code": {
            "type": "string"
          },
          "grund_werte": {
            "type": "object"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "titel_id",
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "dauer": {
      "description": "Summe der Laufzeiten in Sekunden",
      "type": "number"
    },
    "filme": {
      "type": "integer"
    },
    "folgen": {
      "type": "integer"
    },
    "meldung": {
      "type": "string"
    },
    "meldung_code": {
      "type": "string"
    },
    "meldung_werte": {
      "type": "object"
    },
    "moeglich": {
      "type": "integer"
    },
    "nachtfenster": {
      "type": "string"
    },
    "nachtfenster_offen": {
      "type": "boolean"
    },
    "neu": {
      "type": "integer"
    },
    "probe": {
      "type": "boolean"
    },
    "titel": {
      "items": {
        "properties": {
          "auftrag_id": {
            "type": "string"
          },
          "dauer": {
            "type": "number"
          },
          "folge": {
            "type": "integer"
          },
          "jahr": {
            "type": "integer"
          },
          "platz": {
            "type": "integer"
          },
          "serie_id": {
            "type": "string"
          },
          "staffel": {
            "type": "integer"
          },
          "titel": {
            "type": "string"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "titel_id",
          "titel"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "uebersprungen": {
      "description": "Warum DVD-Abbilder nicht dabei sind (schon_umgewandelt, uebersprungen_abbild_fehlt, uebersprungen_gleiche_datei ...)",
      "items": {
        "properties": {
          "folgen": {
            "type": "integer"
          },
          "grund": {
            "type": "string"
          },
          "grund_code": {
            "type": "string"
          },
          "grund_werte": {
            "type": "object"
          },
          "pfad": {
            "type": "string"
          },
          "quelle_id": {
            "type": "string"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "uebrig": {
      "type": "integer"
    },
    "vorschaubilder": {
      "description": "Mit vorschaubilder: neu angelegte (bei probe moegliche) vorschaubild",
      "type": "integer"
    }
  },
  "required": [
    "probe",
    "moeglich",
    "neu",
    "uebrig",
    "filme",
    "folgen",
    "dauer",
    "titel",
    "abgelehnt",
    "meldung"
  ],
  "type": "object"
}
```

### `auftraege_uebersicht` (Warteschlange des Umwandlers)

Wie weit die Auftraege des Umwandlers sind (wie GET /auftraege/uebersicht): Anzahl je Status, wann der naechste video_umwandeln beginnt (naechster_start) und warum nicht sofort (wartet_auf: nachtfenster, gleichzeitig, tagesgrenze), seit wann einer laeuft (laeuft_seit) und wann er fertig ist (naechster_fertig), Restzeit und voraussichtliches Ende der Schlange (fertig_etwa), belegter und freier Platz, und welche Umwandler sich melden (umwandler, mit fehlt: [ffmpeg], wenn einem das Werkzeug fehlt). Fuer Fragen wie 'wie lange rechnet der Pi noch' oder 'warum wird nichts umgewandelt'. Einzelne Auftraege: Ressource mediathek://auftraege.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "anzahl": {
      "description": "je Status, alle Arten",
      "type": "object"
    },
    "belegt": {
      "type": "integer"
    },
    "belegt_video": {
      "type": "integer"
    },
    "fertig_etwa": {
      "type": "string"
    },
    "film_sekunden": {
      "type": "number"
    },
    "frei": {
      "items": {
        "properties": {
          "frei": {
            "type": "integer"
          },
          "quelle_id": {
            "type": "string"
          }
        },
        "required": [
          "quelle_id",
          "frei"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gemessen": {
      "type": "integer"
    },
    "geschwindigkeit": {
      "description": "Sekunden Film je Sekunde Rechenzeit",
      "type": "number"
    },
    "gleichzeitig": {
      "type": "integer"
    },
    "heute_begonnen": {
      "type": "integer"
    },
    "je_tag": {
      "type": "integer"
    },
    "laeuft_seit": {
      "type": "string"
    },
    "meldung": {
      "type": "string"
    },
    "meldung_code": {
      "type": "string"
    },
    "meldung_werte": {
      "type": "object"
    },
    "nachtfenster": {
      "type": "string"
    },
    "nachtfenster_offen": {
      "type": "boolean"
    },
    "naechster_fertig": {
      "type": "string"
    },
    "naechster_start": {
      "type": "string"
    },
    "platz_geschaetzt": {
      "type": "integer"
    },
    "restzeit": {
      "description": "Rechenzeit der Schlange in Sekunden",
      "type": "number"
    },
    "umwandler": {
      "description": "Umwandler der letzten 15 Minuten; fehlt[] nennt fehlende Werkzeuge (ffmpeg)",
      "items": {
        "properties": {
          "arten": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "fehlt": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "name": {
            "type": "string"
          },
          "umwandler": {
            "type": "object"
          },
          "zuletzt": {
            "type": "string"
          }
        },
        "required": [
          "name",
          "zuletzt",
          "arten"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "video": {
      "description": "nur video_umwandeln, je Status",
      "type": "object"
    },
    "wartet_auf": {
      "enum": [
        "nachtfenster",
        "gleichzeitig",
        "tagesgrenze"
      ],
      "type": "string"
    }
  },
  "required": [
    "anzahl",
    "video",
    "heute_begonnen",
    "film_sekunden",
    "gemessen",
    "belegt",
    "belegt_video",
    "frei",
    "meldung"
  ],
  "type": "object"
}
```

### `auftrag_abbrechen` (Auftrag abbrechen)

Bricht einen wartenden oder laufenden Auftrag ab (wie DELETE /auftraege/{id}); ein laufender Umwandler hoert beim naechsten Melden auf, sein Zwischenstand wird verworfen. Ein beendeter Auftrag ist ein Fehler. Nur auf Wunsch des Nutzers; wiederholen geht danach mit auftrag_wiederholen.

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "auftrag_id": {
      "description": "Auftrag, z. B. auf-12 (Ressource mediathek://auftraege)",
      "type": "string"
    }
  },
  "required": [
    "auftrag_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "auftrag": {
      "properties": {
        "angelegt_am": {
          "type": "string"
        },
        "art": {
          "type": "string"
        },
        "bearbeiter": {
          "type": "string"
        },
        "datei_id": {
          "type": "string"
        },
        "ergebnis_datei_id": {
          "type": "string"
        },
        "fortschritt": {
          "type": "number"
        },
        "id": {
          "type": "string"
        },
        "meldung": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "quelle_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "wartet",
            "laeuft",
            "fertig",
            "fehler",
            "abgebrochen"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "ziel": {
          "type": "object"
        }
      },
      "required": [
        "id",
        "art",
        "status",
        "angelegt_am"
      ],
      "type": "object"
    }
  },
  "required": [
    "auftrag"
  ],
  "type": "object"
}
```

### `auftrag_wiederholen` (Auftrag wiederholen)

Legt einen Auftrag mit fehler oder abgebrochen neu an (wie POST /auftraege/{id}/wiederholen), mit derselben Art, Datei, Ziel und Parametern; video_umwandeln liest den DVD-Titel neu. Ist ein gleicher Auftrag schon offen, kommt dieser zurueck (neu false). Wartende oder fertige Auftraege lassen sich nicht wiederholen.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "auftrag_id": {
      "description": "Auftrag, z. B. auf-12 (Ressource mediathek://auftraege)",
      "type": "string"
    }
  },
  "required": [
    "auftrag_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "auftrag": {
      "properties": {
        "angelegt_am": {
          "type": "string"
        },
        "art": {
          "type": "string"
        },
        "bearbeiter": {
          "type": "string"
        },
        "datei_id": {
          "type": "string"
        },
        "ergebnis_datei_id": {
          "type": "string"
        },
        "fortschritt": {
          "type": "number"
        },
        "id": {
          "type": "string"
        },
        "meldung": {
          "type": "string"
        },
        "parameter": {
          "type": "object"
        },
        "quelle_id": {
          "type": "string"
        },
        "status": {
          "enum": [
            "wartet",
            "laeuft",
            "fertig",
            "fehler",
            "abgebrochen"
          ],
          "type": "string"
        },
        "titel_id": {
          "type": "string"
        },
        "ziel": {
          "type": "object"
        }
      },
      "required": [
        "id",
        "art",
        "status",
        "angelegt_am"
      ],
      "type": "object"
    },
    "neu": {
      "type": "boolean"
    }
  },
  "required": [
    "auftrag",
    "neu"
  ],
  "type": "object"
}
```

### `quelle_inhalt` (Dateien einer Quelle)

Dateien einer Quelle, wie sie auf dem Datentraeger liegen (wie GET /quellen/{id}/inhalt), sortiert nach pfad: Groesse, Medienart, zugeordnete Fassungen (datei_ids), Sidecar-Zustand (sidecar: vorhanden, fehlt, bei einer Sidecar ohne ihre Datei verwaist) und verfuegbar_grund. Fuer Einrichtung und Fehlersuche ('warum fehlt diese Datei im Katalog', 'welche Sidecars sind verwaist'). Filter pfad (Unterordner), medienart, sidecar; Seiten mit nach. Recht verwalten.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "medienart": {
      "items": {
        "enum": [
          "video",
          "abbild",
          "ton",
          "untertitel",
          "sonstige"
        ],
        "type": "string"
      },
      "type": "array"
    },
    "nach": {
      "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)",
      "type": "string"
    },
    "pfad": {
      "description": "Nur diesen Unterordner, relativ zur Quelle",
      "type": "string"
    },
    "quelle_id": {
      "description": "Quelle, z. B. qu-mediathek (GET /quellen)",
      "type": "string"
    },
    "sidecar": {
      "enum": [
        "vorhanden",
        "fehlt",
        "verwaist"
      ],
      "type": "string"
    }
  },
  "required": [
    "quelle_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "datei_ids": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "geaendert_am": {
            "type": "string"
          },
          "groesse": {
            "type": "integer"
          },
          "medienart": {
            "type": "string"
          },
          "pfad": {
            "type": "string"
          },
          "sidecar": {
            "enum": [
              "vorhanden",
              "fehlt",
              "verwaist"
            ],
            "type": "string"
          },
          "verfuegbar_grund": {
            "enum": [
              "abbild_fehlt",
              "quelle_nicht_erreichbar",
              "wird_kopiert"
            ],
            "type": "string"
          }
        },
        "required": [
          "pfad",
          "groesse",
          "geaendert_am",
          "medienart"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "weiter": {
      "type": "string"
    }
  },
  "required": [
    "eintraege"
  ],
  "type": "object"
}
```

### `quelle_befunde` (Befunde einer Quelle)

Verwaiste Sidecars einer Quelle als Befunde (wie GET /quellen/{id}/befunde): je Fall der erwartete Pfad der fehlenden Datei, grund (abbild_fehlt: Titel stehen noch im Katalog; sidecar_verwaist: nur die Sidecar), die Titel, ein kandidat (Datei gleichen Namens oder gleicher Groesse in einer der Quellen, passt: name_und_groesse, name, groesse) und ein vorschlag (verschieben, neu_rechnen, behalten, sidecar_verwaisen) mit vorschlag_text. Nur Auskunft, aendert nichts; aufraeumen geht mit quelle_aufraeumen. Recht verwalten.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "quelle_id": {
      "description": "Quelle, z. B. qu-mediathek (GET /quellen)",
      "type": "string"
    }
  },
  "required": [
    "quelle_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "abbild_fehlt": {
      "type": "integer"
    },
    "befunde": {
      "items": {
        "properties": {
          "art": {
            "type": "string"
          },
          "fehlt_seit": {
            "type": "string"
          },
          "groesse": {
            "type": "integer"
          },
          "grund": {
            "enum": [
              "abbild_fehlt",
              "sidecar_verwaist"
            ],
            "type": "string"
          },
          "kandidat": {
            "properties": {
              "datei_ids": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "groesse": {
                "type": "integer"
              },
              "passt": {
                "enum": [
                  "name_und_groesse",
                  "name",
                  "groesse"
                ],
                "type": "string"
              },
              "pfad": {
                "type": "string"
              },
              "quelle_id": {
                "type": "string"
              }
            },
            "required": [
              "quelle_id",
              "pfad",
              "groesse",
              "passt"
            ],
            "type": "object"
          },
          "kandidaten": {
            "type": "integer"
          },
          "pfad": {
            "type": "string"
          },
          "titel": {
            "items": {
              "properties": {
                "haengt": {
                  "items": {
                    "type": "string"
                  },
                  "type": "array"
                },
                "id": {
                  "type": "string"
                },
                "im_katalog": {
                  "type": "boolean"
                },
                "jahr": {
                  "type": "integer"
                },
                "serie": {
                  "type": "object"
                },
                "titel": {
                  "type": "string"
                }
              },
              "required": [
                "id",
                "titel",
                "im_katalog"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "vorschlag": {
            "enum": [
              "verschieben",
              "neu_rechnen",
              "behalten",
              "sidecar_verwaisen"
            ],
            "type": "string"
          },
          "vorschlag_code": {
            "type": "string"
          },
          "vorschlag_text": {
            "type": "string"
          },
          "vorschlag_werte": {
            "type": "object"
          }
        },
        "required": [
          "pfad",
          "grund",
          "titel",
          "kandidaten",
          "vorschlag",
          "vorschlag_text"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gelesen_am": {
      "type": "string"
    },
    "mit_kandidat": {
      "type": "integer"
    },
    "quelle_id": {
      "type": "string"
    },
    "sidecar_verwaist": {
      "type": "integer"
    },
    "titel_im_katalog": {
      "type": "integer"
    },
    "vorschlaege": {
      "additionalProperties": {
        "type": "integer"
      },
      "type": "object"
    }
  },
  "required": [
    "quelle_id",
    "gelesen_am",
    "abbild_fehlt",
    "sidecar_verwaist",
    "titel_im_katalog",
    "mit_kandidat",
    "vorschlaege",
    "befunde"
  ],
  "type": "object"
}
```

### `aktualisierung_pruefen` (Aktualisierung des Servers pruefen)

Stand der Selbstaktualisierung (wie GET /aktualisierung): laufende Fassung, Kanal, ob eine neuere Fassung verfuegbar ist, und wie der letzte Lauf ausging (zustand, grund). Mit jetzt true liest der Server die Freigabeliste sofort (sonst taeglich im Nachtfenster). Eingespielt wird nichts. Braucht das Recht verwalten.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "jetzt": {
      "description": "Freigabeliste jetzt lesen",
      "type": "boolean"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "detail": {
      "type": "string"
    },
    "grund": {
      "description": "warum fehlgeschlagen (kanal_nicht_erreichbar, pruefsumme_falsch, signatur_falsch ...)",
      "type": "string"
    },
    "hinweis": {
      "type": "string"
    },
    "kanal": {
      "description": "Adresse der Freigabeliste; null = aus",
      "type": [
        "string",
        "null"
      ]
    },
    "neustart_noetig": {
      "type": "boolean"
    },
    "neustart_um": {
      "description": "Schritt ankuendigung: ab dann spielt der Server ein und startet neu",
      "type": "string"
    },
    "prozent": {
      "type": "integer"
    },
    "schritt": {
      "type": "string"
    },
    "verfuegbar": {
      "description": "neuere Fassung: version, datum, hinweis",
      "type": [
        "object",
        "null"
      ]
    },
    "version": {
      "description": "laufende Fassung",
      "type": "string"
    },
    "wartet_bis": {
      "description": "Schritt warten: so lange wartet der Server hoechstens auf das Ende der Streams",
      "type": "string"
    },
    "weg": {
      "enum": [
        "automatisch",
        "selbst",
        "von_hand"
      ],
      "type": "string"
    },
    "zuletzt_geprueft": {
      "type": [
        "string",
        "null"
      ]
    },
    "zustand": {
      "enum": [
        "keine",
        "verfuegbar",
        "laeuft",
        "fertig",
        "fehlgeschlagen"
      ],
      "type": "string"
    }
  },
  "required": [
    "version",
    "zustand",
    "weg"
  ],
  "type": "object"
}
```

### `aktualisierung_einspielen` (Neue Fassung des Servers einspielen)

Laedt die verfuegbare Fassung, prueft SHA-256 und Signatur und spielt sie ein (wie POST /aktualisierung/einspielen); der Server startet dabei neu. Laeuft ein Stream, wartet er bis zu zehn Minuten auf dessen Ende (schritt warten, wartet_bis) und spielt sonst nicht ein (grund stream_laeuft); nur mit trotz_stream bricht die Wiedergabe kurz ab, der Neustart wird den Zuschauern vorher angekuendigt. Antwortet sofort mit zustand laeuft; den Ausgang zeigt aktualisierung_pruefen. Nur, wenn der Nutzer es ausdruecklich will, und vorher mit aktualisierung_pruefen die Fassung nennen. Braucht das Recht verwalten.

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "trotz_stream": {
      "description": "nicht auf das Ende laufender Streams warten; der Neustart wird den Zuschauern 30 Sekunden vorher angekuendigt. Nur, wenn der Nutzer das ausdruecklich will",
      "type": "boolean"
    },
    "version": {
      "description": "erwartete Fassung aus aktualisierung_pruefen (verfuegbar.version)",
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "detail": {
      "type": "string"
    },
    "grund": {
      "description": "warum fehlgeschlagen (kanal_nicht_erreichbar, pruefsumme_falsch, signatur_falsch ...)",
      "type": "string"
    },
    "hinweis": {
      "type": "string"
    },
    "kanal": {
      "description": "Adresse der Freigabeliste; null = aus",
      "type": [
        "string",
        "null"
      ]
    },
    "neustart_noetig": {
      "type": "boolean"
    },
    "neustart_um": {
      "description": "Schritt ankuendigung: ab dann spielt der Server ein und startet neu",
      "type": "string"
    },
    "prozent": {
      "type": "integer"
    },
    "schritt": {
      "type": "string"
    },
    "verfuegbar": {
      "description": "neuere Fassung: version, datum, hinweis",
      "type": [
        "object",
        "null"
      ]
    },
    "version": {
      "description": "laufende Fassung",
      "type": "string"
    },
    "wartet_bis": {
      "description": "Schritt warten: so lange wartet der Server hoechstens auf das Ende der Streams",
      "type": "string"
    },
    "weg": {
      "enum": [
        "automatisch",
        "selbst",
        "von_hand"
      ],
      "type": "string"
    },
    "zuletzt_geprueft": {
      "type": [
        "string",
        "null"
      ]
    },
    "zustand": {
      "enum": [
        "keine",
        "verfuegbar",
        "laeuft",
        "fertig",
        "fehlgeschlagen"
      ],
      "type": "string"
    }
  },
  "required": [
    "version",
    "zustand",
    "weg"
  ],
  "type": "object"
}
```

### `quelle_aufraeumen` (Verwaiste Sidecars einer Quelle aufraeumen)

Sidecars, deren Datei verschoben oder geloescht wurde (wie POST /quellen/{id}/aufraeumen): verschiebt sie in den Ordner .verwaist der Quelle (geloescht wird nichts) und nimmt ihre Titel aus dem Katalog. Titel, an denen Fortschritt oder ein Merklisteneintrag haengt, bleiben mit ihrer Sidecar (bleibt). Kommt die Datei spaeter zurueck, holt der Server die Sidecar aus .verwaist wieder. Zuerst mit probe true zeigen, was passieren wuerde; ohne probe nur, wenn der Nutzer es will. Welche Sidecars verwaist sind, zeigt GET /quellen/{id} (verwaiste_sidecars).

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "probe": {
      "description": "Nur zaehlen, nichts verschieben",
      "type": "boolean"
    },
    "quelle_id": {
      "description": "Quelle, z. B. qu-mediathek (GET /quellen)",
      "type": "string"
    }
  },
  "required": [
    "quelle_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "bleibt": {
      "items": {
        "properties": {
          "grund": {
            "type": "string"
          },
          "grund_code": {
            "type": "string"
          },
          "grund_werte": {
            "type": "object"
          },
          "pfad": {
            "type": "string"
          },
          "titel_ids": {
            "items": {
              "type": "string"
            },
            "type": "array"
          }
        },
        "required": [
          "pfad",
          "titel_ids",
          "grund"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "fehler": {
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "meldung": {
      "type": "string"
    },
    "meldung_code": {
      "type": "string"
    },
    "meldung_werte": {
      "type": "object"
    },
    "probe": {
      "type": "boolean"
    },
    "quelle_id": {
      "type": "string"
    },
    "titel_entfernt": {
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "verschoben": {
      "description": "Pfade der fehlenden Dateien",
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "ziel": {
      "type": "string"
    }
  },
  "required": [
    "probe",
    "quelle_id",
    "ziel",
    "verschoben",
    "titel_entfernt",
    "bleibt",
    "meldung"
  ],
  "type": "object"
}
```

### `pruefbericht_lesen` (Pruefberichte lesen)

Pruefberichte eines Titels, neueste zuerst: wie eine Fassung auf einem Geraetemodell mit einer App-Version wiedergegeben wurde (ergebnis bestanden|abweichungen|nicht_geprueft, abweichungen mit merkmal, soll, ist). Disc-Menues werden nie geprueft (menues immer nicht_geprueft). Optional nach modell oder datei_id filtern.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "datei_id": {
      "description": "Nur diese Fassung",
      "type": "string"
    },
    "modell": {
      "description": "Nur dieses Geraetemodell, z. B. \"Apple TV 4K (3. Generation)\"",
      "type": "string"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-0001",
      "type": "string"
    }
  },
  "required": [
    "titel_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "berichte": {
      "items": {
        "properties": {
          "abweichungen": {
            "items": {
              "properties": {
                "ist": {},
                "meldung": {
                  "type": [
                    "string",
                    "null"
                  ]
                },
                "merkmal": {
                  "type": "string"
                },
                "playlist": {
                  "type": [
                    "string",
                    "null"
                  ]
                },
                "schwere": {
                  "enum": [
                    "muss",
                    "soll"
                  ],
                  "type": "string"
                },
                "soll": {},
                "spur": {
                  "type": [
                    "integer",
                    "null"
                  ]
                },
                "zeit": {
                  "type": [
                    "number",
                    "null"
                  ]
                }
              },
              "required": [
                "merkmal",
                "soll",
                "ist"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "datei_id": {
            "type": "string"
          },
          "ebenen": {
            "items": {
              "enum": [
                "innen",
                "referenzvergleich",
                "referenz_disc",
                "aussen"
              ],
              "type": "string"
            },
            "type": "array"
          },
          "ergebnis": {
            "enum": [
              "bestanden",
              "abweichungen",
              "nicht_geprueft"
            ],
            "type": "string"
          },
          "geprueft_am": {
            "type": "string"
          },
          "geraet": {
            "properties": {
              "art": {
                "type": "string"
              },
              "ausgabe": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "geraet_id": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "modell": {
                "type": "string"
              }
            },
            "required": [
              "modell"
            ],
            "type": "object"
          },
          "id": {
            "type": "string"
          },
          "menues": {
            "enum": [
              "nicht_geprueft"
            ],
            "type": "string"
          },
          "nicht_geprueft": {
            "items": {
              "properties": {
                "grund": {
                  "type": "string"
                },
                "merkmal": {
                  "type": "string"
                }
              },
              "required": [
                "merkmal",
                "grund"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "playlists": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "pruefplan": {
            "type": [
              "string",
              "null"
            ]
          },
          "software": {
            "properties": {
              "engine": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "name": {
                "type": "string"
              },
              "system": {
                "type": [
                  "string",
                  "null"
                ]
              },
              "version": {
                "type": "string"
              }
            },
            "required": [
              "name",
              "version"
            ],
            "type": "object"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "datei_id",
          "geprueft_am",
          "geraet",
          "software",
          "ebenen",
          "ergebnis",
          "abweichungen",
          "menues"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "letzte_pruefung": {
      "properties": {
        "bericht_id": {
          "type": "string"
        },
        "datei_id": {
          "type": "string"
        },
        "ergebnis": {
          "enum": [
            "bestanden",
            "abweichungen",
            "nicht_geprueft"
          ],
          "type": "string"
        },
        "geprueft_am": {
          "type": "string"
        },
        "modell": {
          "type": "string"
        }
      },
      "type": [
        "object",
        "null"
      ]
    },
    "titel_id": {
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "berichte"
  ],
  "type": "object"
}
```

### `genres_auflisten` (Genres auflisten)

Genre-Familien im Katalog (Drama, Science-Fiction, Krimi ..., aus den Genres der Metadaten, Wikidata P136) mit der Zahl ihrer Titel, haeufigste zuerst, sonstiges zuletzt; je Familie die Genres aus Wikidata darin. id oder name einer Familie oder die Q-ID eines Genres taugen fuer titel_suchen mit genre. Leer, solange keine Metadaten geholt sind.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "sprache": {
      "default": "de",
      "description": "Sprache der Texte (Genres, Beschreibung)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "anzahl": {
            "type": "integer"
          },
          "genres": {
            "items": {
              "properties": {
                "anzahl": {
                  "type": "integer"
                },
                "id": {
                  "type": "string"
                },
                "name": {
                  "type": "string"
                }
              },
              "required": [
                "id",
                "name",
                "anzahl"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "name": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "name",
          "anzahl"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "sprache": {
      "type": "string"
    }
  },
  "required": [
    "eintraege",
    "sprache"
  ],
  "type": "object"
}
```

### `serien_auflisten` (Serien auflisten)

Serien aus den Folgen im Katalog, mit Staffeln, Zahl der Folgen, gesehenen Folgen und naechster Folge zum Weiterschauen.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "ab": {
      "default": 0,
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: ab dem wievielten Eintrag. Neu: nach",
      "minimum": 0,
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "nach": {
      "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)",
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "erste_folge": {
            "properties": {
              "art": {
                "enum": [
                  "film",
                  "folge",
                  "extra"
                ],
                "type": "string"
              },
              "gemerkt": {
                "description": "Auf der Merkliste des Kontos",
                "type": "boolean"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "jahr": {
                "type": "integer"
              },
              "laufzeit": {
                "description": "Sekunden, aus den Metadaten",
                "type": "number"
              },
              "laufzeit_soll": {
                "type": "number"
              },
              "originaltitel": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevanz": {
                "type": "number"
              },
              "serie": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "bestaetigt",
                  "vorschlag",
                  "offen"
                ],
                "type": "string"
              },
              "titel": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "treffer_grund": {
                "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
                "enum": [
                  "titel",
                  "titel_anfang",
                  "titel_woerter",
                  "titel_teilwort",
                  "originaltitel",
                  "serie",
                  "besetzung",
                  "regie",
                  "tippfehler",
                  "inhalt",
                  "jahr"
                ],
                "type": "string"
              },
              "umwandlung": {
                "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
                "enum": [
                  "moeglich",
                  "wartet",
                  "laeuft",
                  "fertig"
                ],
                "type": "string"
              },
              "verfuegbar": {
                "type": "boolean"
              },
              "verfuegbar_grund": {
                "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
                "enum": [
                  "abbild_fehlt",
                  "quelle_nicht_erreichbar",
                  "wird_kopiert"
                ],
                "type": "string"
              }
            },
            "required": [
              "id",
              "art",
              "titel",
              "status",
              "verfuegbar"
            ],
            "type": "object"
          },
          "folgen": {
            "type": "integer"
          },
          "gesehen": {
            "type": "integer"
          },
          "hintergrund": {
            "type": "string"
          },
          "id": {
            "type": "string"
          },
          "naechste_folge": {
            "properties": {
              "art": {
                "enum": [
                  "film",
                  "folge",
                  "extra"
                ],
                "type": "string"
              },
              "gemerkt": {
                "description": "Auf der Merkliste des Kontos",
                "type": "boolean"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "jahr": {
                "type": "integer"
              },
              "laufzeit": {
                "description": "Sekunden, aus den Metadaten",
                "type": "number"
              },
              "laufzeit_soll": {
                "type": "number"
              },
              "originaltitel": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevanz": {
                "type": "number"
              },
              "serie": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "bestaetigt",
                  "vorschlag",
                  "offen"
                ],
                "type": "string"
              },
              "titel": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "treffer_grund": {
                "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
                "enum": [
                  "titel",
                  "titel_anfang",
                  "titel_woerter",
                  "titel_teilwort",
                  "originaltitel",
                  "serie",
                  "besetzung",
                  "regie",
                  "tippfehler",
                  "inhalt",
                  "jahr"
                ],
                "type": "string"
              },
              "umwandlung": {
                "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
                "enum": [
                  "moeglich",
                  "wartet",
                  "laeuft",
                  "fertig"
                ],
                "type": "string"
              },
              "verfuegbar": {
                "type": "boolean"
              },
              "verfuegbar_grund": {
                "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
                "enum": [
                  "abbild_fehlt",
                  "quelle_nicht_erreichbar",
                  "wird_kopiert"
                ],
                "type": "string"
              }
            },
            "required": [
              "id",
              "art",
              "titel",
              "status",
              "verfuegbar"
            ],
            "type": "object"
          },
          "poster": {
            "type": "string"
          },
          "staffeln": {
            "items": {
              "properties": {
                "folgen": {
                  "type": "integer"
                },
                "nummer": {
                  "type": "integer"
                }
              },
              "required": [
                "nummer",
                "folgen"
              ],
              "type": "object"
            },
            "type": "array"
          },
          "titel": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "verfuegbar": {
            "type": "boolean"
          },
          "wikidata_id": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "titel",
          "staffeln",
          "folgen"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gesamt": {
      "type": "integer"
    },
    "weiter": {
      "type": "string"
    }
  },
  "required": [
    "eintraege"
  ],
  "type": "object"
}
```

### `serie_folgen` (Folgen einer Serie)

Folgen einer Serie in Reihenfolge (Staffel, Folge), optional nur eine Staffel. Die IDs taugen fuer titel_pruefen und wiedergabe_starten.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "ab": {
      "default": 0,
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: ab dem wievielten Eintrag. Neu: nach",
      "minimum": 0,
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "nach": {
      "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)",
      "type": "string"
    },
    "serie_id": {
      "description": "Serien-ID aus serien_auflisten, z. B. ser-1399",
      "type": "string"
    },
    "staffel": {
      "minimum": 0,
      "type": "integer"
    }
  },
  "required": [
    "serie_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "art": {
            "enum": [
              "film",
              "folge",
              "extra"
            ],
            "type": "string"
          },
          "gemerkt": {
            "description": "Auf der Merkliste des Kontos",
            "type": "boolean"
          },
          "genres": {
            "items": {
              "type": "string"
            },
            "type": "array"
          },
          "id": {
            "type": "string"
          },
          "jahr": {
            "type": "integer"
          },
          "laufzeit": {
            "description": "Sekunden, aus den Metadaten",
            "type": "number"
          },
          "laufzeit_soll": {
            "type": "number"
          },
          "originaltitel": {
            "type": "string"
          },
          "poster": {
            "type": "string"
          },
          "relevanz": {
            "type": "number"
          },
          "serie": {
            "type": "object"
          },
          "status": {
            "enum": [
              "bestaetigt",
              "vorschlag",
              "offen"
            ],
            "type": "string"
          },
          "titel": {
            "type": "string"
          },
          "tmdb_id": {
            "type": "integer"
          },
          "treffer_grund": {
            "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
            "enum": [
              "titel",
              "titel_anfang",
              "titel_woerter",
              "titel_teilwort",
              "originaltitel",
              "serie",
              "besetzung",
              "regie",
              "tippfehler",
              "inhalt",
              "jahr"
            ],
            "type": "string"
          },
          "umwandlung": {
            "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
            "enum": [
              "moeglich",
              "wartet",
              "laeuft",
              "fertig"
            ],
            "type": "string"
          },
          "verfuegbar": {
            "type": "boolean"
          },
          "verfuegbar_grund": {
            "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
            "enum": [
              "abbild_fehlt",
              "quelle_nicht_erreichbar",
              "wird_kopiert"
            ],
            "type": "string"
          }
        },
        "required": [
          "id",
          "art",
          "titel",
          "status",
          "verfuegbar"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "gesamt": {
      "type": "integer"
    },
    "weiter": {
      "type": "string"
    }
  },
  "required": [
    "eintraege",
    "gesamt"
  ],
  "type": "object"
}
```

### `versatz_lesen` (Versatz lesen)

Ton- und Untertitel-Versatz einer Fassung in Millisekunden (positiv: spaeter). Nie gesetzt: beide 0.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "datei_id": {
      "description": "Fassungs-ID aus titel_pruefen (titel.fassungen[].id), z. B. dat-3",
      "type": "string"
    }
  },
  "required": [
    "datei_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "datei_id": {
      "type": "string"
    },
    "geaendert_am": {
      "type": "string"
    },
    "geraet_id": {
      "type": "string"
    },
    "ton_ms": {
      "type": "integer"
    },
    "untertitel_ms": {
      "type": "integer"
    }
  },
  "required": [
    "datei_id",
    "ton_ms",
    "untertitel_ms"
  ],
  "type": "object"
}
```

### `versatz_setzen` (Versatz setzen)

Setzt Ton- und/oder Untertitel-Versatz einer Fassung (Millisekunden, -5000 bis 5000, positiv: spaeter). Gilt fuer alle Geraete; nicht angegebene Werte bleiben.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "datei_id": {
      "description": "Fassungs-ID aus titel_pruefen (titel.fassungen[].id), z. B. dat-3",
      "type": "string"
    },
    "ton_ms": {
      "maximum": 5000,
      "minimum": -5000,
      "type": "integer"
    },
    "untertitel_ms": {
      "maximum": 5000,
      "minimum": -5000,
      "type": "integer"
    }
  },
  "required": [
    "datei_id"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "datei_id": {
      "type": "string"
    },
    "geaendert_am": {
      "type": "string"
    },
    "geraet_id": {
      "type": "string"
    },
    "ton_ms": {
      "type": "integer"
    },
    "untertitel_ms": {
      "type": "integer"
    }
  },
  "required": [
    "datei_id",
    "ton_ms",
    "untertitel_ms"
  ],
  "type": "object"
}
```

### `gleiche_filme_entscheiden` (Gleiche Filme entscheiden)

Entscheidet ueber Titel, die moeglicherweise derselbe Film sind (offene_zuordnungen, gleiche_filme): zusammenlegen macht einen Titel mit allen Fassungen, getrennt merkt sie als verschiedene Filme. Nur nach Rueckfrage beim Nutzer.

Hinweise: aendernd.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "entscheidung": {
      "enum": [
        "zusammenlegen",
        "getrennt"
      ],
      "type": "string"
    },
    "titel_ids": {
      "description": "Titel-IDs der Gruppe",
      "items": {
        "type": "string"
      },
      "minItems": 2,
      "type": "array"
    }
  },
  "required": [
    "titel_ids",
    "entscheidung"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "bleibt": {
      "type": "string"
    },
    "entfernt": {
      "items": {
        "type": "string"
      },
      "type": "array"
    },
    "entscheidung": {
      "enum": [
        "zusammenlegen",
        "getrennt"
      ],
      "type": "string"
    }
  },
  "required": [
    "entscheidung"
  ],
  "type": "object"
}
```

### `merkliste_lesen` (Merkliste lesen)

Titel auf der Merkliste des aktiven Profils (das Profil des Geraets oder Tokens, mit dem das Modell verbunden ist), zuletzt aufgenommen zuerst, mit Kurzform. Jedes Profil hat seine eigene Merkliste.

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "ab": {
      "default": 0,
      "deprecated": true,
      "description": "Veraltet, entfaellt mit Protokoll 1.0.0: ab dem wievielten Eintrag. Neu: nach",
      "minimum": 0,
      "type": "integer"
    },
    "limit": {
      "default": 20,
      "maximum": 100,
      "minimum": 1,
      "type": "integer"
    },
    "nach": {
      "description": "Naechste Seite: der Wert weiter der vorigen Antwort (wie nach bei REST)",
      "type": "string"
    },
    "sprache": {
      "default": "de",
      "description": "Sprache der Texte (Genres, Beschreibung)",
      "enum": [
        "de",
        "en"
      ],
      "type": "string"
    }
  },
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "eintraege": {
      "items": {
        "properties": {
          "hinzugefuegt_am": {
            "type": "string"
          },
          "liste": {
            "type": "string"
          },
          "titel": {
            "properties": {
              "art": {
                "enum": [
                  "film",
                  "folge",
                  "extra"
                ],
                "type": "string"
              },
              "gemerkt": {
                "description": "Auf der Merkliste des Kontos",
                "type": "boolean"
              },
              "genres": {
                "items": {
                  "type": "string"
                },
                "type": "array"
              },
              "id": {
                "type": "string"
              },
              "jahr": {
                "type": "integer"
              },
              "laufzeit": {
                "description": "Sekunden, aus den Metadaten",
                "type": "number"
              },
              "laufzeit_soll": {
                "type": "number"
              },
              "originaltitel": {
                "type": "string"
              },
              "poster": {
                "type": "string"
              },
              "relevanz": {
                "type": "number"
              },
              "serie": {
                "type": "object"
              },
              "status": {
                "enum": [
                  "bestaetigt",
                  "vorschlag",
                  "offen"
                ],
                "type": "string"
              },
              "titel": {
                "type": "string"
              },
              "tmdb_id": {
                "type": "integer"
              },
              "treffer_grund": {
                "description": "Nur bei Suche: worueber der Titel getroffen wurde; die Liste ist danach geordnet (titel vor titel_anfang vor titel_woerter vor titel_teilwort vor besetzung)",
                "enum": [
                  "titel",
                  "titel_anfang",
                  "titel_woerter",
                  "titel_teilwort",
                  "originaltitel",
                  "serie",
                  "besetzung",
                  "regie",
                  "tippfehler",
                  "inhalt",
                  "jahr"
                ],
                "type": "string"
              },
              "umwandlung": {
                "description": "DVD-Fassung (MPEG-2): moeglich (noch nichts angelegt), wartet/laeuft (Auftrag video_umwandeln), fertig (Fassung umgewandelt mit H.264)",
                "enum": [
                  "moeglich",
                  "wartet",
                  "laeuft",
                  "fertig"
                ],
                "type": "string"
              },
              "verfuegbar": {
                "type": "boolean"
              },
              "verfuegbar_grund": {
                "description": "Nur bei verfuegbar false: abbild_fehlt (Datei verschoben oder geloescht, Sidecar noch da), quelle_nicht_erreichbar (Mount weg), wird_kopiert (Datei waechst noch)",
                "enum": [
                  "abbild_fehlt",
                  "quelle_nicht_erreichbar",
                  "wird_kopiert"
                ],
                "type": "string"
              }
            },
            "required": [
              "id",
              "art",
              "titel",
              "status",
              "verfuegbar"
            ],
            "type": "object"
          },
          "titel_id": {
            "type": "string"
          }
        },
        "required": [
          "titel_id",
          "liste",
          "hinzugefuegt_am"
        ],
        "type": "object"
      },
      "type": "array"
    },
    "weiter": {
      "type": "string"
    }
  },
  "required": [
    "eintraege"
  ],
  "type": "object"
}
```

### `merkliste_setzen` (Merkliste setzen)

Setzt einen Titel auf die Merkliste des aktiven Profils (gemerkt true) oder nimmt ihn herunter (false). Idempotent.

Hinweise: idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {
    "gemerkt": {
      "type": "boolean"
    },
    "titel_id": {
      "description": "Titel-ID aus titel_suchen, z. B. tit-12",
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "gemerkt"
  ],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "gemerkt": {
      "type": "boolean"
    },
    "hinzugefuegt_am": {
      "type": "string"
    },
    "titel_id": {
      "type": "string"
    }
  },
  "required": [
    "titel_id",
    "gemerkt"
  ],
  "type": "object"
}
```

### `profile_auflisten` (Profile auflisten)

Profile des Servers (Name, Farbe, Symbol, Altersfreigabe, ob eine PIN gesetzt ist) und das aktive Profil dieser Verbindung. Merkliste, Fortschritt und Versatz gelten je Profil; Titel ueber der Altersfreigabe des aktiven Profils fehlen in den Listen. Wechseln kann nur der Mensch in der App (PIN).

Hinweise: nur lesend, idempotent.
Eingabe:

```json
{
  "additionalProperties": false,
  "properties": {},
  "required": [],
  "type": "object"
}
```
Ausgabe (`structuredContent`):

```json
{
  "properties": {
    "aktiv": {
      "description": "Profil-ID dieser Verbindung",
      "type": "string"
    },
    "eintraege": {
      "items": {
        "properties": {
          "angelegt_am": {
            "type": "string"
          },
          "farbe": {
            "type": "string"
          },
          "fsk": {
            "type": "integer"
          },
          "geaendert_am": {
            "type": "string"
          },
          "id": {
            "type": "string"
          },
          "name": {
            "type": "string"
          },
          "ohne_fsk_zeigen": {
            "type": "boolean"
          },
          "pin_gesetzt": {
            "type": "boolean"
          },
          "standard": {
            "type": "boolean"
          },
          "symbol": {
            "type": "string"
          }
        },
        "required": [
          "id",
          "name",
          "pin_gesetzt",
          "standard",
          "angelegt_am"
        ],
        "type": "object"
      },
      "type": "array"
    }
  },
  "required": [
    "eintraege",
    "aktiv"
  ],
  "type": "object"
}
```

## 6. Beispiel: ein Aufruf auf dem Draht

### 6.1 Revision 2026-07-28

```http
POST /mcp HTTP/1.1
Content-Type: application/json
Accept: application/json, text/event-stream
Authorization: Bearer mh1_...
MCP-Protocol-Version: 2026-07-28
Mcp-Method: tools/call
Mcp-Name: zuordnung_setzen

{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"zuordnung_setzen","arguments":{"titel_id":"tit-0001","tmdb_id":38541},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"claude-code","version":"2.1.319"}}}}
```

```json
{"id":5,"jsonrpc":"2.0","result":{"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"cinevia","title":"Cinevia (Beispielkatalog)","version":"0.1.0"}},"content":[{"text":"Titel tit-0001 (The Divide) ist bestaetigt und gesperrt (Web-Oberflaeche, 2026-11-08T14:12:00Z). Zum Aendern entsperren: true mitsenden.","type":"text"}],"isError":true,"resultType":"complete"}}
```

Mit `progressToken` in `_meta` (hier `quelle_scannen`) antwortet der Server als SSE, ohne
Ereignis-IDs:

```text
HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-cache
X-Accel-Buffering: no

event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Lese Sicherung/BD_0031.img","progress":0,"progressToken":"p1","total":2}}

event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"fertig","progress":2,"progressToken":"p1","total":2}}

event: message
data: {"id":6,"jsonrpc":"2.0","result":{"_meta":{...},"content":[{"text":"Scan auf-0001: 2 Dateien geprueft, 0 neu, 0 geaendert, 0 entfernt.","type":"text"}, ...],"isError":false,"resultType":"complete","structuredContent":{"auftrag":{...}}}}
```

### 6.2 Revisionen mit Sitzung

```http
POST /mcp HTTP/1.1
Content-Type: application/json
Accept: application/json, text/event-stream
Authorization: Bearer mh1_...
Mcp-Session-Id: 40153b60ae693f926ada3eb61f9a5886
MCP-Protocol-Version: 2025-11-25

{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"zuordnung_setzen","arguments":{"titel_id":"tit-0001","tmdb_id":38541}}}
```

```json
{"jsonrpc":"2.0","id":5,"result":{"isError":true,"content":[{"type":"text","text":"Titel tit-0001 (The Divide) ist bestaetigt und gesperrt (Web-Oberflaeche, 2026-11-08T14:12:00Z). Zum Aendern entsperren: true mitsenden."}]}}
```

Mit `progressToken` (hier `quelle_scannen`) antwortet der Server als SSE:

```text
id: 1
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Lese Sicherung/BD_0031.img","progress":0,"progressToken":"p1","total":2}}

id: 2
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"Lese Sicherung/UHD_0007.img","progress":1,"progressToken":"p1","total":2}}

id: 3
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"message":"fertig","progress":2,"progressToken":"p1","total":2}}

id: 4
event: message
data: {"id":3,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"Scan auf-0001: 2 Dateien geprueft, 0 neu, 0 geaendert, 0 entfernt."}, ...],"isError":false,"structuredContent":{"auftrag":{...}}}}
```

### 6.3 Ergebnis mit Bild

Ein Werkzeug, das ein Bild zurueckgibt (hier ein Bildschirmfoto der App, 1x1 Bildpunkte gekuerzt),
liefert es als eigenen Inhalt statt als Base64 im Text; Clients wie Claude Code zeigen es dem Modell
als Bild. Beide Aeren gleich:

```json
{"jsonrpc":"2.0","id":8,"result":{"content":[{"type":"text","text":"1x1 Bildpunkte"},{"type":"image","data":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","mimeType":"image/png"},{"type":"text","text":"{\n  \"breite\" : 1,\n  \"hoehe\" : 1\n}"}],"isError":false,"structuredContent":{"breite":1,"hoehe":1}}}
```

Im Kern (`FilmhortMCP`):

```swift
WerkzeugErgebnis(struktur: ["breite": 1, "hoehe": 1], text: "1x1 Bildpunkte",
                 bilder: [WerkzeugBild(daten: png, mimeType: "image/png")])
```

Liegt das Bild schon als Base64 vor: `WerkzeugBild(base64: text, mimeType: "image/png")` (ungueltiges
Base64 ergibt `nil`). Test: `FilmhortMCP/Tests/FilmhortMCPTests/BildTests.swift`.
