# Der Server: Betrieb und Schnittstellen (Stand 08.11.2026)

Was der Server heute kann und wie man ihn anspricht. Massgeblich fuer das Protokoll ist
`protokoll/openapi.yaml`; die JSON-Formen kommen aus dem Paket `FilmhortProtokoll` im selben Repo.
Hier steht, was davon umgesetzt ist und was der Server zusaetzlich hat. Offene Punkte in
docs/offen.md.

## Start

    cinevia-server --quelle ~/Filme [--daten <verzeichnis>] [--port 8443] [--name Wohnzimmer-Pi]

Beim Start schreibt der Server auf stdout:

    TLS-Fingerabdruck (SHA-256): 5F:48:...:72
    Schluessel-Kennung (SPKI SHA-256): 7ERbAYFCrst4BrZBx/zn0vTQBdaKg2WYep/dCaAL/Do=
    Cinevia laeuft: https://<rechner>:8443/api/v1/server

Danach kuendigt er sich per Bonjour an (Abschnitt Bonjour; `--ohne-bonjour` bzw.
`"bonjour": false` schaltet das ab). SIGTERM und SIGINT beenden ihn mit einem Bonjour-Abschied.

Im Datenverzeichnis liegen `katalog.sqlite` (Dateien, Titel, Fassungen, Auftraege, Abgleich,
Pruefberichte), `zugang.sqlite` (Geraete, Tokens, Server-ID; nur fuer den Server-Benutzer lesbar),
`tls/` (Zertifikat und Schluessel), `abgleich.sqlite` und `bilder/` (Zwischenspeicher fuer Wikidata,
TMDB und Poster) und optional `konfiguration.json` (Felder wie `Konfiguration.swift`; unbekannte
Felder sind ein Fehler). Fuer die Zuordnung: `bestandsliste` (Pfad zu `bestand.csv`), `abgleich`
(Standard `true`), `tmdbSchluessel`, `abgleichKontakt` (Kontakt im `User-Agent` der Abrufe, E-Mail oder
Adresse des Betreibers; Standard die Projektadresse), `sidecars` (Standard `true`; `false` fuer nur lesbare Quellen
oder eine zweite Instanz auf denselben Quellen). `doppelReparatur` (Standard `false`) schaltet die einmalige Reparatur
falscher Doppel beim Einlesen ein (Abschnitt "Fehlende Dateien", Reparatur); `doppelReparaturProbe` (Standard
`false`) schreibt beim ersten vollen Einlesen nach dem Start nur ins Log, was sie taete; `linksNachAussen` (Standard
`true`; `false`: Links in den Quellen nur folgen, wenn ihr Ziel in einer Quelle liegt, Abschnitt "Links in Quellen"). Fuer Auftraege: `umwandlungNachtfenster` und
`umwandlungReihenfolge` (Abschnitt Auftraege). Fuer Browser: `webOrdner` und `corsUrspruenge`
(Abschnitt Browser-Client). Fuer die Selbstaktualisierung: `aktualisierungKanal` (Adresse der Freigabeliste,
`""` = aus; betrieb.md "Aktualisieren ohne Handarbeit"), dazu fuer einen Kanal hinter eigenem Zertifikat
`aktualisierungKanalFingerabdruck` (SPKI-SHA-256, Base64) oder `aktualisierungKanalCA` (absoluter Pfad zu einer
PEM-Datei); beides gilt nur fuer den Kanal (betrieb.md "Kanal hinter eigenem Zertifikat"). Fuer die Schonung der Karte (betrieb.md "Was der Pi
schreibt"): `auditTage` (90, 0 = keine Frist), `auditMegabyte` (50, 0 = keine Grenze),
`fortschrittSichernSekunden` (60, 0 = jeden Wiedergabestand sofort). Fuer Verbindungen: `leerlaufSekunden` (Standard 300, 0 = ohne; ohne
Lesen und Schreiben so lange offen, dann zu, auch vor dem TLS-Handshake), `verbindungenJeClient`
(32) und `verbindungenGesamt` (512); darueber schliesst der Server neue Verbindungen sofort nach dem
Annehmen, ohne Antwort, und meldet das hoechstens einmal je Minute im Log. Der Ereignisstrom
(Lebenszeichen alle 20 s) und `abholen` (30 s) bleiben offen; ein pausierter Player, der nicht mehr
liest, verliert die Verbindung nach dem Leerlauf und setzt mit `Range` neu an. Fuers Einlesen:
`einlesenAlleSekunden` (Zeitplan, Standard 600) und `einlesenNachRuheSekunden` (Standard 60, 0 = nur
nach Zeitplan): der Server beobachtet die Ordner der Quellen (kqueue auf macOS, inotify auf Linux;
auf macOS hoechstens 2048 Ordner bzw. die Haelfte der offenen Dateien, auf Linux drei Viertel von
`fs.inotify.max_user_watches`, hoechstens 65536; die tiefsten fehlen dann, das Log warnt einmal) und liest eine Quelle ein, sobald sich darin Videos, Abbilder, Untertitel oder Ordner
geaendert haben und es so lange ruhig war; waechst eine Datei noch, wartet er weiter. Sidecars,
die der Server selbst schreibt, loesen nichts aus. Zeitplan und Ereignisse laufen nacheinander in
einer Schleife, danach jeweils der Abgleich. Ordner auf Netzlaufwerken (NFS, SMB/CIFS, AFP, WebDAV, sshfs, 9p,
Ceph, Gluster; macOS: `statfs` ohne `MNT_LOCAL`, Linux: Typ in `/proc/self/mountinfo`) beobachtet
er nicht und steigt nicht in sie hinein; sie kommen nur mit dem Zeitplan. Das Log nennt sie einmal
("... auf einem Netzlaufwerk, dort nur nach Zeitplan"). Ist `einlesenAlleSekunden` 0 und liegt
eine Quelle auf einem Netzlaufwerk, gilt trotzdem der Standard von 600 s (mit Warnung).

Nach jedem vollen Einlesen (Server-Sitzung 65, Befund aus Lauf 59 am Pi): **gescheiterte Sidecars** ("Sidecar neben …
nicht geschrieben", etwa ohne Schreibrecht im Ordner) merkt sich der Katalog je Titel (`meta` `sidecar_offen`) und
schreibt sie nach jedem vollen Einlesen erneut, ohne je Datei wieder zu warnen; gelingt es, steht "Sidecars nachgeholt:
n geschrieben, m Titel weiter nicht schreibbar" im Log. Alle Sidecars einmal neu zu schreiben, ist nicht gebaut: neben
einem falschen Doppel schriebe das die fremden Titel neben die fremde Datei. **Nicht lesbare Dateien**: fuer jede
vorhandene Datei einer erreichbaren Quelle prueft der Server das Leserecht (`access`, liest nichts) und nennt die Zahl
je Quelle in `GET /quellen` als `nicht_lesbar` (fehlt, wenn alle lesbar sind; additiv); beim Wechsel eine Warnung
"Quelle archiv: 143 Dateien fuer den Server nicht lesbar (Leserecht fehlt): …". Stream und HLS solcher Dateien
antworten wie bisher `500 datei_nicht_lesbar`. Abhilfe: docs/betrieb.md, "Rechte der Quellen". Tests: `NachholenTests`.

Einlesen unter Last (Server-Sitzung 17, Befund am Pi mit Sicherungslaeufen auf demselben RAID):

- Der erste Lauf nach dem Start kommt erst nach dem Lauschen, wenn der Katalog schon Dateien hat
  (Log "Lese die Quellen im Hintergrund ein"); bis dahin gilt der Katalog vom letzten Lauf. Mit leerem
  Katalog liest der Server wie bisher vorher ein. Die Logzeile "Katalog: ..." nennt die Dauer.
- Dateien, die noch geschrieben werden, bleiben ohne Technik und Fassung bis zum naechsten Lauf
  ("n Dateien werden noch geschrieben"): Groesse oder Aenderungszeit anders als beim Auflisten, oder
  vor weniger als 60 s geaendert und nach 2 s anders. Versteckte Namen (rsync `.name.XXXXXX`) und
  `.teil` sieht das Einlesen ohnehin nicht. Vorher entstand fuer ein halb kopiertes Abbild eine
  Fassung ohne Technik ("Kopf ... nicht lesbar").
- Laeuft ein Stream (Medienanfrage oder ausgelieferter Block in den letzten 20 s), liest das Einlesen
  eine Datei zur Zeit und macht danach eine Pause so lang wie das Lesen, mindestens 0,2 s
  ("Einlesen gedrosselt").

Anfragegrenze: `anfragenJeSekunde` (Standard 20, 0 = aus) und `anfragenSpitze` (60) je Token und je
Verbindung fuer alle Wege ausser Medien (`/stream`, `/hls`, `/titelstrom`, `/inhalt`, `/kapitel`,
`/untertitel`), Bildern, `/ereignisse` und den Wegen des Umwandlers (`abholen`, `fortschritt`,
`ergebnis`). Eine Liste mit `limit` ueber 50 zaehlt je angefangene 50 einmal (`limit=200`: vier).
Darueber `429 zu_viele_anfragen` mit `Retry-After` und `detail_code: anfragegrenze`; die erste
Abweisung einer Ueberschreitung (danach 60 s ohne Abweisung) schreibt eine Warnung ins Log und eine
Zeile `anfragegrenze` ins Audit. `/mcp` zaehlt je Verbindung.

Fremde und kaputte Anfragen (Server-Sitzung 51, gemessen mit `pruefen/werkzeuge/boese_anfragen.py` gegen einen
Wegwerf-Server und `FuzzAnfragenTests` in `fuzz:lang`; der Server steht oft fuer alle im WLAN sichtbar):

- **Kopf:** hoechstens 80 KB je Anfrage (Vorgabe von swift-nio fuer Zeile und Felder zusammen), darueber `400` und
  Schliessen; auch ein Kopf, der nie endet (8 MiB in Stuecken), endet nach 80 KB. Doppelte oder negative
  `Content-Length`, `Content-Length` mit `chunked`, kaputte Chunks, HTTP/0.9, ein HTTP/2-Vorspann, TLS auf dem Port
  ohne TLS und Zufallsbytes: `400` und Schliessen, ohne Logzeile.
- **Koerper:** JSON hoechstens 64 KB, Vorschaubild 2 MiB, erkannte Untertitel (WebVTT) 4 MiB; darueber `413`. Der
  Rest einer zu grossen Anfrage wird gelesen und verworfen, nicht gesammelt. Tief verschachteltes JSON (32000 Ebenen in
  64 KB) lehnt der Decoder sofort mit `400` ab.
- **Unvollstaendige Anfragen** (weniger Koerper als angekuendigt, ein Chunk, der nie kommt): der Server wartet, bis der
  Leerlauf (300 s) die Verbindung schliesst. Solche Verbindungen zaehlen gegen die Grenzen je Adresse (32) und
  insgesamt (512); ein einzelnes Geraet sperrt damit nur sich selbst. Eine eigene Frist fuer den Kopf gibt es
  absichtlich nicht (docs/offen.md, Entscheidungen der Sitzung 51).
- **Pfade:** Anfragen nennen Kennungen, keine Pfade; `..`, `%2e%2e%2f`, `\`, NUL und kaputtes UTF-8 in Kennungen
  ergeben `404` oder `400`, innere Pfade loest der Abbild-Leser nur im Abbild auf, `/web/` liefert nur Dateien aus
  seinem Ordner.
- **Range:** bis zur Kopfgrenze beliebig viele Teile (rund 7000), Auswertung linear; umgekehrte, leere, fremde Einheiten
  oder nicht-ASCII-Ziffern ergeben die ganze Datei (`200`), `bytes=-0` und Anfaenge hinter dem Ende `416`.
- **Falsche Tokens:** `401`, keine Logzeile, keine Sperre. Ein Token sind 32 Zufallsbytes; Raten ist aussichtslos,
  eine Sperre je Adresse traefe dagegen alle Geraete hinter derselben Adresse und ein Log je Versuch waere eine
  Log-Flut auf Bestellung.
- **Kopplung:** hoechstens 8 wartende, davon **hoechstens 3 je Adresse** (seit Sitzung 51; eine vierte Anfrage derselben
  Adresse verwirft deren aelteste mit Status `verworfen`), 20 Anfragen je Adresse in 15 Minuten, danach `429` fuer 15
  Minuten. Im Log steht je angelegter Kopplung eine Zeile (mit Code) und je Sperre eine: 1000 Kopplungsanfragen eines
  Geraets ergaben 9 Zeilen.
- **Messung** (Debug-Bau, macOS): 60 Einzelfaelle, 300 falsche Tokens, 1000 Kopplungsanfragen und 50 Codes in 12 s, RSS 39 -> 45 MB, 11
  Logzeilen, `/gesundheit` nach jedem Fall `200`, kein Absturz, kein Haenger ausser den zwei absichtlich
  unvollstaendigen Anfragen.

## TLS und Pinning

Der Server erzeugt beim ersten Start einen P-256-Schluessel und ein selbst signiertes Zertifikat
(825 Tage). 30 Tage vor Ablauf signiert er ein neues Zertifikat **mit demselben Schluessel**.

**Clients pinnen den Schluessel, nicht das Zertifikat** (entschieden, docs/offen.md 8): Sie speichern
beim Koppeln den SHA-256 des SubjectPublicKeyInfo (`schluessel_fingerabdruck`, Base64) und pruefen
ihn bei jeder Verbindung. Das uebersteht die Erneuerung des Zertifikats; ein Client, der das
Zertifikat pinnt, muesste nach 795 Tagen neu koppeln. Der Zertifikats-Fingerabdruck (`fingerabdruck`,
hex mit Doppelpunkten) bleibt zum Vergleichen fuer Menschen und fuer die Protokollbeschreibung.

- curl: `curl -k --pinnedpubkey 'sha256//<schluessel_fingerabdruck>' https://...`
- Apple: in `urlSession(_:didReceive:completionHandler:)` den Schluessel des Server-Zertifikats
  (`SecCertificateCopyKey`, `SecKeyCopyExternalRepresentation`) mit dem P-256-SPKI-Kopf versehen,
  hashen und mit dem gespeicherten Wert vergleichen; die Kette selbst nicht pruefen (selbst signiert).
- Erste Verbindung (Trust on first use): Wert aus `/server` oder `POST /pairing` mit dem aus Bonjour
  bzw. der Startausgabe des Servers vergleichen.

## Endpunkte unter `/api/v1`

Die Rechte je Operation und die erwarteten 401/403 stehen vollstaendig in `protokoll/rechte.md` (Quelle
`Rechtematrix` in FilmhortProtokoll, geprueft von `RechtematrixTests` gegen den laufenden Server und von S50).

Kopplung und Tokens (Sitzung 13): Versuchsgrenze je Quelladresse (10 Fehlversuche oder 20 Anfragen in
15 Minuten, dann 15 Minuten 429; `Versuchsgrenze` in `Zugang/Audit.swift`), Token-Laufzeit
`tokenLaufzeitTage`, Rotation `POST /ich/erneuern`, Audit-Log `audit.jsonl` und `GET /audit`
(`verwalten`). Einzelheiten fuer den Betrieb: `docs/betrieb.md` Abschnitt 11.

| Pfad | Methoden | Recht | Stand |
|---|---|---|---|
| `/server` | GET, HEAD | keins | nach Beschreibung, dazu `schluessel_fingerabdruck`, `mcp_pfad` und `last` (`loadavg`, `kerne`, `iowait_prozent` nur Linux, `katalog_ms` der letzten Liste, `stream_laeuft`) |
| `/gesundheit` | GET, HEAD | keins | `status` (`ok` oder `eingeschraenkt` mit `gruende`, Abschnitt Selbstschutz), `version`, `laufzeit_sekunden`, `katalog_bereit`, `einrichtung` (`offen`/`fertig`, Server-Sitzung 31); Anfragegrenze je Verbindung; fuer Healthchecks und als leichte Erreichbarkeitsprobe der Clients (Server-Sitzung 24, betrieb.md "Ueberwachen"; Probe seit Sitzung 27 ausdruecklich erlaubt) |
| `/metrics` | GET, HEAD | `messen` | Prometheus-Textformat 0.0.4: Anfragen je Pfadvorlage/Methode/Status, Bytes, laufende Streams, 429, Auftraege, Katalogzahlen, Last, RSS (Server-Sitzung 24) |
| `/pairing` | POST | keins (nur wenn `pairing_offen`) | nach Beschreibung |
| `/pairing` | GET, HEAD | `verwalten` | Wartende Kopplungen mit Code, neueste zuerst; damit zeigt der Web-Client den Code an, den sonst nur das Log nennt (Server-Sitzung 31) |
| `/pairing/{id}` | GET | keins | nach Beschreibung |
| `/pairing/{id}/bestaetigen` | POST | keins | nach Beschreibung |
| `/pairing/{id}/freigeben` | POST | `verwalten` | Wartende Kopplung am Server freigeben (Web-Oberflaeche, `sudo cinevia-server kopplung bestaetigen <code>`); das Geraet holt den Code dann per `GET /pairing/{id}` (Server-Sitzung 86) |
| `/tokens` | GET, POST | `verwalten` | nach Beschreibung |
| `/tokens/{id}` | DELETE | eigenes Token, fremde mit `verwalten` | nach Beschreibung |
| `/titel` | GET, HEAD | `lesen` | nach Beschreibung (`suche`, `status`, `art`, `serie`, `umwandlung`, `limit`, `nach`); `serie` als TMDB-ID oder `id` aus `/serien`; `poster` nach dem Abgleich, Folgen ohne eigenes erben das der Serie; `umwandlung` je Eintrag mit DVD-Fassung (`moeglich`, `wartet`, `laeuft`, `fertig`), als Filter mehrfach; `weiter=` statt `nach=` gibt `400` (`cursor_heisst_nach`) |
| `/quellen`, `/quellen/{id}` | GET, HEAD | `lesen` | Quellen aus der Konfiguration: `id` (wie `Speicherort.quelle_id`), `name`, `erreichbar`, `dateien` (ohne fehlende), `zuletzt_gescannt`; `wurzel` (Ordner) nur mit `pflegen` oder `verwalten`; `/quellen/{id}` dazu `verwaiste_sidecars` (Server-Sitzung 20); `entfernbar` (ueber die API angelegt); `links` (Links in der Quelle, verfolgt oder mit `grund`, Server-Sitzung 62) |
| `/quellen` | POST | `verwalten` | Quelle zur Laufzeit anlegen: `{"pfad": "/media/platte/Filme"}`; absoluter, lesbarer Ordner, darf keine andere Quelle enthalten oder in ihr liegen (`409 quelle_ueberschneidung`), nicht `/`, kein Systemordner und nicht das Datenverzeichnis enthalten oder darin liegen (`400` mit `quelle_gesperrt`); gespeichert in `<daten>/quellen.json`, eingelesen sofort; `201` mit `Location`; Audit `quelle_angelegt` (Abschnitt Einrichtung) |
| `/quellen/{id}` | DELETE | `verwalten` | Ueber die API angelegte Quelle entfernen (`204`); eine aus der Konfiguration: `409 quelle_fest`; ihre Dateien verschwinden beim naechsten vollstaendigen Einlesen; Audit `quelle_entfernt` |
| `/einrichtung` | POST | keins (nur aus dem eigenen Netz) | Erstes Token (`lesen`, `abspielen`, `steuern`, `pflegen`, `verwalten`, `messen`), solange `einrichtung` `offen` ist; `403 nur_lokales_netz`, `409 schon_eingerichtet`; Audit `einrichtung` (Abschnitt Einrichtung) |
| `/einrichtung/laufwerke` | GET, HEAD | `verwalten` | Eingehaengte Platten und Netzlaufwerke mit Groesse, freiem Platz und bis zu 8 Ordnern mit Videos als Vorschlag fuer Quellen (Abschnitt Einrichtung) |
| `/aktualisierung` | GET, HEAD | `verwalten` | Stand der Selbstaktualisierung: `version`, `kanal`, `zuletzt_geprueft`, `verfuegbar`, `zustand` (`keine`, `verfuegbar`, `laeuft` mit `schritt` und `prozent`, `fertig`, `fehlgeschlagen` mit `grund`), `weg` (`automatisch`, `selbst`, `von_hand`), `hinweis` (Server-Sitzung 32, Aktualisierung/Aktualisierer.swift) |
| `/aktualisierung/kanal/zertifikat` | GET, HEAD | `verwalten` | Zertifikat, das der Kanal jetzt zeigt (`KanalZertifikat`: `rechner`, `port`, `fingerabdruck` als SPKI-SHA-256 in Base64, `zertifikat_sha256`, `betreff`, `aussteller`, `gueltig_bis`, `selbst_signiert`, `system_vertraut`, `vertraut`); `409 kanal_ohne_tls`, `409 keine_aktualisierung` (Kanal aus), `502 kanal_nicht_erreichbar` (Server-Sitzung 53, betrieb.md "Kanal hinter eigenem Zertifikat") |
| `/aktualisierung/kanal/vertrauen` | PUT, DELETE | `verwalten` | `PUT {"fingerabdruck": "..."}`: genau den gesehenen Fingerabdruck fuer diese Kanaladresse speichern; der Server liest das Zertifikat erneut, sonst `409 kanal_fingerabdruck_passt_nicht`; `400` bei falscher Form, `409 kanal_vertrauen_konfiguration`, wenn die Konfiguration das Vertrauen festlegt. `DELETE` vergisst ihn. Antwort jeweils der Stand der Aktualisierung mit `kanal_vertrauen`; Audit `kanal_vertrauen`; nur fuer den Kanal, nie fuer Clients |
| `/aktualisierung/pruefen` | POST | `verwalten` | Freigabeliste sofort lesen statt nachts zwischen 3 und 5 Uhr; Antwort der neue Stand |
| `/aktualisierung/einspielen` | POST | `verwalten` | Signatur, Laden, SHA-256, Einspielen im Hintergrund; `202` mit `zustand: laeuft`, `409 keine_aktualisierung` (Fassung nicht angeboten, Kanal aus), `409 aktualisierung_laeuft`; Audit `aktualisierung`. Laeuft ein Stream und fuehrt der Weg zu einem Neustart: nach Laden und Pruefen `schritt: warten` mit `wartet_bis` (hoechstens 10 Minuten), danach `fehlgeschlagen` mit `grund: stream_laeuft` und fuer weitere Versuche sofort `409 stream_laeuft`; `{"trotz_stream": true}` wartet nicht. Vor jedem Neustart `schritt: ankuendigung` mit `neustart_um` und das Ereignis `server.neustart_angekuendigt` (Abschnitt Ereignisse) |
| `/quellen/{id}/aufraeumen` | POST | `pflegen` | Verwaiste Sidecars nach `.verwaist/`, Titel ohne Fortschritt und Merkliste aus dem Katalog; `?probe=1` zaehlt nur; Audit `aufraeumen` (Abschnitt Einlesen) |
| `/quellen/{id}/inhalt` | GET | `verwalten` | Dateien der Quelle wie auf dem Datentraeger (bei jeder Anfrage gelesen, ohne versteckte Ordner wie `.verwaist/`), nach `pfad`, mit `datei_ids`, `sidecar` (`vorhanden`, `fehlt`, `verwaist`) und `verfuegbar_grund`; Filter `pfad`, `medienart`, `sidecar`; `limit`/`nach`; MCP `quelle_inhalt` (Server-Sitzung 26) |
| `/quellen/{id}/befunde` | GET | `verwalten` | Verwaiste Sidecars als Befunde: erwarteter Pfad, `grund` (`abbild_fehlt`, `sidecar_verwaist`), Titel, `kandidat` (gleicher Name und/oder gleiche Groesse in einer der Quellen) und `vorschlag` (`verschieben`, `neu_rechnen`, `behalten`, `sidecar_verwaisen`); nur lesend; MCP `quelle_befunde` (Server-Sitzung 34, Abschnitt Katalog) |
| `/quellen/{id}/scannen` | POST | `pflegen` | Einlesen jetzt: `202` mit Auftrag `art: scan` und `Location`, laeuft im Server in der Reihe der anderen Einlesen (`wartet`, `laeuft`, `fertig`/`fehler`), Ereignisse `scan.begonnen`/`scan.beendet`; `pfad` liest nur diesen Ordner; `pruefsummen` rechnet danach SHA-256 (Abschnitt Pruefsummen); `409 scan_laeuft` mit `auftrag_id`; `503` ohne Quelle; Audit `scannen`; MCP `quelle_scannen` wartet auf das Ende (Server-Sitzung 26) |
| `/genres` | GET, HEAD | `lesen` | Genre-Familien mit Zahl der Titel, haeufigste zuerst (Abschnitt Metadaten je Titel) |
| `/serien` | GET, HEAD | `lesen` | Serien aus `identitaet.serie` der Folgen (TMDB-ID, sonst Wikidata, sonst Name), Staffeln, erste und naechste Folge nach Fortschritt, Poster der Serie (Abgleich der Serie selbst), sonst der ersten Folge mit Poster (`limit`, `nach`) |
| `/serien/{id}/bilder/poster` | GET, HEAD | `lesen` | Poster der Serie: TMDB (mit Schluessel), sonst Wikidata P3383, P18, Logo P154, nur hochkant; Serien ohne ID nicht (docs/offen.md 37) |
| `/serien/{id}/bilder/hintergrund` | GET, HEAD | `lesen` | Querformat-Bild der Serie (siehe Hintergrundbilder), `Serie.hintergrund` |
| `/serien/{id}/folgen` | GET, HEAD | `lesen` | Folgen nach Staffel und Folge (`staffel`, `limit`, `nach`); unbekannte Serie 404 |
| `/titel/{id}` | GET, HEAD | `lesen` | nach Beschreibung, `ETag`, `If-None-Match`, `letzte_pruefung`; `bilder` nur `poster`, ohne `metadaten` |
| `/titel/{id}/bilder/poster` | GET, HEAD | `lesen` | Poster aus dem Abgleich (Commons oder TMDB), sonst Vorschaubild, sonst Bild des Kandidaten der Zuordnung (Poster aus dem Kandidatenbild), zwischengespeichert, `ETag`; `logo`, `vorschau`: `404` |
| `/titel/{id}/kandidaten/{kandidat}/bild` | GET, HEAD | `lesen` | Poster eines Kandidaten der Pruefliste (Abschnitt Kandidaten mit Bild und Jahr), zwischengespeichert wie die Titelbilder |
| `/titel/{id}/bilder/hintergrund` | GET, HEAD | `lesen` | Querformat-Bild (siehe Hintergrundbilder), Folgen erben das der Serie; `Titel.bilder.hintergrund` |
| `/titel/{id}/pruefberichte` | GET, HEAD / PUT | `lesen` / `pflegen` | nach Beschreibung (`modell`, `datei_id`; `201`/`200`, `400` bei Widerspruch) |
| `/titel/{id}/identitaet` | GET, HEAD | `lesen` | nach Beschreibung |
| `/titel/{id}/identitaet` | PUT | `pflegen` | nach Beschreibung; zu einer neuen `tmdb_id`/`wikidata_id` holt der naechste Abgleich die Belege |
| `/titel/{id}/fassungen` | GET | `lesen` | nach Beschreibung |
| `/dateien/{id}` | GET, HEAD | `lesen` | nach Beschreibung, ohne `sha256` |
| `/dateien/{id}/stream` | GET, HEAD | `abspielen` oder `?zugang=` | nach Beschreibung; `?speicherort=ort-<n>` waehlt einen Speicherort (sonst der erste erreichbare, unbekannt `404`), ohne `307` |
| `/dateien/{id}/hls/{name}` | GET, HEAD | `abspielen` oder `?zugang=` | Erweiterung `hls_remux`: MKV, TS und M2TS mit H.264/HEVC, Ton AAC/AC-3/E-AC-3, Textuntertitel (MKV) als WebVTT (Abschnitt HLS) |
| `/dateien/{id}/inhalt/{innerer_pfad}` | GET, HEAD | `abspielen` oder `?zugang=` | Erweiterung `abbild_inhalt`: Datei aus UDF/ISO wie `/stream`; mit `/` am Ende die Ordnerliste `AbbildOrdner` (Abschnitt Abbild-Inhalt) |
| `/dateien/{id}/titelstrom` | GET, HEAD | `abspielen` oder `?zugang=` | Fassung in `.iso`/`.img` als eine Datei: Blu-ray die Clips der Playlist von IN bis OUT (M2TS), DVD die Zellen des Titels (MPEG-PS); Range wie `/stream` (Abschnitt Aushandeln, Innere Datei) |
| `/dateien/{id}/kapitel` | GET, HEAD | `abspielen` oder `?zugang=` | nach Beschreibung (`playlist`); Zeiten aus Matroska, Blu-ray, DVD und MP4/MOV |
| `/dateien/{id}/untertitel` | GET, HEAD | `abspielen` oder `?zugang=` | nach Beschreibung; `angeboten` je Spur (Abschnitt Kapitel und Untertitel) |
| `/dateien/{id}/untertitel/{spur}` | GET, HEAD | `abspielen` oder `?zugang=` | MKV: Text als WebVTT, PGS und VobSub als `bilder` (Standard) und `roh` (VobSub-`.idx` mit `teil=idx`); Abbilder, M2TS und MPEG-PS: PGS bzw. VobSub aus dem Strom; Bildspuren (auch aus MKV) `503 untertitel_wird_gelesen` waehrend des ersten Lesens |
| `/dateien/{id}/untertitel/{spur}/bilder/{nummer}` | GET, HEAD | `abspielen` oder `?zugang=` | PGS und VobSub als PNG (Abschnitt Kapitel und Untertitel); zaehlt nicht zur Anfragegrenze |
| `/ereignisse` | GET | `lesen` | SSE nach Beschreibung; Ereignisse `titel.*`, `zuordnung.geaendert`, `auftrag.geaendert`, `geraet.*`, `wiedergabe.zustand`, `fortschritt.geaendert`, `liste.geaendert`, `versatz.geaendert`, `strom.luecke`, `aktualisierung.geaendert`, `server.neustart_angekuendigt`, `server.neustart_abgesagt` |
| `/auftraege` | GET, HEAD | `lesen` | nach Beschreibung |
| `/auftraege` | POST | `pflegen` | Arten `glaetten`, `ton_umwandeln` und `video_umwandeln` (Abschnitt Auftraege) |
| `/auftraege/{id}` | GET, HEAD / DELETE | `lesen` / `pflegen` | nach Beschreibung |
| `/auftraege/abholen` | POST | `umwandeln` | nach Beschreibung, Long Polling bis 30 s |
| `/auftraege/{id}/fortschritt` | PUT | `umwandeln` | nach Beschreibung |
| `/auftraege/{id}/ergebnis` | PUT | `umwandeln` | **ausserhalb der Beschreibung** (docs/offen.md 20): Datei als Strom oder JSON-Verweis |
| `/auftraege/{id}/wiederholen` | POST | `pflegen` | fehlgeschlagenen oder abgebrochenen Auftrag neu anlegen (Abschnitt Auftraege) |
| `/auftraege/stapel` | POST | `pflegen` | ein Auftrag je Titel einer Liste oder Staffel (Abschnitt Auftraege) |
| `/auftraege/einreihen` | POST | `pflegen` | alle DVD-Titel einreihen, `?probe=1` zaehlt nur; `vorschaubilder` (Abschnitt Auftraege) |
| `/auftraege/uebersicht` | GET, HEAD | `lesen` | Warteschlange: Zahlen, naechster Start, Geschwindigkeit, Ende, Platz, `laeuft_seit`, `naechster_fertig`, `umwandler` |
| `/einstellungen` | GET, HEAD / PATCH | `verwalten` | Umwandlung (Nachtfenster, Reihenfolge, gleichzeitig, je Tag), Sicherung (Uhrzeit, Ordner, Staende), Untertitel nachts und `standbild_freigabe` zur Laufzeit |
| `/standbilder` | GET, HEAD | `verwalten` | Standbilder zur Freigabe, `?freigabe=alle` auch freigegebene; MCP `standbilder_offen` (Server-Sitzung 73, Abschnitt "Freigabe der Standbilder") |
| `/standbilder/{id}/bild` | GET, HEAD | `verwalten` | das Standbild auch vor der Freigabe (JPEG, ETag) |
| `/standbilder/{id}/freigeben` | POST | `verwalten` | als Hintergrund zeigen; MCP `standbild_freigeben` |
| `/standbilder/{id}/verwerfen` | POST | `verwalten` | loeschen, Stelle merken, neuer Auftrag an anderer Stelle; MCP `standbild_verwerfen` |
| `/pruefen` | GET, HEAD | `lesen` | nach Beschreibung (`status`, `limit`, `nach`); `kandidaten` aus dem Abgleich, Vertrauen im `grund`; `titel=` (mehrfach) grenzt auf diese Titel ein; `gleiche_filme`: Filme mit gleicher ID und anderem Dateinamen (docs/offen.md 36) |
| `/pruefen/gleiche-filme` | POST | `pflegen` | `zusammenlegen` (sofort, `409 nicht_vertraeglich` bei Widerspruch) oder `getrennt` (je Paar, haelt auch gegen das Einlesen) |
| `/ich` | GET, HEAD / PATCH | jedes Token / `steuern` | Name, Rechte, `geraet_id`, `gueltig_bis` und `profil_id` des eigenen Tokens (Schema `Ich`); PATCH wechselt das Profil |
| `/ich/erneuern` | POST | jedes Token | neues Token mit denselben Rechten, das alte gilt noch 10 Minuten und erneuert nicht noch einmal (409 `token_erneuert`) |
| `/export` | GET | `verwalten` | Katalogzustand (Format 4) fuer Sicherung und Umzug; `?quelle=`, `?tokens=true` (docs/betrieb.md 10) |
| `/profile` | GET, HEAD / POST | `lesen` / `pflegen` | Profile mit Altersfreigabe und PIN (Abschnitt Profile) |
| `/profile/{id}` | GET, HEAD / PATCH, DELETE | `lesen` / `pflegen` | ein Profil lesen, aendern, loeschen |
| `/audit` | GET, HEAD | `verwalten` | Audit-Log, neueste zuerst (`?limit=`, 1 bis 1000; aeltere mit `?nach=` aus `weiter`) |
| `/wiedergabe/aushandeln` | POST | `abspielen` | Nach Beschreibung mit `abbild_inhalt`, `remux`, `regeln`, Glaettung, `zugang` (Abschnitt Aushandeln) |
| `/geraete` | GET, HEAD | `lesen` | nach Beschreibung |
| `/geraete/{id}` | GET, HEAD / PATCH, DELETE | `lesen` / eigenes Geraet oder `verwalten` | nach Beschreibung; DELETE widerruft die Tokens des Geraets |
| `/geraete/{id}/wiedergabe` | POST | `steuern` | nach Beschreibung; ohne `position` der gespeicherte Fortschritt |
| `/geraete/{id}/befehle` | POST | `steuern` | nach Beschreibung |
| `/geraete/{id}/zustand` | PUT | nur das Geraet selbst | nach Beschreibung |
| `/fortschritt` | GET, HEAD | `lesen` | nach Beschreibung (`gesehen`, `limit`, `nach`) |
| `/fortschritt/{titel_id}` | GET, HEAD / PUT, DELETE | `lesen` / `abspielen` | nach Beschreibung |
| `/listen/{liste}` | GET, HEAD | `lesen` | nach Beschreibung, nur `merkliste` (`limit`, `nach`, `sprache`) |
| `/listen/{liste}/{titel_id}` | GET, HEAD / PUT, DELETE | `lesen` / `abspielen` | nach Beschreibung |
| `/dateien/{id}/versatz` | GET, HEAD / PUT | `lesen` / `abspielen` | Ton- und Untertitel-Versatz der Fassung, ganze ms bis plus/minus 5000, fehlendes Feld bleibt; Ereignis `versatz.geaendert` (offen.md 53) |

Ausserhalb von `/api/v1`: `/mcp` (Abschnitt MCP) und `/web/` (Abschnitt Browser-Client).

`OPTIONS` auf jeden bekannten Pfad: `204` mit `Allow`; als CORS-Preflight von einem erlaubten
Ursprung zusaetzlich die `Access-Control-*`-Kopfzeilen. Unbekannte Pfade: `404`.

`GET /dateien` (die Dateiliste fuer die Einrichtung) ist mit den Titeln entfallen.

Alle anderen Pfade: `404 nicht_gefunden`; falsche Methode: `405 methode_nicht_erlaubt` mit `Allow`.
Fehler kommen als `application/problem+json` mit `code` (RFC 9457).

### Anmeldung

`Authorization: Bearer mh1_...` auf allem ausser `/server` und `/pairing*`. Ohne oder mit unbekanntem,
widerrufenem oder abgelaufenem Token: `401 nicht_angemeldet` mit `WWW-Authenticate: Bearer`. Token
ohne das noetige Recht: `403 recht_fehlt`. Der Server speichert nur den SHA-256 des Tokens; das
Geheimnis steht genau einmal in der Antwort, die es erzeugt.

### Koppeln

1. Geraet: `POST /pairing` mit `{"geraet_name": "Wohnzimmer", "geraet_art": "tv", "plattform": "tvos"}`
   (`geraet_art`: tv, telefon, tablet, rechner, web, skript). Antwort `201` mit `id`, `gueltig_bis`
   (5 Minuten) und den Fingerabdruecken, nie mit dem Code.
2. Server: schreibt den sechsstelligen Code ins Log (Stufe `notice`):
   `Kopplung pair-…: Geraet "Wohnzimmer" (tv, tvos) meldet sich. Code 025812, gueltig bis …`
3. Mensch tippt den Code am Geraet ein; Geraet: `POST /pairing/{id}/bestaetigen` mit `{"code": "025812"}`.
   Antwort `200` mit `token`, `token_id`, `geraet_id`, `rechte` (`lesen`, `abspielen`, `steuern`;
   bei der Erstkopplung, solange es noch kein gueltiges Token mit `verwalten` gibt, dazu `verwalten`;
   ein Token nur fuer den Umwandler zaehlt nicht).
   Falscher Code: `400 code_falsch`; nach 5 Fehlversuchen, nach Ablauf oder ein zweites Mal:
   `410 pairing_abgelaufen`. Mehr als 8 wartende Kopplungen: `429` mit `Retry-After`. Je Adresse warten
   hoechstens 3; eine weitere Anfrage derselben Adresse verwirft deren aelteste (`status: verworfen`), damit ein
   einzelnes Geraet nicht alle Plaetze belegt (Server-Sitzung 51).

`"pairingOffen": false` in der Konfiguration schaltet `POST /pairing` ab (`403`).

### Tokens am Rechner

Fuer ein Token mit `verwalten` ohne Browser (sonst Abschnitt Einrichtung) und fuer Skripte:

    cinevia-server token anlegen --name "Claude Code" --rechte lesen,steuern,pflegen [--gueltig-bis 2027-01-01T00:00:00Z]
    cinevia-server token liste
    cinevia-server token widerrufen tok-3

Der Befehl schreibt direkt in `zugang.sqlite` (gleiches `--daten` wie der Server), auch waehrend der
Server laeuft.

### Einrichtung

Fuer Kunden ohne Kommandozeile (Server-Sitzung 31): ein frisch installierter Server startet ohne Quelle
und ohne Token und meldet im Log die Adresse `https://<rechner>.local:<port>/web/`. Solange es kein
gueltiges Token mit `verwalten` gibt, steht in `/server` und `/gesundheit` `einrichtung: offen`
(ein Token nur fuer den Umwandler, wie es `installieren.sh` anlegt, zaehlt nicht).

1. `POST /einrichtung` mit `{"name": "Browser"}` legt das erste Token an, ohne Anmeldung, aber nur aus
   dem eigenen Netz: Loopback, 10/8, 172.16/12, 192.168/16, 169.254/16, `fc00::/7`, `fe80::/10`, auch als
   IPv4 in IPv6. Steht der Server hinter einem Proxy, muessen auch die Adressen in `X-Forwarded-For`
   und `Forwarded` lokal sein. Sonst `403 nur_lokales_netz` (Audit `einrichtung_abgelehnt`); ist schon
   eingerichtet: `409 schon_eingerichtet`. Fehlversuche zaehlen wie beim Anmelden (`429`).
2. `GET /einrichtung/laufwerke` nennt die eingehaengten Platten und Netzlaufwerke (ohne System,
   `/boot`, Pseudo-Dateisysteme) mit Groesse, freiem Platz und Ordnern, in denen Videos liegen (bis
   Tiefe 3, hoechstens 20000 Eintraege je Laufwerk; ein `VIDEO_TS`- oder `BDMV`-Ordner zaehlt als ein
   Video). `einrichtungSuchorte` in der Konfiguration nennt weitere Ordner, die so gezeigt werden.
3. `POST /quellen` legt die gewaehlten Ordner als Quellen an und liest sie sofort ein. Gespeichert wird
   in `<daten>/quellen.json`, weil `/etc/cinevia` unter systemd schreibgeschuetzt ist; Quellen aus der
   Konfiguration bleiben daneben bestehen und lassen sich ueber die API nicht entfernen.
4. Geraete koppeln sich wie sonst; `GET /pairing` zeigt dem Browser den Code.

`cinevia-server token anlegen` bleibt der Weg fuer Skripte und fuer einen Server ohne Browser.

### Selbstschutz

Fuer den Dauerbetrieb ohne Aufsicht (Server-Sitzung 31):

- **Platz:** Jede Minute prueft der Server den Datenordner und den Ordner der Sicherungen (fehlt er, den
  naechsten vorhandenen darueber). Sind weniger als `platzMindestensMb` frei (Standard 1024), liest er nicht
  ein (der Katalog schriebe), laesst die taegliche Sicherung ausfallen (Audit `sicherung` "ausgefallen") und
  sagt es einmal im Log (`error`), beim Wechsel zurueck `notice`; beides auch im Audit (`platz_knapp`,
  `platz_wieder_da`). Abspielen geht weiter. Ein Ergebnis des Umwandlers, nach dem auf der Platte der Quelle
  weniger als die Grenze bliebe, lehnt `PUT /auftraege/{id}/ergebnis` vor dem Schreiben mit `507`
  (`detail_code` `platz_knapp`) ab; der Umwandler versucht es nach der Frist neu.
- **Logs:** Unter systemd schreibt der Server nach journald (dreht selbst, `journalctl --vacuum-size`);
  das Audit-Log bleibt in Grenzen (`auditTage` 90, `auditMegabyte` 50; nur angehaengt, der aelteste Abschnitt
  faellt weg, docs/betrieb.md "Was der Pi schreibt"), Bilduntertitel liegen hoechstens 512 MB in der Ablage,
  Sicherungen hoechstens `sicherungBehalten` Staende. Der Umwandler dreht sein Log selbst (`--log`, `--log-groesse`).
- **Watchdog:** Mit `NOTIFY_SOCKET` meldet der Server `READY=1`, sobald er lauscht, und mit `WATCHDOG_USEC`
  alle `WatchdogSec/3` ein `WATCHDOG=1`, aber nur, wenn alle Event-Loops und die Sperre der Datenbank
  innerhalb dieses Takts antworten. Haengt etwas, bleibt das Lebenszeichen aus (Log `critical` mit dem
  Haengenden), und systemd beendet und startet den Dienst neu. Das Drop-in `watchdog.conf` (`Type=notify`,
  `WatchdogSec=60`) schreiben installieren.sh und aktualisieren.sh nur fuer ein Binary, das das kann (sie
  suchen den Text aus `Systemd.bereit`, der auch in `systemctl status` steht; `WATCHDOG=1` selbst ist zu kurz,
  Swift legt Zeichenketten bis 15 Bytes nicht lesbar ins Binary).
- **Absturz:** Solange der Server laeuft, liegt `<daten>/laeuft` (Start und PID). Ein sauberes Ende
  (SIGTERM, SIGINT) entfernt sie. Liegt sie beim Start noch da, schreibt er `neustart_nach_absturz` ins Audit
  und ins Log, und `GET /gesundheit` nennt den Grund eine Stunde lang.
- **`GET /gesundheit`:** `status` `eingeschraenkt` mit `gruende` (`platz_knapp`, `sicherung_platz_knapp`,
  `neustart_nach_absturz`, seit Server-Sitzung 33 `umwandler_ohne_werkzeug`), weiter `200`: der Server laeuft,
  schuetzt sich aber (bzw. ein Umwandler kann nichts umwandeln, unten "Umwandler ohne ffmpeg").

### Stream

`GET /dateien/dat-<n>/stream` liefert die Datei unveraendert mit `Accept-Ranges: bytes`, starkem
ETag und `Last-Modified`; `Range` mit einem Bereich (`a-b`, `a-`, `-n`) ergibt `206`, ausserhalb der
Datei `416 bereich_unerfuellbar`. Mehrere Bereiche: der erste (docs/offen.md 7). `If-Range` mit
ETag oder Datum. Fehlt der Ordner der Quelle (Mount weg): `503 quelle_nicht_erreichbar` mit
`Retry-After`; Datei da, aber nicht lesbar: `500 datei_nicht_lesbar`. Je Stream haelt der Server
hoechstens 4 MiB (docs/spike-6-pi.md, Speicher).

**Dateien in Bewegung** (Server-Sitzung 41, `Katalog+Bewegung.swift`): Wird eine Datei waehrend der Wiedergabe
umbenannt, verschoben oder geloescht, liest eine laufende Antwort (Range-Stream, HLS-Segment) ueber den
geoeffneten Deskriptor zu Ende; wird sie kuerzer (eine Kopie ueberschreibt sie), bricht der Server die Verbindung
ab (Log "Auslieferung ... abgebrochen: Datei ist waehrend der Auslieferung kuerzer geworden"), der Client haengt
nicht. Die naechste Anfrage findet die Datei nicht an ihrem Pfad. Solange der Beobachter fuer ihre Quelle eine
Aenderung kennt, deren Einlesen noch aussteht (er sieht dazu den Ordner der Datei selbst nach), oder ein Einlesen
laeuft, antworten Stream, HLS, `/kapitel`, `/untertitel`, `/inhalt/` und `/titelstrom` mit **`503
datei_in_bewegung`** und `Retry-After` (Sekunden bis zum Ende der Ruhezeit plus 2; waehrend eines Einlesens 10),
Meldung mit `datei_id` und `sekunden`. Danach gilt dieselbe Kennung am neuen Pfad (Umzug, Katalog), oder es kommt
`404` (`datei_fehlt` mit Sidecar, sonst unbekannt). Ohne Beobachter (Netzlaufwerk, `einlesenNachRuheSekunden` 0)
bleibt es bei `404 datei_fehlt`, weil kein Einlesen absehbar ist. Pruefsummen (`pruefsummen: true`): wird die
Datei waehrend des Lesens umbenannt oder geloescht, gilt die Summe (dieselbe Datei, Groesse und Zeit gleich) und
zieht mit dem Umzug mit; die Sidecar schreibt dann der Umzug am neuen Ort. Liegt am alten Pfad eine andere Datei
oder ist sie kuerzer, gilt sie nicht. Umwandler-Auftraege fuer eine Datei, die fehlt, nicht an ihrem Pfad liegt
oder deren Quelle nicht erreichbar ist, vergibt der Server nicht; sie warten mit `wartet_auf_datei` und beginnen,
sobald die Datei wieder da ist (Auftraege und Umwandler). Tests `BewegungTests`, Pruefpunkt S73.

### Abbild-Inhalt

`GET /dateien/{id}/inhalt/{innerer_pfad}` liest das Dateisystem eines `.iso`/`.img` (UDF 2.50,
ISO 9660) und liefert die innere Datei wie `/stream`: `Range`, `206`/`416`, ETag (mit der Lage der
Datei im Abbild), `Content-Type` nach Endung (`.m2ts` `video/mp2t`, `.vob` `video/mpeg`, sonst
`application/octet-stream`). Gelesen wird ueber die Abschnitte der Datei im Abbild (pread auf das
Abbild, Luecken als Nullen), mit demselben Rueckstau wie `/stream`. Namen ohne Beachtung von Gross-
und Kleinschreibung, wenn es keinen exakten Treffer gibt.

- **Pfadform:** der innere Pfad als ein Stueck mit `%2F` (`BDMV%2FSTREAM%2F00800.m2ts`, wie in der
  Beschreibung) oder als mehrere Stuecke (`BDMV/STREAM/00800.m2ts`); beides gleich.
- **Ordnerliste** (`AbbildOrdner` in der Beschreibung, docs/offen.md 33): endet der innere Pfad auf `/`
  oder ist er leer (`/inhalt/`), kommt JSON
  `{"pfad":"BDMV/","eintraege":[{"name":"STREAM","verzeichnis":true},{"name":"index.bdmv","verzeichnis":false,"groesse":280}]}`.
  Ein Ordner ohne `/` am Ende liefert dieselbe Liste.
- Keine Abbilddatei: `404`. Die letzten 8 geoeffneten Abbilder bleiben mit ihrem Dateisystem im
  Speicher (Pfad, Groesse, Aenderungszeit).
- Ordner mit `BDMV`/`VIDEO_TS` als Datei im Katalog gibt es nicht; dafuer gibt es den Weg nicht.

### Kapitel und Untertitel

`GET /dateien/{id}/kapitel` liefert `{"eintraege":[{"nummer":1,"start":0,"titel":"..."}]}`:
- Matroska: die sichtbaren Kapitel des ersten Editionseintrags.
- Blu-ray: die Eintrittsmarken der Playlist (`?playlist=800`, sonst die der Fassung, sonst die
  Hauptplaylist; unbekannte Playlist `404`).
- DVD: je Kapitel des Titels (`?playlist=<Titelnummer>`, sonst der der Fassung, sonst der Hauptfilm)
  der Beginn aus PTT_SRPT, Programmkarte und Zellzeiten der IFO, ohne Namen.
- MP4/MOV: die Kapitelspur (`chap`-Verweis, Name je Probe), ohne sie Nero `chpl`.

`GET /dateien/{id}/untertitel` gibt `technik.untertitel` mit `angeboten`: bei MKV fuer SRT, ASS/SSA
und WebVTT `["webvtt"]`, fuer PGS und VobSub `["bilder", "roh"]`; bei Blu-ray-Abbildern (`.iso`/`.img`)
und M2TS fuer PGS, bei DVD-Abbildern und MPEG-PS (`.vob`, `.mpg`) fuer VobSub ebenfalls
`["bilder", "roh"]` (Server-Sitzung 27); sonst `[]`.

**Untertiteldateien als Spuren** (Server-Sitzung 40, fuer Clients ohne HLS, etwa die Direktwiedergabe einer MP4
mit `Film (2001).de.srt` daneben): nach den Spuren der Technik folgen die Untertiteldateien neben der Fassung
(dieselben wie im HLS, Abschnitt HLS) mit Nummern ab **10001** in der Reihenfolge der Dateinamen, also Spur 10001
gleich `s1.m3u8`. Die Nummern liegen ausserhalb der Technik (Matroska-Spuren, PIDs bis 8191, VobSub-Unterstroeme)
und gelten, solange sich die Dateien im Ordner nicht aendern. Je Datei `format` (`srt`, `ass`, `webvtt`), `sprache`
(ISO 639-2/B, fehlt ohne Sprache im Namen), `erzwungen`, `sdh`, `standard: false`, `angeboten: ["webvtt", "roh"]`
und `datei` (der Dateiname; fehlt bei Spuren im Container); dazu `erkannt: true` (seit Server-Sitzung 64), wenn der
Umwandler die Datei aus einer Bildspur erkannt hat (`.ocr.vtt`, auch nachts von selbst), damit ein Client den Entwurf
kennzeichnen kann, ohne den Namen zu lesen. Der Server sieht beim Abruf in den Ordner, nichts davon
steht im Katalog; `technik.untertitel` in `GET /dateien/{id}` und `/titel/{id}` bleibt die Technik. MCP:
`titel_pruefen` nennt die Dateien in der Technik jeder erreichbaren Fassung wie diese Liste.

`GET /dateien/{id}/untertitel/{spur}` (Spurnummer wie in `technik.untertitel`, Untertiteldateien ab 10001):
- Untertiteldatei: ohne Angabe WebVTT (Kodierung und ASS wie im HLS), mit `format=roh` das Original nach UTF-8
  umkodiert (SRT `application/x-subrip`, ASS/SSA `text/x-ssa`, WebVTT `text/vtt`, jeweils `charset=utf-8`, Name
  `dat-<n>-spur<nummer>.<endung>`); `bilder` gibt `406`, eine Nummer ohne Datei `404 untertitelspur_unbekannt`.
- `format` (`webvtt`, `roh`, `bilder`) oder `Accept: text/vtt` bzw. `application/json`, sonst das erste
  Angebotene. Nicht angeboten: `406 format_nicht_verfuegbar` mit der Liste im `detail`.
- **Bilder** (VobSub, Server-Sitzung 26; `application/json`, `UntertitelBilder`): `aufloesung` aus
  `size:` der Spur (ohne 720x576), je SPU-Paket mit Bild ein Eintrag; `nummer` ist der Index des
  Pakets in der Spur (Luecken bei Paketen ohne Bild), `start`/`ende` in Sekunden ab Dateibeginn aus
  den Befehlen Start und Stopp (ohne Stopp das Blockende), `x`/`y`/`breite`/`hoehe` aus der Lage,
  `erzwungen` nur, wenn das Paket es sagt. `GET .../bilder/{nummer}` liefert das PNG (Palettenbild
  mit vier Farben aus der 16er-Palette in `palette:` und der Deckkraft des Pakets, `tRNS`); der
  Server dekodiert die Lauflaengen selbst und schreibt PNG und Deflate selbst (kein zlib, kein
  ffmpeg). Zwischenspeicher: die Spur wie bei `roh` (8 Spuren), fertige PNGs bis 4 MB je Datei,
  Groesse, Aenderungszeit, Spur und Nummer. Unbekannte Nummer: `404 untertitelbild_unbekannt`.
  Mit zlib komprimierte Spuren (mkvmerge legt VobSub so ab) und Kopfabstreifen entpackt der Server
  beim Lesen (ContentEncoding), das gilt auch fuer `roh`.
- **Bilder aus PGS**: je Block ein Display Set; Paletten (YCbCr nach RGB, BT.709 ab 720 Zeilen,
  sonst BT.601) und Objekte gelten bis zum naechsten Epochenbeginn weiter. Ein Satz mit Objekten ist
  ein Eintrag (mehrere Objekte in einem Rechteck, Ausschnitte beachtet, `erzwungen` wenn ein Objekt
  es ist), er endet mit dem naechsten Block. `aufloesung` aus der ersten PCS. Das PNG fuer `nummer`
  liest die Spur bis zu diesem Block.
- **WebVTT** (`text/vtt; charset=utf-8`): SRT mit `<i>`, `<b>`, `<u>`, ohne `<font>`; ASS ohne
  Override-Tags, `\N` als Zeilenumbruch; Zeiten ab Dateibeginn. Ein Text ohne BlockDuration steht
  bis zum naechsten, hoechstens 4 s.
- **PGS roh** (`application/x-pgs`, `<datei>-spur<n>.sup`): je Segment `PG`, PTS (90 kHz), DTS 0,
  dann das Segment, wie es mkvextract und ffmpeg schreiben.
- **VobSub roh** (`application/x-vobsub`, `.sub`): jedes SPU-Paket in 2048-Byte-Packs (MPEG-2 PS,
  private stream 1, Unterstrom 0x20, PTS im ersten). Mit `teil=idx`
  die passende `.idx` (`text/plain`): Kopf aus CodecPrivate (Groesse, Palette), `id`, je Paket
  `timestamp` und `filepos`. ffmpeg liest das Paar wieder ein (Test `UntertitelTests`).
- Gelesen wird ueber die Cues: mkvmerge und ffmpeg legen fuer jeden Untertitelblock einen Cue mit
  `CueRelativePosition` an, dann liest der Server nur diese Bloecke. Ohne solche Cues laeuft er einmal
  ueber alle Cluster und liest dabei nur Kopfzeilen (16-KiB-Bloecke), bei 30 GB am Pi grob die Zeit,
  die das Lesen der Datei dauert. Die letzten 8 Spuren (hoechstens 48 MB) bleiben im Speicher; Bildspuren
  legt der Server nach dem ersten Lesen zusaetzlich in die Ablage auf der Platte (wie aus dem Strom),
  nach dem Leeren oder einem Neustart liest er sie dort statt aus der Datei (Server-Sitzung 29).
  Seit Server-Sitzung 30 auch der allererste Abruf einer Bildspur wie aus dem Strom: das Lesen laeuft
  im Hintergrund in derselben Schlange wie die Durchlaeufe direkt in die Ablage, die Anfrage wartet
  bis 2 s und bekommt sonst `503 untertitel_wird_gelesen` mit `Retry-After`; `prozent` ist die
  hoechste gelesene Stelle der Datei (die Cues fuehren in Dateireihenfolge durch die Cluster).
  Textspuren liest der Server weiter direkt (klein, schnell gelesen).
- **Aus dem Strom** (Blu-ray- und DVD-Abbilder, M2TS, MPEG-PS; Server-Sitzung 27): die Untertitel
  liegen ueber den ganzen Clip verstreut, ein Auszug heisst die Fassung einmal ganz lesen (am Pi bei
  30 GB einige Minuten). Der Server liest dafuer im Hintergrund, je Titel ein Durchlauf, einer nach
  dem anderen, in 1-MiB-Stuecken, und zieht dabei alle Bildspuren der Fassung zugleich aus. Blu-ray:
  die Clips der Playlist der Fassung (sonst der Hauptplaylist), PGS auf den PIDs
  aus der STN, ein Display Set von PCS bis END. DVD: die Zellen des Titels wie bei `/titelstrom`,
  VobSub aus private stream 1 (Unterstrom 0x20 bis 0x3F), die Palette aus der Programmkette der IFO
  (`palette:` in `roh`/`.idx`), die Groesse aus den Videoattributen.
  - Zeiten wie die Kapitel: Sekunden ab Beginn der Playlist bzw. des Titels. Je PlayItem rechnet der
    Server von IN bis OUT (45 kHz), je DVD-Zelle von der Summe der Zelldauern davor, verankert an
    der ersten NAV-PTS (`vobu_s_ptm`), sonst an der ersten Video-PTS (bei offenem GOP grob 80 ms
    genau). Was vor IN beginnt, faellt weg; nach OUT bleibt nur ein Leeren, es endet am Abschnittsende.
    Ein PGS-Satz endet mit dem naechsten, ein VobSub-Paket mit seinem Stopp-Befehl, ohne ihn nach 4 s.
  - Waehrend des ersten Durchlaufs wartet die Anfrage bis 2 s, dann `503 untertitel_wird_gelesen`
    mit `prozent` und `vor` (Durchlaeufe davor) und `Retry-After` (5 s, 30 s wenn andere warten).
    Ein fehlgeschlagener Durchlauf (verschachtelte DVD-Zellen ohne lesbare ILVU-Kette, Lesefehler) gibt
    10 Minuten lang `500` mit dem Grund, danach liest der Server neu.
  - Ablage `<daten>/untertitel/<schluessel>/` (je Fassung und Playlist): `<spur>.daten` (die Saetze
    bzw. Pakete), `<spur>.index` (Zeiten und Lage) und `fertig`. Hoechstens 512 MB, die am laengsten
    nicht gelesenen Fassungen gehen zuerst (`fertig` traegt die Lesezeit). Nach einem Neustart steht
    die Ablage weiter; aendern sich Groesse oder Aenderungszeit der Datei, liest der Server neu.
  - Antworten wie bei MKV (`bilder`, PNG, `roh`, `.idx`). Im Speicher hoechstens 8 Spuren und
    48 MB (bis Sitzung 28 96 MB), nach 5 Minuten ohne Abruf leer (Abschnitt Betrieb unter Last).
- **Grenzen der Leser** (Server-Sitzung 28, Sicherheitsdurchsicht; alles liest fremde Bytes aus
  Dateien der Quellen). Darueber schlaegt der Abruf mit `500 datei_nicht_lesbar` fehl (Grund im Log)
  oder der Teil faellt weg; nichts waechst mit der Dateigroesse:
  - Spur: hoechstens 96 MB entpackt und 500000 Bloecke (MKV, auch ueber Cues, die auf dieselben Stellen
    zeigen); aus dem Strom ebenso je Spur 96 MB, je Durchlauf 250000 Funde und hoechstens so viel wie die
    Ablage (512 MB) auf der Platte. Antworten `roh` und WebVTT hoechstens 192 MB.
  - zlib (ContentEncoding): je Block hoechstens 1 MB entpackt, sonst bleibt der Block leer; ein
    abgestreifter Kopf ueber 256 Bytes gilt als unbekannte Kodierung. Vor dem Cluster-Timestamp
    hoechstens vier CRC-32/Void.
  - Bild: je Seite 4096, PGS zusammen 2^23 Bildpunkte (UHD passt), VobSub 2^21 (1920x1080); groessere Objekte und
    Anzeigen fallen weg. SPU: hoechstens 16 Befehlsfolgen je Paket. PGS: Fortsetzungen eines Objekts nur
    im selben Display Set. Der PNG-Kodierer haelt fest 512 KB fuer die Suche, unabhaengig vom Bild.
  - Zerleger: ein PES ohne Laengenangabe hoechstens 1 MB, ein Display Set ohne END hoechstens 8 MB, eine
    SPU unter 4 Bytes wird nicht gesammelt. Je Durchlauf haelt der Zerleger damit wenige MB.
  - 64-Bit-Zahlen aus der Datei laufen nie ueber (Funde des langen Fuzz-Laufs, vorher Absturz des Servers):
    CueRelativePosition hinter dem Dateiende verwirft den Weg ueber die Cues, ein ContentEncodingType
    ueber 2^32 gilt als unbekannte Kodierung, TimestampScale liegt zwischen 1 ns und 1000 s je Tick.
  - Fuzz-Ziele: `FilmhortKern` `FuzzTests` (Matroska mit ContentEncoding und Cues) und
    `FuzzLeserTests` im Server (SPU, PGS, Inflate, PS/TS-Zerleger, Ablage-Index, MKV-Untertitel);
    kurz in jedem Testlauf, lang (20000 Faelle, drei Keime) im CI-Job `fuzz:lang`.
- MP4/MOV liefern noch nichts (`angeboten: []`; `tx3g` und Bildspuren in MP4 sind in `docs/offen.md`
  vermerkt). `VIDEO_TS`- und `BDMV`-Ordner sind keine Katalogdateien; die Untertitel gibt es dort
  ueber das Abbild.

### HLS

`GET /dateien/{id}/hls/master.m3u8` packt eine MKV, TS oder M2TS als fMP4-HLS um, ohne Umkodieren. Erweiterung
`hls_remux` in `/server`; das Aushandeln bietet es als `art: remux`, wenn nur der Container nicht passt.

- **Was geht:** MKV mit H.264 oder HEVC und mindestens einer Tonspur in AAC, AC-3 oder E-AC-3.
  Andere Tonspuren (TrueHD, DTS, FLAC, ...) fehlen, Bilduntertitel (PGS, VobSub) auch. Scheitert
  das Remux nur am Ton, schlaegt das Aushandeln `ton_umwandeln` vor (offen.md 49). Dolby Vision geht nicht mit: HEVC wird als `hvc1` ohne RPU-Signal geliefert, die HDR10-Basis
  bleibt; reines DV 5 lehnt der Server ab. Sonst `501 nicht_unterstuetzt`.
- **TS und M2TS:** Spuren aus der PMT (Spurnummer = PID), avcC/hvcC aus allen Parametersaetzen im
  gelesenen Anfang. Bei H.264 bleiben SPS und PPS auch in den Proben (wie `ffmpeg -c copy`), weil
  Blu-rays PPS 0 oft neu definieren; bei HEVC nur, wenn sich eine ID im Anfang widerspricht. TrueHD
  auf Blu-ray (stream_type 0x83) kommt als sein AC-3-Kern: die PES-Pakete mit `stream_id_extension`
  0x76 auf derselben PID; die Spur heisst im HLS `ac-3`, im Aushandeln `ueber_kern`. E-AC-3 auf
  Blu-ray (0x84) beginnt mit einem AC-3-Kern (0x71) und einem abhaengigen E-AC-3-Teilstrom (0x72);
  auch dort liefert das Remux den Kern (offen.md 51). Ohne Schluesselbild-Index liest der Server Dateien bis 256 MiB einmal ganz (Grenzen auf
  Schluesselbildern ab 6 s, Dauern genau); groessere teilt er nach Bytes in gleich lange Stuecke
  (Laenge mindestens 6 s und das 2,5-fache der laengsten GOP am Anfang) und sucht das
  Schluesselbild an einer Grenze erst beim Abruf. `EXTINF` ist dann geschaetzt (Abweichung bis zu
  einer GOP), die Zeitstempel in den Segmenten stimmen.
- **Blu-ray in `.iso`/`.img`:** die Fassung nennt ihre Playlist; der Server legt die Clips der
  PlayItems hintereinander und nimmt die EP-Map der CLPI als Index (Einstiege der Videospur mit
  Lage und Zeit, Grenzen ab 6 s). `EXTINF` stimmt damit bis auf Bruchteile eines Bildes, auch an
  Clipgrenzen. Jedes PlayItem beginnt bei der Summe der Laengen davor; Ton gilt je PlayItem von IN
  bis OUT (ein Rahmen, der vor IN beginnt, faellt weg). Winkel: der erste (der Clip des PlayItems),
  mit `?winkel=2` der Clip des zweiten; der Parameter steht dann in jeder URI.
  Nicht: Clips ohne EP-Map, VC-1 und MPEG-2. DVDs (MPEG-2) packt er nicht um, dafuer gibt es den Titelstrom.
  `?playlist=800` waehlt eine andere Playlist desselben Abbilds und steht dann in jeder URI der
  Playlists; unbekannt `404`, keine Zahl `400`.
- **UHD-Abbilder und `hls_abbild`** (Server-Sitzung 75, Auftrag 69, Weg 2): derselbe Weg traegt UHD-BDs, damit ein
  Geraet, dessen eigene Engine den Strom aus dem Abbild nicht schnell genug zerlegt (Apple TV 4K 2017, A10X), ueber
  AVPlayer abspielt und nur dekodiert. Video unveraendert: HEVC Main10 als `hvc1` (CODECS aus dem hvcC, etwa
  `hvc1.2.4.H153.90`), HDR10 und HDR10+ mit `VIDEO-RANGE=PQ`, HLG mit `HLG`; Dolby Vision Profil 7 (zwei Ebenen) nur mit
  der HDR10-Basisebene (die Erweiterungsebene liegt auf eigener PID und bleibt draussen), das Aushandeln meldet das als
  `hdr_rueckfall` `dv7` als `hdr10`, auch wenn der Client DV kann; `dvh1` fuer Profil 8 gibt es nicht (UHD-BDs tragen
  Profil 7, und ohne `dvcC`/`dvvC` und RPU-Pruefung waere die Angabe nicht sauber). Ton wie bei Blu-ray: AC-3 und AAC
  unveraendert, E-AC-3 unveraendert (`ec-3`, auch Atmos im E-AC-3) ausser mit AC-3-Kern (dann der Kern, offen.md 51),
  TrueHD als AC-3-Kern; DTS, DTS-HD und LPCM nicht. Sprachen ohne passende Spur fehlen und stehen im Aushandeln als
  `ton_fehlt_hls` (`sprache`, `codecs`); Umrechnen ist ein eigener Schritt (docs/offen.md Liste 76). Bilduntertitel
  (PGS) wie bei M2TS: nicht im HLS, im Aushandeln `untertitel_nicht_im_remux`, Bilder ueber `/untertitel/{spur}`
  (dieselbe Zeitachse wie das HLS: Sekunden ab Beginn der Playlist). Kapitel ueber `/kapitel` (ebenso). Suchen: die
  Segmente beginnen auf Einstiegen der EP-Map, je PlayItem neu, die Zeit laeuft ueber die Clipgrenzen weiter.
  `BANDWIDTH` ist seit Auftrag 69 fuer alle Remuxe die Spitze eines Segments ab 2 s (Bytes von Schluesselbild zu
  Schluesselbild, alles im Container eingeschlossen), `AVERAGE-BANDWIDTH` das Mittel; vorher stand das Mittel der Technik
  mal 1,1 da. Test `HLSUHDAbbildTests` mit `pruefen/werkzeuge/bdmv_uhd.py` (das UHD-Testmedium als M2TS in einer
  UHD-BD-Struktur, nicht im Repo, der Test erzeugt es): 240 von 240 Bildern, ffprobe liest `hevc`, `Main 10`, `hvc1`,
  `smpte2084`, `bt2020`.
- **Messen** (`cinevia-server hls-messen <datei> [--playlist n] [--ab n] [--segmente n] [--ton] [--echtzeit]`): baut
  Segmente wie die Auslieferung (zwei Durchlaeufe, Daten in Stuecken) und nennt je Segment Groesse, Bitrate und
  Bauzeit, am Ende Durchsatz, CPU und hoechsten Speicher; nur lesend. Am Pi 5 (11.12.2026,
  `pruefen/berichte/auftrag-69-hls-messen/`): The Odyssey UHD (74 Mbit/s im Mittel, Spitze 107) und Dune (2021) mit
  5 Tonspuren zusammen im Takt der Wiedergabe 7 % und 5 % eines Kerns, laengstes Segment 0,7 s, keines zu spaet, je
  rund 65 MB; bei Vollgas zusammen 9,5- und 12,6-fache Echtzeit. Index kalt 0,3 bis 0,4 s.
- **Aufbau (demuxed):** `master.m3u8` nennt `v.m3u8` (Video) und je Tonspur eine Wiedergabe
  `a<spur>.m3u8` (Spurnummer wie in `technik.audio`), je Ton-Codec eine Gruppe und eine
  `EXT-X-STREAM-INF`. `LANGUAGE` steht als BCP 47 (`ger` wird `de`), `NAME` ist in der Gruppe eindeutig.
- **Vorauswahl:** Das Aushandeln haengt `sprachen=` an die Master-URL; `DEFAULT=YES` traegt je Gruppe
  die erste Spur in der ersten passenden Wunschsprache, sonst die in der MKV als Standard markierte.
- **Untertitel (R4):** Textspuren (SRT, ASS/SSA, WebVTT) als `TYPE=SUBTITLES` in der Gruppe `ut`
  (`DEFAULT=NO`, `AUTOSELECT=YES`, erzwungene mit `FORCED=YES`), jede `EXT-X-STREAM-INF` mit
  `SUBTITLES="ut"`. `u<spur>.m3u8` hat dieselben Segmentgrenzen wie das Video, `u<spur>-<n>.vtt`
  enthaelt jeden Text, der in den Abschnitt hineinreicht (ueber eine Grenze in beiden), mit
  `X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000` und absoluten Zeiten (das fMP4-Video beginnt bei
  MKV-Zeit 0). Die Texte liest der Server einmal je Spur wie `/untertitel/{spur}` (ueber die Cues)
  und haelt sie im Speicher. AVPlayer (macOS 27) zeigt die Spur als waehlbaren Untertitel und die
  Texte zur richtigen Zeit, auch ueber eine Segmentgrenze. Das Aushandeln nennt sie im Remux mit
  `weg: webvtt`; ohne Remux gehen Spuren, die der Client nicht selbst kann, mit `weg: webvtt` ueber
  `/untertitel/{spur}`, wenn er `webvtt` meldet. Untertiteldateien (Spuren ab 10001, seit Server-Sitzung 40)
  stehen im Remux mit `weg: webvtt` (als `s<n>`), ohne Remux mit `weg: webvtt`, wenn der Client `webvtt` meldet,
  sonst mit `weg: datei` (Original ueber `format=roh`), wenn er das Format selbst kann (`srt`, `ass`); dazu
  `datei`, `erzwungen` und `sdh`. Kann er beides nicht, fehlen sie ohne Einschraenkung: eine Datei neben dem Film
  aendert weder `eignung` noch die Reihenfolge der Angebote.
- **Untertiteldateien neben dem Film** (Server-Sitzung 39): `Film (2001).srt`, `.ass`, `.ssa`, `.vtt` im Ordner des
  Films, auch mit Merkmalen zwischen Name und Endung (`Film (2001).de.srt`, `.en.forced.ass`, `.Deutsch.sdh.vtt`;
  Sprache als Code mit zwei oder drei Buchstaben, `de-DE` oder als Name wie `Deutsch`/`English`; `forced`,
  `erzwungen`, `foreign`; `sdh`, `cc`, `hi`, `hoh`). Der Server sieht beim Abruf der Playlists in den Ordner (sie stehen
  nicht im Katalog) und nennt sie nach den Textspuren der MKV als `s<n>.m3u8` in derselben Gruppe `ut`, in der
  Reihenfolge der Dateinamen: `NAME` aus Sprache, Merkmal und "(Datei)", `LANGUAGE` als BCP 47 (fehlt ohne Sprache),
  `DEFAULT=NO`, `AUTOSELECT=YES`, erzwungene mit `FORCED=YES`, SDH mit `CHARACTERISTICS` "transcribes-spoken-dialog,
  describes-music-and-sound". Segmente `s<n>-<k>.vtt` wie bei den MKV-Spuren (dieselben Grenzen wie das Video,
  `X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000`, Zeiten der Datei ab Filmbeginn; bei TS, M2TS und Blu-ray-Abbildern
  beginnt die HLS-Zeit am ersten Bild). Kodierung UTF-8 (mit oder ohne BOM), UTF-16 mit BOM, sonst Windows-1252; ASS
  ohne Override-Tags, `\N` als Zeilenumbruch. Keine Links (sie koennten aus der Quelle zeigen), keine versteckten
  Dateien, hoechstens 32 je Film und 8 MB je Datei; Bilduntertitel als Datei (`.sup`, `.idx`/`.sub`) bleiben draussen.
  Gilt fuer alles, was das Remux kann (MKV, TS, M2TS, Blu-ray-Abbild). Seit Server-Sitzung 40 nennen auch
  `/untertitel` und das Aushandeln die Dateien (Spuren ab 10001, Abschnitt Kapitel und Untertitel).
- **Bilduntertitel (PGS, VobSub) bleiben draussen** (entschieden Server-Sitzung 33, Auftrag 27 Punkt 5):
  HLS traegt Untertitel nur als WebVTT (Text) oder IMSC1 in fMP4; Apple-Geraete spielen IMSC1 nur im
  Text-Profil, das Bild-Profil steht nicht im HLS-RFC und ist in IMSC 1.2 nicht mehr beschrieben, und WebVTT
  kennt keine Bild-Cues. Eine Bildspur im Remux saehe also kein Zielgeraet. Clients legen die Bilder selbst
  ueber das Video: `/untertitel/{spur}?format=bilder` (Zeitplan) und `.../bilder/{nummer}` (PNG,
  Erweiterung `untertitel_bilder`), im Aushandeln `weg: bilder`. Text daraus gaebe es nur per OCR
  (`untertitel_webvtt_ocr`, offen); einbrennen hiesse transkodieren und bleibt ausgeschlossen.
- **Segmente:** Grenzen an den Cues der Videospur (Schluesselbilder), mindestens 6 s. Ein Segment
  liest die Cluster ab seinem Schluesselbild bis hinter das naechste. Video in 90 kHz, Dekodierzeiten
  aus den sortierten Darstellungszeiten, `trun` v1 mit Versatz. Ton in der Abtastrate, `dac3`/`dec3`
  aus dem ersten Rahmen, AAC mit `esds` aus CodecPrivate.
- **Index:** Cues und Codec-Angaben haelt der Server fuer die letzten 8 Dateien im Speicher (Pfad,
  Groesse, Aenderungszeit). Ohne Cues: `501` mit Hinweis auf mkvmerge.
- **Zugang:** Kommt die Anfrage mit `?zugang=`, tragen alle URIs in den Playlists ihn weiter.

Gemessen (VM, lokale Platte, Dune (2021) 35,9 GB, 1080p H.264, 3 AC-3-Spuren): Index beim ersten
`master.m3u8` 0,38 s, 1464 Segmente. Videosegment in der Mitte 19,4 MB in 70 ms, Tonsegment
353 kB in 52 ms. AVPlayer (macOS 27): spielbar, Dauer 9326,6 s, drei Tonspuren waehlbar. Sprung auf
1:00:00 steht nach unter 1 s, danach laeuft die Zeit gleichmaessig. Testfilm mit B-Bildern: ffmpeg
dekodiert alle 480 Bilder und 625/625/939 Tonrahmen fehlerfrei; `dac3`/`dec3` gleichen denen von ffmpeg.

### HLS-Start unter Last

Server-Sitzung 46 (Auftrag 40 Punkt 2). In Lauf 42 (GitLab auf derselben Platte, iowait 62 %) brauchte das zweite
Tonsegment von dat-277 am Anfang 11,35 s, in Lauf 43 (iowait 58 %) das erste Tonsegment von dat-1025 3,83 s; mitten im
Lauf bleiben die Segmente unter 2 s. Ursache (lesend aus Code und Berichten):

- **Fenster fuer Fenster:** ein Segment liest seinen Bereich in Fenstern von 1 MiB, eines nach dem anderen (`pread`,
  blockierend). Unter fremder Last wartet jedes Fenster einzeln in der Warteschlange der Platte (mq-deadline, GitLab
  davor); ein Segment von 20 MB sind 20 solche Wartezeiten, das Video im zweiten Durchlauf noch einmal (meist aus dem
  Seitencache).
- **Ton aus TS und Blu-ray liest den ganzen Bereich:** ein Tonsegment von 0,4 MB braucht den Bereich des Videos plus 4 MiB
  davor und danach (`ueberlapp`). Nach dem Video liegt der meist im Seitencache, die 4 MiB dahinter nicht; am Anfang
  fragt der Player Video und Ton gleichzeitig.
- **Nicht die Ursache:** die Lesebremse (sie bremst nie die Auslieferung, und in Lauf 42 lief kein Einlesen), die
  Reihenfolge Video/Ton (der Player waehlt sie), die Hintergrund-Threads (leer). Der Index kalt kostet 2,0 bis 2,3 s
  (bleibt seit Sitzung 45 ueber den Leerlauf, Lauf 43: nach 373 s Leerlauf 17 ms).

**Anlauf je Stream** (`HLS/HLS+Anlauf.swift`): ein Stream ist Datei, Playlist, Winkel und Zuschauer (Token und
Gegenstelle, seit Sitzung 49: zwei Geraete auf derselben Datei sprangen sonst bei jeder Anfrage). Sein Anlauf beginnt mit der
ersten Anfrage nach 20 s ohne Anfrage, mit einem Sprung (Segmentnummer zurueck oder mehr als zwei vor) oder, wenn bisher
nur Master oder Playlists abgerufen wurden und 10 s vergangen sind, mit der naechsten Anfrage (seit Sitzung 48: in Lauf 45
erbte der Player den Anlauf eines Master-Abrufs von S71, gemessen 18,4 s, und bekam keinen Vorrang) und endet,
sobald je **drei Video- und drei Tonsegmente** geliefert sind, spaetestens nach **10 s**. Das sind bei 6 s je Segment
der Vorrat fuer den Start und etwas mehr. Im Anlauf:

| | was | warum |
|---|---|---|
| Vorlesen | jedes Segment fordert vor dem ersten Durchlauf seinen ganzen Bereich an (bei TS mit dem Rand des Tons), im Anlauf auch den des naechsten Segments (`Vorlesbar`: Linux `posix_fadvise` WILLNEED, macOS `F_RDADVISE`) | die Platte bekommt alles auf einmal und liest am Stueck, statt fuer jedes Fenster neu anzustehen; das naechste Segment liegt im Seitencache, wenn der Player es holt |
| Hintergrund ruht | Technik, Kopfsummen und Pruefsummen warten ganz (in Schritten von 0,25 s, hoechstens 10 s), statt mit 2 oder 8 MiB/s weiterzulesen | jeder Zugriff des Hintergrunds ist eine Kopfbewegung mehr vor den ersten Segmenten |
| Vorrang vor laufenden Streams | Segmente anderer Streams, die nicht im Anlauf sind, warten vor dem Lesen, bis der Anlauf vorbei ist, hoechstens **2 s** | ein laufender Player hat Vorrat, der anlaufende keinen |

Den eigenen Bereich fordert jedes Segment an, nicht nur im Anlauf: es kostet nichts (der Bereich wird ohnehin gelesen)
und hilft unter fremder Last jedem Segment. Die Auslieferung war nie gebremst; "ohne Lesebremse" heisst hier, dass im
Anlauf auch die 2 MiB/s des Hintergrunds wegfallen. Nach dem Anlauf gilt die Lesebremse wie vorher (der Stream zaehlt
als Stream). Range-Streams (`/stream`) haben schon `POSIX_FADV_SEQUENTIAL` und den Vorrat des Clients; sie bleiben, wie
sie sind. Das Untertitel- und Kapitel-Lesen gehoert nicht zum Anlauf.

Zu sehen in `GET /metrics`: `filmhort_hls_anlauf_total` (begonnen), `filmhort_hls_anlauf_gemessen_total`,
`filmhort_hls_anlauf_ms` (letzter, bis zum ersten gelieferten Video- **und** Tonsegment, Index eingeschlossen),
`filmhort_hls_anlauf_ms_summe`, `filmhort_hls_anlauf_ms_hoechstens`, `filmhort_hls_anlauf_langsam_total` (ueber 2 s),
`filmhort_hls_anlauf_laufend`, `filmhort_hls_vorrang_gewartet_sekunden_total` und
`filmhort_hintergrund_gewartet_anlauf_sekunden_total` (Teil von `filmhort_hintergrund_gewartet_sekunden_total`). Im
Log je langsamem Anlauf "HLS-Anlauf dat-1025 langsam: 3,8 s bis zum ersten Video- und Tonsegment (laengste Antwort
a2-0.m4s mit 3,8 s)". Tests: `HLSAnlaufTests` (Beginn und Ende, Pause und Sprung, Messung, Vorrang hoechstens 2 s und
bis zum Ende des Anlaufs, Ruhe im Hintergrund, kuenstlich langsame Platte: der Bereich wird vor dem ersten Fenster
angefordert, im Anlauf auch der naechste, der Inhalt bleibt gleich; Abbild gibt den Hinweis je Abschnitt weiter).
Am Pi gemessen in Lauf 44 (47 ms) und 45 (27 ms, dazu der geerbte Anlauf oben), beide ohne fremde Last; unter
GitLab-Last noch nicht.

## Betrieb unter Last

Lasttest der Server-Sitzung 23 (Auftrag 17 Punkt 3) gegen den Release-Bau auf dem Mac (8 Kerne, TLS,
Loopback, Dateien im Seitencache) mit `pruefen/werkzeuge/lasttest.py`:
drei Abrufe gleichzeitig, dazu alle 0,5 s `GET /titel?limit=100` und `GET /server`, RSS jede Sekunde.

- Range-Stream 1: Blade Runner 2049, Blu-ray-MKV (H.264, DTS), 36,6 GB, je Anfrage 64 MiB ab 1 GiB.
- Range-Stream 2: Gattaca als umgewandelte DVD-Fassung (`video_umwandeln`, H.264 und AC-3, 1,77 GB),
  ebenso, am Dateiende wieder von vorn.
- HLS: The Loved Ones, Blu-ray-Abbild (21,5 GB, Remux aus M2TS mit EP-Map), Master, Medienplaylist,
  dann alle 805 Videosegmente nacheinander (je 15 bis 25 MB).

| Lauf | Range 1 | Range 2 | HLS | `GET /titel` Median / p95 / max | Einlesen von 20 neuen MKV |
|---|---|---|---|---|---|
| ohne Abrufe | - | - | - | 2,1 / 3,9 / 11,5 ms | 2 s |
| drei Abrufe, 60 s | 1097 MB/s | 1181 MB/s | 316 MB/s (16 Segmente/s) | 2,5 / 8,5 / 12,0 ms | - |
| drei Abrufe, 110 s, Einlesen nach 60 s | 1326 MB/s | 1421 MB/s | 305 MB/s | 2,4 / 5,1 / 29,0 ms | 9 s, "gedrosselt: 20 Dateien" |
| nur Range, 45 s | 1550 MB/s | 1613 MB/s | - | 2,3 / 4,3 / 11,4 ms | - |

`last` in `GET /server` meldete waehrend aller Laeufe `stream_laeuft: true` (jede Abfrage), `katalog_ms` 0
bis 1. Die Anfragegrenze greift nicht ein: Medien zaehlen nicht, die Katalogabfragen blieben unter 20 je
Sekunde.

**Was das fuer den Pi heisst:** Der Server ist nicht der Engpass. Lokal liefert er je Range-Stream ueber
1 GB/s und ein HLS-Remux rund 300 MB/s; am Pi begrenzen das Netz (Gigabit, 112 MB/s fuer drei Streams
zusammen, offen.md 4) und das RAID (175 MiB/s lesen). Der Katalog antwortet unter Last so schnell wie ohne
(Median 2 bis 3 ms, Ausreisser bis 30 ms, wenn das Einlesen gleichzeitig schreibt).

**Einlesen unter Last:** `stream_laeuft` drosselt nur das Lesen der Technik neuer oder geaenderter
Dateien: nach jeder Datei eine Pause so lang wie das Lesen, mindestens 0,2 s. Das Einlesen kommt also mit
mindestens halber Geschwindigkeit voran und verhungert nicht, auch wenn ohne Pause gestreamt wird: 20
neue MKV in 9 statt 2 s (davon 5 s Technik mit Pausen, der Rest Kopfsummen und Katalog). Fuer 100 neue
DVD-Abbilder am Pi heisst das grob die doppelte Lesezeit, mindestens 20 s mehr. Ordner lesen,
Kopfsummen und Beobachter sind nicht gedrosselt.

**Speicher:** Ein Range-Stream haelt hoechstens 4 MiB Vorauslesen (Abschnitt Stream). Ein HLS-Segment
entsteht seit Server-Sitzung 32 stueckweise (HLS/HLS+Stueckweise.swift, Auftrag 26 Punkt 2). Weil `moof` vorn
die Groesse jeder Probe nennt, liest der Server den Bereich zweimal in Fenstern von 1 MiB: erst nur Zeiten,
Groessen und Flags (daraus `moof`, Kopf von `mdat` und `Content-Length`), dann die Proben, die er in Stuecken
bis 256 KiB ausgibt. Die Auslieferung (HTTP/Segmentlieferung.swift) haelt je Verbindung hoechstens
`vorauslesenMiB` (Vorgabe 4 MiB) nicht im Socket liegender Bytes und wartet sonst auf den Client (Rueckdruck);
dazu kommen Lesefenster und das groesste Bild. Ton bleibt nach dem ersten Durchlauf im Speicher (AC-3 rund
0,5 MB je Segment). Der zweite Durchlauf liest meist aus dem Seitencache des Kernels (zaehlt nicht zum RSS)
und kostet die Umwandlung der Proben ein zweites Mal. Aendert sich die Datei zwischen beiden Durchlaeufen,
bricht der Server die Verbindung ab, statt ein falsches Segment zu senden. Gemessen (Test
`grosseM2TSMitLangsamemClient`, M2TS mit 24 Mbit/s und 10 s GOP, Client mit 12 MB/s): Segment 32,9 MB,
gehalten hoechstens 5,6 MB; vorher das Drei- bis Vierfache des Segments (Blu-ray 60 bis 100 MB je
gleichzeitig laufender Segmentanfrage, am Pi Lauf 28 rund 56 MB mehr RSS fuer ein Segment von dat-277).
Was laufende Segmentanfragen halten, nennt `GET /metrics` als `speicher="hls_segmente"` (Eintraege =
laufende Segmentanfragen). Die Zahlen unten sind vor diesem Umbau gemessen:

- Am Pi (musl, zwanzigster Lauf, protokoll/abgleich.md): RSS vor der Konformitaetspruefung 31 MB,
  danach 201 MB (Hoechststand 256 MB). Fuenf HLS-Segmente von `dat-277` (zusammen 95 MB) hoben ihn auf 394
  MB, dieselben fuenf noch einmal nur auf 410 MB; zwei Minuten spaeter 307 MB, davon 42 MB `LazyFree`
  (`/proc/<pid>/smaps_rollup`), die der Kernel bei Bedarf zurueckholt. Das ist kein Leck: der Speicher
  wird wiederverwendet und schrumpft, aber der Server braucht nach HLS-Abrufen ein paar hundert MB.
- Auf dem Mac misst RSS vor allem den Cache des Allokators: bis 4,4 GB nach 805 Segmenten, `heap` zeigt
  dabei nur 3 MB lebende Objekte, der Rest steht als "Malloc Large (empty)" bzw. "Malloc Small (empty)" in
  `vmmap`. Die Zahlen vom Mac taugen deshalb nicht fuer den Speicher am Pi.

**Zwischenspeicher** (Server-Sitzung 29, Auftrag 23 Punkt 2). Alles, was der Server ueber eine Anfrage
hinaus haelt, mit Grenze; was er jederzeit neu lesen kann, gibt er nach 5 Minuten ohne Abruf frei
(Pruefung jede Minute, `Speicher.leerlaufSekunden`). `GET /metrics` nennt je Zwischenspeicher Eintraege,
geschaetzte Bytes, Grenzen und die Sekunden seit dem letzten Abruf (`filmhort_speicher_zwischenspeicher_*`
mit `speicher=`, docs/betrieb.md):

| `speicher` | haelt | Grenze | nach Leerlauf |
|---|---|---|---|
| `titel` | Titelliste des Katalogs fuer Listen, Suche und Mediensperre | keine (eine Zeile je Titel, gemessen rund 1,6 KB je Titel, 10.000 Titel um 16 MB) | bleibt; faellt bei jeder Aenderung des Katalogs weg und entsteht beim naechsten Abruf neu |
| `untertitel_spuren` | gelesene Untertitelspuren (MKV, aus dem Strom) | 8 Spuren, 48 MB | leer |
| `untertitel_bilder` | fertige PNGs der Bilduntertitel | 4 MB | leer |
| `hls_index` | Index je Datei bzw. Playlist und Winkel (Cues, EP-Map, Codec-Angaben), rund 40 KB je Datei | 8 | bleibt (seit Server-Sitzung 45: der Neubau kostet unter fremder Last Sekunden beim Start, docs/offen.md "Wiedergabestart unter Last") |
| `hls_segmente` | laufende Segmentanfragen: Lesefenster, Ton, Stuecke im Rohr und im Kanal (nichts bleibt nach der Anfrage) | je Verbindung `vorauslesenMiB` plus 1 MiB Fenster und ein Bild | entfaellt |
| `abbilder` | geoeffnete Dateisysteme von Abbildern (Deskriptoren, Verzeichnisse; nicht gezaehlt) | 8 | leer |
| `titelstroeme` | Lage der Teile je Titelstrom (Playlist bzw. Titel, Winkel) | 8 | leer |
| `untertitel_dateien` | gelesene Untertiteldateien neben dem Film fuer das HLS-Remux (SRT, ASS/SSA, WebVTT; je Datei hoechstens 8 MB) | 8 | leer |

Auf der Platte, nicht im Arbeitsspeicher: die Untertitel-Ablage `<daten>/untertitel` (hoechstens 512 MB,
`filmhort_speicher_ablage_bytes{ablage="untertitel"}`) und die Bilder des Abgleichs. Nur waehrend einer
Anfrage: Range-Vorauslesen 4 MiB je Stream, ein HLS-Segment drei- bis viermal (oben), der Export bis
dreimal seine Groesse, Lesepuffer der Leser (MKV 1 MiB, PNG-Kodierer 512 KB), Anfragekoerper 64 KB
(Bilder 2 MB, Hochladen in 8-MB-Bloecken, Web-Dateien bis 16 MB). Ereignisse: die letzten 5000 bzw.
10 Minuten fuer `Last-Event-ID`. Dazu der Seitencache von SQLite (Standard, je Verbindung rund 2 MB).

Ziel am Pi: dauerhaft unter 256 MB RSS bei 10.000 Titeln und zwei Streams. Was RSS dort zeigt, ist nicht
nur, was der Server haelt: musl gibt freigegebene Seiten mit `MADV_FREE` zurueck (`LazyFree`, zaehlt zu
RSS, bis der Kernel sie braucht) und behaelt kleine Bloecke in seinen Gruppen. Deshalb nennt `/metrics`
unter Linux zusaetzlich `filmhort_speicher_anonym_bytes`, `filmhort_speicher_lazyfree_bytes` und die
Spitze seit dem Start (`filmhort_speicher_rss_spitze_bytes`, `VmHWM`); auf dem Mac den lebenden Heap
(`filmhort_speicher_heap_bytes`), der den Zwischenspeichern dort fast genau folgt. Sechsundzwanzigster
Lauf (protokoll/abgleich.md, noch ohne diese Freigabe): 31 MB nach dem Start, 207 MB Spitze nach den
Stufen A und C mit HLS-Segmenten, 202 MB nach 5 Minuten Ruhe.

Pruefen: `scripts/soak-test.py` startet einen eigenen Server mit einem erzeugten Katalog (Standard 9000
Filme und 1000 Folgen, wie `LasttestTests`) und den angegebenen Medienordnern, laesst ihn 30 Minuten
laufen (zwei gedrosselte Range-Streams, seit Server-Sitzung 32 dazu `--hls` HLS-Clients, Vorgabe zwei, die
Video- und Tonsegmente der groessten umpackbaren Dateien der Reihe nach holen; Untertitel- und Bildabrufe,
Katalogseiten), liest alle 30 s
`/metrics`, wartet dann den Leerlauf ab und schreibt einen Bericht (`--bericht`, Markdown und JSON).
Exit 1, wenn Fehler auftraten, ein Zwischenspeicher nach dem Leerlauf nicht leer ist (ausser `hls_index`) oder (Linux) RSS
ueber `--grenze-mb` (256) lag. Nur mit Zeitgrenze aufrufen (`scripts/zeitgrenze 2700 python3 -I
scripts/soak-test.py ...`, Kopf des Skripts).

Soak-Test lokal (Server-Sitzung 29, `pruefen/berichte/soak-server-29-lokal.md`, Release-Bau auf dem Mac):
10.013 Titel, 30 Minuten mit zwei Range-Streams je 40 Mbit/s (1072 Bereiche, 18 GB), 357 Untertitel-Zeitplaenen
und 451 PNG aus 28 Spuren (22 mit Bildern), 894 Katalogseiten, **0 Fehler**. Heap nach dem Einlesen 21 MB,
unter Last 28 bis 103 MB, im Takt der Untertitelspuren (bis 48 MB; acht kleine Textspuren verdraengen die
grossen Bildspuren, die dann aus der Ablage auf der Platte kommen, 199 MB am Ende). Nach 5 Minuten ohne
Abruf waren alle Zwischenspeicher leer, Heap 24 MB (davon der Titelspeicher), RSS 95 MB (Spitze 260 MB,
auf dem Mac vor allem Cache des Allokators). Am Pi steht der Lauf aus (Liste fuer Sitzung 30).
Kurzlauf mit zwei HLS-Clients (Server-Sitzung 32, 3 Minuten, 1513 Titel, Medien wie oben): 314 Segmente
(1782 MB) neben den beiden Range-Streams, **0 Fehler**, `hls_segmente` hoechstens 4,8 MB bei zwei laufenden
Segmentanfragen.
Soak mit neuer Datei und Pruefsummen (Server-Sitzung 37, `--neue-datei`, `pruefen/berichte/soak-server-37-lokal.md`):
wie oben, dazu zwei HLS-Clients ueber die ganzen 30 Minuten (3106 Segmente, 17,8 GB), eine neue 36,6-GB-Datei in einer
eigenen Quelle nach 3 Minuten (nach 75 s im Katalog), Befunde je Quelle und ein Pruefsummen-Scan neben der Last: er
las mit **8,00 MiB/s** (12,9 GB in 1530 s), **0 Fehler**, Zwischenspeicher nach dem Leerlauf leer. Der erste Lauf
stuerzte nach 19 Minuten ab (Stream-Frage der Lesebremse, "Einlesen schonen"), der zweite mit dem Fix nicht.

Soak lokal mit Starts und Stopps (Server-Sitzung 49, `scripts/soak-lokal.sh`, `pruefen/berichte/lokal-soak-30min.md`):
30 Minuten, zwei HLS-Clients mit eigenem Token im Wechsel (63 Starts, 692 Segmente, 4,8 GB), alle 5 Minuten eine Datei
ueber den Beobachter hinein und wieder hinaus, eine Sicherung mit Pruefung in einer Spielpause, zweimal 3 Minuten fremde
Last (zwei Rechenprozesse, ein Schreiber mit fsync): **0 Fehler, 0 Haenger**, RSS ohne Wachstum (73,6 -> 55,4 MB,
Heap 26,4 -> 3,9 MB), Threads 29 bis 31, offene Dateien 56 bis 58, Anlauf hoechstens 8 ms. Der erste Lauf fand den
geteilten Anlauf zweier Zuschauer derselben Datei (behoben, "Anlauf je Stream" oben).

**Grenzen und Empfehlung:** Fuer reine Range-Streams (Apple-App, VLC, Kodi) reichen 512 MB RAM. Seit die
HLS-Segmente stueckweise entstehen (Server-Sitzung 32), haelt ein HLS-Client wie ein Range-Stream nur noch
wenige MB (Vorauslesen, Lesefenster, ein Bild); der Index je Datei kommt dazu (`hls_index`). Bis zur
Messung am Pi gilt vorsichtig: auf einem Pi mit 1 GB zwei bis drei HLS-Clients. Mehr Last als drei Streams
zugleich ist nicht gemessen.

**Katalog mit 10.000 Titeln, Wege seit 0.1.0** (Server-Sitzung 24, `FILMHORT_LAST=1 swift test --filter
Lasttest`, Debug-Bau auf dem Mac, TLS, eine Verbindung, je Fall 15 Anfragen, Median): 9.000 Filme und
1.000 Folgen, jeder zehnte Titel als DVD-Original (ISO, MPEG-2), jede 25. Datei fehlt (nur die Sidecar).

| Weg | Median | Bemerkung |
|---|---|---|
| `GET /titel?umwandlung=moeglich&limit=50` | 4 ms | kalt (Titelspeicher leer) 456 ms wie jede erste Liste |
| `GET /titel?verfuegbar=false&limit=50` | 5 ms | |
| `GET /titel?verfuegbar=true&limit=50&nach=s2500` | 7 ms | |
| `POST /auftraege/einreihen?probe=1` | 42 ms | 800 moegliche DVD-Titel, Vorschau 100 (Grenze), legt nichts an |
| `GET /auftraege/uebersicht` | unter 1 ms | leere Warteschlange |
| `GET /metrics` | 5 ms | 73 Werte, 5,7 KB |
| `GET /gesundheit` | unter 1 ms | |
| `GET /export` (Version 4) | 1,36 s | 22,8 MB JSON, ganz im Speicher gebaut (Text, Bytes und Ausgabepuffer: gerechnet bis dreimal 22,8 MB waehrend des Abrufs, nicht gemessen) |
| Einlesen ohne Aenderung | 1,3 s | 10.004 Dateien, dabei 400 als wieder da |
| Einlesen mit 500 verschobenen Dateien | 1,7 s | 500 umgezogen (Kopfsumme je Groesse, Index `datei_groesse`), kein Titel neu oder entfernt |

Alle Abfragen dieser Wege mit `WHERE` laufen ueber einen Index oder stehen begruendet in der Ausnahmeliste
von `AbfrageplanTests` (Auftraege, Profile: wenige Zeilen); `GET /metrics` zaehlt Dateien und Auftraege mit
je einer `GROUP BY`-Abfrage ueber die ganze Tabelle und Titel aus dem Titelspeicher. Am Pi grob vier- bis
sechsmal langsamer (offen.md 56); der Export ist der einzige Weg ueber einer Sekunde und laeuft im Pool,
blockiert also keine anderen Anfragen. Kein neuer Index noetig.

## Katalog

Beim Start und alle 10 Minuten liest der Server die Quellen ein:

- je Datei eine Zeile (im Protokoll ein `Speicherort`, `ort-<n>`);
- fuer jedes Video und jedes Abbild eine **Fassung** (im Protokoll eine `Datei`, `dat-<n>`) eines
  **Titels** (`tit-<n>`). Bei einem Abbild mit mehreren Titeln (Serien-Disc, aus der Sidecar) gibt
  es je Playlist eine Fassung.

Fehlt der Ordner einer Quelle (Mount weg), bleiben ihre Dateien, Fassungen und Titel stehen und
gelten als nicht erreichbar (`verfuegbar: false`, `verfuegbar_grund: quelle_nicht_erreichbar`,
`erreichbar: false`). Verschwindet eine Datei aus einem vorhandenen Ordner, verschwinden ihre Fassungen
und die Titel, die danach keine Fassung mehr haben (`titel.entfernt`) - **ausser ihre Sidecar liegt
noch da** (die Datei wurde verschoben, Server-Sitzung 20): dann haelt der Katalog sie mit `fehlt` fest,
mit Fassungen, Titeln, Fortschritt und Merkliste. Die Titel sind `verfuegbar: false` mit
`verfuegbar_grund: abbild_fehlt`, der Speicherort `erreichbar: false`, der Stream gibt `404` mit
`detail_code: datei_fehlt` (ebenso `/kapitel`, `/untertitel/{spur}`, HLS, `/inhalt/` und `/titelstrom`
seit Sitzung 23; vorher `500 datei_nicht_lesbar` mit Warnung im Log; bei Untertiteln und HLS seit
Sitzung 25 auch vor der Formatpruefung, vorher `406`/`501`), `einreihen` nennt sie mit `uebersprungen_abbild_fehlt`; Log "... fehlt, die
Sidecar ist noch da". Kommt die Datei an denselben Pfad zurueck, ist alles wie vorher.
Waechst eine Datei noch (Kopie laeuft, zweiter Blick des Einlesens sieht eine andere Groesse), ist ihr
Titel bis zum naechsten Einlesen `verfuegbar: false` mit `verfuegbar_grund: wird_kopiert`, sofern keine
andere Fassung abspielbar ist (Server-Sitzung 21); der Katalog merkt sich das nur im Speicher.
Auch zwischen zwei Einlesevorgaengen (Server-Sitzung 22): sieht der Beobachter eine Datei, die der
Katalog kennt, mit anderer Groesse (eine Kopie ueberschreibt sie oder schneidet sie ab), ist ihr Titel
sofort `wird_kopiert` (Log "n Dateien aendern ihre Groesse (Kopie laeuft) ...", Ereignis
`titel.geaendert`), bis das Einlesen nach der Ruhezeit sie fertig sieht. Der Beobachter sieht geaenderte
Ordner waehrend der Ruhezeit alle 10 s nach; unter Linux meldet `IN_MODIFY` auch das Ueberschreiben einer
vorhandenen Datei (je Ordner hoechstens alle 5 s ein Blick). Unter macOS (kqueue auf Ordnern) und auf
Netzlaufwerken (kein Beobachter) bleibt es beim zweiten Blick des Einlesens. Eine neue Datei, die der
Katalog noch nicht kennt, hat noch keinen Titel; sie erscheint erst, wenn die Kopie fertig ist.
`GET /titel?verfuegbar=false` listet alle nicht abspielbaren Titel, `?verfuegbar=true` die anderen.
`GET /quellen/{id}` zeigt die verwaisten Sidecars (`verwaiste_sidecars`, je mit den Titeln darin,
`im_katalog`, `haengt`), `POST /quellen/{id}/aufraeumen` (Recht `pflegen`, `?probe=1` zaehlt nur, MCP
`quelle_aufraeumen`) verschiebt sie nach `.verwaist/` in der Wurzel der Quelle und nimmt ihre Titel aus
dem Katalog; Titel mit Fortschritt oder Merklisteneintrag bleiben mit ihrer Sidecar (`bleibt`). Erscheint
eine Datei neu und hat keine Sidecar daneben, holt der Server ihre aus `.verwaist/` zurueck (gleicher
Pfad, sonst gleicher Dateiname genau einmal, beides nur bei gleicher Groesse; Log "... ist wieder da").
`.verwaist/` liest der Server nicht ein und loescht darin nichts.
`GET /quellen/{id}/befunde` (Recht `verwalten`, MCP `quelle_befunde`, Server-Sitzung 34) beantwortet vor dem
Aufraeumen die Frage, ob die Datei nur woanders liegt: je verwaiste Sidecar sucht der Server im Katalog aller
Quellen eine Datei, die nicht fehlt und jetzt so auf der Platte liegt, mit gleichem Namen und gleicher Groesse
(`passt: name_und_groesse`, Vorschlag `verschieben`: an den erwarteten Pfad zurueck), nur gleichem Namen oder nur
gleicher Groesse ab 1 MiB (`name`, `groesse`, Vorschlag `neu_rechnen`: SHA-256 mit einem Scan mit `pruefsummen`
vergleichen). Ohne Kandidat `behalten`, wenn Fortschritt oder Merkliste an einem Titel haengt, sonst
`sidecar_verwaisen` (`aufraeumen`). `grund` ist `abbild_fehlt`, solange der Katalog Titel der Datei festhaelt,
sonst `sidecar_verwaist`. Der Weg aendert nichts, auch keine Kopfsumme; die Kopfsumme eines Kandidaten rechnet erst
der Umzug beim Einlesen. Web-Client: Quelle, "Befunde zeigen".

**Reparatur falscher Doppel** (Server-Sitzung 57; vorbereitet, Standard aus): vor d17988e konnte eine neu vergebene
Inode-Nummer eine fremde Datei zum "Doppel" einer fehlenden machen; deren Fassungen haengen dann an der fremden Datei,
die Titel gelten als verfuegbar und spielen das Falsche oder nichts. Mit `doppelReparatur: true` in der
Konfiguration prueft der Server einmal (`meta` `doppel_reparatur`), bei einem vollen Lauf ueber erreichbare Quellen:
falsch ist ein Doppel, wenn die Datei keine Medienendung hat (`keine_medienendung`), wenn die Fassung ein Abbild
ist und die Datei ein Video oder umgekehrt (`andere_art`), oder wenn die verwaiste Sidecar einer fehlenden Datei
anderer Groesse genau diese Titel nennt (`sidecar_andere_groesse`); immer nur, wenn die Titel allein an dieser Datei
haengen. Die Fassungen gehen zurueck an die fehlende Datei (Zeile mit `fehlt`, Pfad und Groesse aus ihrer Sidecar,
Playlists wie dort): die Titel behalten Kennung, Fortschritt und Merkliste, sind `verfuegbar: false` mit
`abbild_fehlt` und lassen sich wie jede fehlende Datei ueber `aufraeumen` entfernen oder kommen zurueck, wenn die
Datei wieder da ist. Liegt am alten Ort keine Sidecar mehr, wird die neben der fremden Datei (sie beschreibt die
fehlende: andere Groesse, anderer Pfad) im selben Ordner unter dem alten Dateinamen zum Anker. Die fremde Datei wird
neu gelesen und bekommt ihren eigenen Titel; eine Sidecar mit den fremden Titeln daneben kommt nach `.verwaist/`.
Ohne Sidecar der fehlenden Datei bleibt alles, wie es ist (Warnung im Log). Geloescht wird nichts.
Art, Technik und Laufzeit der zurueckgehaengten Fassungen stammen aus der fremden Datei; seit Server-Sitzung 66 bleibt
von der Technik nur der Container, und die Laufzeit-Belege der Disc (`laufzeit`, Quelle `disc`) fallen weg (Lauf 60 am
Pi: Fight Club und Sex and the City blieben sonst `vorschlag_unpassend` mit der Laufzeit einer Pacific-Folge); seit
Sitzung 67 richten sich Art und Container nach der Endung der fehlenden Datei (Lauf 61: `mkv` an einer `.iso`). Wo die
Reparatur schon mit einem aelteren Stand lief, zieht der Start das einmal je Stand nach (`meta`
`doppel_reparatur_technik` "1", jetzt "2"; Log "Reparatur falscher Doppel: Art, Technik und Laufzeit der fremden
Dateien bei n Titeln zurueckgesetzt", n zaehlt nur Titel mit einer Aenderung); erkannt werden ihre Zeilen an
`geaendert = 0` bei einer fehlenden Datei. Die Sidecars neben den fehlenden Dateien bleiben dabei, wie sie sind.

Trockenlauf (Server-Sitzung 58): mit `doppelReparaturProbe: true` (und `doppelReparatur` aus oder schon gelaufen)
schreibt der Server beim ersten vollen Einlesen nach dem Start je Fund eine Zeile "Probe Reparatur: <pfad>: <titel>
(<grund>) gingen zurueck an die fehlende <quelle>/<pfad> (n Bytes); ..." mit dem, was mit der Sidecar daneben
geschaehe, und eine Summe "Probe Reparatur: n fremde Dateien, m Titel; nichts geaendert". Er aendert nichts, auch
nicht `meta`. Unabhaengig vom Schalter uebernimmt eine Datei keine Titel aus ihrer Sidecar, die an einer fehlenden
Datei anderer Groesse haengen (Log "<pfad>: Sidecar nennt ..., die an einer fehlenden Datei anderer Groesse haengen;
Titel daraus nicht uebernommen"): sonst naehme das Neulesen der fremden Datei nach der Reparatur den Titel wieder
auf, wenn ihre Sidecar gleicher Groesse liegen bleibt (Sidecars aus, Quelle nur lesbar; an der Kopie des
Pi-Katalogs bei Fight Club und Sex and the City). Eine Kopie der fehlenden Datei hat dieselbe Groesse und haengt
weiter am selben Titel.

**Umzug** (Server-Sitzung 21): Je Video und Abbild merkt sich der Katalog eine Kopfsumme (SHA-256 ueber
die Groesse, das erste und das letzte MiB; kleine Dateien ganz; Spalte `datei.kopf`, nachgerechnet nach
dem Lesen der Technik, neu bei geaenderter Groesse oder Zeit). Erscheint beim Einlesen eine neue Datei,
deren Groesse zu einer verschwundenen Datei mit Fassungen passt (alter Pfad weg, Quelle erreichbar),
rechnet der Server ihre Kopfsumme; stimmt sie (bei alten Zeilen ohne Kopfsumme: der Dateiname), zieht
die Zeile an den neuen Pfad, auch in eine andere Quelle. Kennungen von Speicherort, Fassungen und Titeln
bleiben, damit Fortschritt, Merkliste, Versatz, umgewandelte Fassungen und Auftraege. Die Sidecar zieht
mit und wird mit den neuen Pfaden neu geschrieben; liegt am Ziel schon eine, kommt die alte nach
`.verwaist/`. Log "... -> ...: umgezogen", Audit `datei_umgezogen` (von `server`, Ziel die Titel),
Ereignis `titel.geaendert`. Mehrere verschwundene Dateien mit gleicher Groesse und Kopfsumme (zwei gleiche
Kopien, beide weg): kein Umzug, der Server raet nicht. Log "<quelle>/<pfad>: n verschwundene Dateien
gleicher Groesse und Kopfsumme, kein Umzug"; die neue Datei wird wie jede neue eingelesen, die alten
Zeilen bleiben mit Sidecar als `abbild_fehlt` (sonst gehen sie wie bisher). Abhilfe von Hand: eine der
Kopien zurueckbringen, oder den neuen und den alten Titel als gleiche Filme zusammenlegen (MCP
`gleiche_filme_entscheiden`) und die verwaiste Sidecar aufraeumen. So entschieden in Server-Sitzung 22
(Liste 22 Punkt 5: das Log reicht, der Fall ist selten). Hardlinks bleiben wie bisher ein Titel; wird ein Link auf eine andere Platte kopiert, nimmt die
Kopie die Sidecar des Links mit und haengt so am selben Titel.

**Umzug auf eine andere Platte** (Server-Sitzung 62, Auftrag 56 Punkt 3; Kundenweg in betrieb.md, "Platte voll:
Umzug auf ein zweites RAID"). Drei Faelle, in allen bleiben Kennung, Fortschritt und Merkliste:

- **Alte und neue Quelle sind beide eingetragen**, die Dateien wandern von der einen in die andere: Umzug ueber die
  Kopfsumme wie oben, auch ueber Quellen hinweg.
- **Die Quelle wird in der Konfiguration ersetzt** (alte Platte raus, neue rein, ein Neustart): die Zeilen der alten
  Quelle gelten als verschwunden, weil es ihre Quelle nicht mehr gibt; die Dateien der neuen Quelle uebernehmen sie
  ueber die Kopfsumme (vorher verlangte der Umzug, dass der alte Quellordner noch erreichbar ist, und legte sonst
  alles neu an). Das geht auch ohne Sidecars (`"sidecars": false`).
- **Erst weg, spaeter woanders wieder da** (verschoben, bevor die neue Platte Quelle war; tagelang unterwegs): der
  Server sieht die Dateien verschwinden und entfernt ihre Titel, wenn auch die Sidecar weg ist. Solche Titel legt er
  seit Sitzung 62 in die **Ablage** (`titel_ablage`, `fortschritt_ablage`, `liste_ablage` im Katalog): Kennung, Name,
  Fortschritt je Profil, Merklisten-Eintraege, 365 Tage lang. Nennt spaeter eine Sidecar dieselbe Kennung **mit
  demselben Namen**, entsteht der Titel mit dieser Kennung wieder und bekommt beides zurueck (Log "tit-12 (Name) ist
  wieder da: Kennung bleibt, Fortschritt zurueck, Merkliste zurueck"). Passt der Name nicht (Sidecar eines anderen
  Servers, zufaellig gleiche Nummer), gibt es wie bisher eine neue Kennung, und die Ablage bleibt unberuehrt. Der
  Fortschritt gilt danach fuer den Titel, nicht mehr fuer eine bestimmte Fassung. Dieser Fall braucht die Sidecars;
  ohne sie ist eine Datei, die nach dem Entfernen wiederkommt, eine neue Datei. Die Ablage liegt in
  `katalog.sqlite` und ist damit in der taeglichen Sicherung; `GET /export` nimmt sie nicht mit.

Der Server loescht und verschiebt dabei nichts in den Quellen. Am Pi (12. bis 14.11.2026) traf der dritte Fall den
Stand vor dieser Aenderung: 99 Titel kamen mit neuen Kennungen wieder (protokoll/abgleich.md, Lauf 57).

**Nachzug fuer Kennungen, die vor der Ablage verschwanden** (Server-Sitzung 63, Auftrag 57 Punkt 2;
`Katalog+Nachzug.swift`, `cinevia-server nachzug --datei <export> [--probe]`). Die Ablage kennt nur, was seit
ihrer Einfuehrung aus dem Katalog ging. Fuer aeltere Faelle uebertraegt der Nachzug einmalig aus einem aelteren
Export desselben Servers (`exportieren`, `GET /export`, oder `export.json` aus einer Sicherung von damals), was an den
verschwundenen Kennungen hing, an die heutigen Titel derselben Dateien:

- **Betrachtet** wird nur ein Titel des Exports, dessen Kennung es im Katalog nicht mehr gibt. Ein Export von heute
  oder von einem anderen Server mit denselben Nummern richtet deshalb nichts an.
- **Wiedererkannt** wird er ueber seine Originalfassungen: Kopfsumme, Groesse und Playlist (Export ab Version 4);
  fehlt die Kopfsumme im Export oder im Katalog, Dateiname, Groesse und Playlist. Kennen beide Seiten eine Kopfsumme
  und sie passt nicht, ist es eine andere Datei. Alle Treffer muessen an genau einem heutigen Titel haengen.
- **Uebertragen** wird nur bei gleichem Namen, oder wenn der alte Titel `bestaetigt` oder gesperrt war (ein Mensch hat
  die Datei angesehen). Ein falsches Doppel von damals (ein Vorschlag unter fremdem Namen an derselben Datei) gibt
  nichts weiter und steht im Bericht unter "nicht zugeordnet, obwohl etwas daran hing".
- **Was:** Fortschritt je Profil, wo der heutige Titel keinen hat (der heutige ist der neuere und bleibt);
  Listeneintraege und Versatz ergaenzend; die Identitaet eines bestaetigten oder gesperrten Titels, wenn der heutige
  es nicht selbst ist (danach schreibt der Server die Sidecars). Ein Profil zaehlt nur mit derselben Nummer und
  demselben Namen wie im Export.
- **Die Kennungen von heute bleiben**; die alten kommen nicht zurueck (Clients kennen seit dem Wiederauftauchen die
  neuen). Pruefberichte, getrennte Paare, Abgleich und Metadaten fasst der Nachzug nicht an; dafuer gibt es
  `importieren`.
- `--probe` rechnet alles in einer Transaktion und rollt sie zurueck (laeuft auch neben dem Server). Ohne `--probe`
  verlangt der Befehl die Sperre des Datenverzeichnisses, also einen gestoppten Server. Ein zweiter Lauf aendert
  nichts. Der Befehl liest keine Quellen ein und fragt niemanden im Netz.

**Hardlink nur bei gleicher Groesse** (Server-Sitzung 56): ein Doppel (Spalte `knoten`, `dev:ino`) zaehlt nur bei
gleicher Groesse, das Umziehen der Fassungen einer verschwundenen Datei zu ihrem Doppel nur bei gleicher Groesse und
Zeit. Das Dateisystem vergibt die Inode-Nummer einer geloeschten Datei neu; am Pi bekam so ein neues Blu-ray-Abbild
(48 GB) die vier Folgen einer geloeschten DVD-ISO (8,1 GB). Ebenso uebernimmt der Server keine Sidecar, deren
`datei.groesse` nicht zur Datei passt (Log "<pfad>: Sidecar beschreibt eine Datei mit n Bytes, diese hat m; Titel
daraus nicht uebernommen"); er schreibt sie spaeter mit den eigenen Titeln neu.

**Doppel nur zwischen Mediendateien** (Server-Sitzung 58, Auftrag 52 Punkt 4): eine Datei ohne Video- oder
Abbild-Endung (`.sha256`, `.txt`, `.json`, ...) ist nie Doppel, auch nicht bei gleicher Nummer, Groesse und Zeit.
Weder ziehen die Fassungen einer verschwundenen Datei zu ihr, noch wird sie Hauptdatei eines Hardlinks (sonst
blieb ein Video, das als Hardlink neben einer aelteren `x.txt` liegt, ein Doppel ohne gelesene Technik). Am Pi
trug vor d17988e `Sol Levante (2020) - HDR10.mkv.sha256` so sieben Folgen King of Queens; d17988e allein haette nur
die andere Groesse ausgeschlossen. Der Umzug ueber die Kopfsumme nahm schon vorher nur Videos und Abbilder.

**Links in Quellen** (Server-Sitzung 35 und 62, SECURITY.md "Files", `Linkregel.swift`): das Einlesen folgt
symbolischen Links auf Ordner und auf Dateien. Anlass: am Pi zogen 25 Abbild-Ordner auf ein zweites RAID und liessen
am alten Ort Links zurueck; bis Sitzung 62 folgte der Server Ordner-Links nie, 75 Dateien und 100 Titel galten als
geloescht. Die Regeln:

- **Ziel in einer Quelle:** immer. Die Datei steht dann auf zwei Wegen im Katalog und ist ein Titel mit zwei
  Speicherorten (gleicher Knoten, wie ein Hardlink), kein zweiter Titel.
- **Ziel ausserhalb aller Quellen** (zweite Platte, die keine Quelle ist): nur mit `linksNachAussen` (Konfiguration,
  Standard `true`), **nie** in das Datenverzeichnis des Servers, einen Systemordner (`/etc`, `/proc`, `/usr`, ...;
  dieselbe Liste wie fuer `POST /quellen`) oder einen Ordner, der eines davon enthaelt, und nur, wenn der Link
  **root, dem Benutzer des Servers oder dem Eigentuemer des Quellordners** gehoert. Wer ueber eine Freigabe unter
  einem anderen Benutzer in die Quelle schreibt, fuehrt den Server so nicht hinaus. Schreiben alle unter demselben
  Benutzer (Samba mit `force user`), hilft nur der Schalter: `"linksNachAussen": false` laesst wie frueher nur Ziele
  in einer Quelle zu.
- **Schleifen:** ein Ordner-Link, dessen Ziel der Ordner selbst oder einer darueber ist (auf dem Weg, den der
  Durchlauf gekommen ist), wird nicht verfolgt. Zwei Ordner, die aufeinander zeigen, enden nach einer Runde.
- **Pfade bleiben:** eine Datei hinter einem Link steht mit dem Pfad durch den Link im Katalog
  (`breaking-bad-s01e01-e04/breaking-bad-s01e01-e04.img`). Zieht ein Ordner auf eine andere Platte und bleibt am alten
  Ort ein Link, aendert sich im Katalog nichts: dieselben Zeilen, Kennungen, Titel, Fortschritt, Merkliste; kein
  Umzug, kein Neulesen der Technik (nur der Knoten wird nachgetragen). Sidecars schreibt der Server durch den Link
  neben die Datei.
- **Ziel fehlt** (zweite Platte nicht eingehaengt, Ordner geloescht): die Dateien hinter einem Ordner-Link **bleiben
  im Katalog**, wie bei einer Quelle, die nicht erreichbar ist; ihre Titel sind `verfuegbar: false` mit
  `quelle_nicht_erreichbar`, Stream und HLS antworten 503 `quelle_nicht_erreichbar` (nachgesehen beim Abruf, nicht
  erst beim naechsten Einlesen). Kommt das Ziel wieder, ist alles wie vorher. Wer die Dateien wirklich nicht mehr
  will, loescht den Link. Ein Datei-Link ohne Ziel wird wie eine fehlende Datei behandelt (`abbild_fehlt`, solange
  die Sidecar daneben liegt).
- **Ausliefern:** nur, was in einer Quelle oder im Ziel eines beim letzten Einlesen verfolgten Links liegt, geprueft
  beim Nachschlagen und noch einmal an der geoeffneten Datei. Wird ein Link nach dem Einlesen getauscht (etwa auf
  den Schluessel des Servers), liefert der Server nicht aus (404, Log "... zeigt jetzt auf ... ausserhalb der Quellen
  und der verfolgten Links"); das naechste Einlesen prueft ihn nach den Regeln oben. Die verfolgten Ziele stehen in
  `meta` (`verlinkt`) und gelten nach einem Neustart schon vor dem ersten Einlesen.
- **Beobachter:** er beobachtet die Ziele verfolgter Ordner-Links mit (inotify und kqueue folgen dem Link); ein
  Link, der dazukommt, verschwindet oder woanders hin zeigt, loest wie eine neue Datei ein Einlesen aus. Liegt das
  Ziel auf einem Netzlaufwerk, gilt dort wie fuer jede Quelle nur der Zeitplan.
- **Sichtbar:** `GET /quellen` nennt je Quelle `links` (`Quellenlink`: `pfad`, `ziel` nur mit `pflegen` oder
  `verwalten`, `art` `ordner`/`datei`, `verfolgt`, sonst `grund`: `ausserhalb`, `gesperrt`, `fremder_eigentuemer`,
  `schleife`, `ziel_fehlt`): Ordner-Links immer, Datei-Links nur, wenn sie aus den Quellen herausfuehren oder nicht
  verfolgt wurden. Das Log nennt neue Links einmal ("Quelle archiv: 25 Links verfolgt: ...", "... nicht verfolgt
  (Grund): ..."), nicht bei jedem Einlesen. `GET /quellen/{id}/inhalt` und `POST /quellen/{id}/scannen` mit `pfad`
  gehen durch verfolgte Links.
- **Nicht durch Links:** das Aufraeumen verwaister Sidecars schreibt weiter nur nach `.verwaist/` in der Quelle
  selbst und lehnt einen verlinkten `.verwaist/` ab; ebenso `.umwandlungen/`. Eine verwaiste Sidecar hinter einem
  Link auf eine andere Platte laesst sich deshalb nicht verschieben (`fehler` in der Antwort): dort von Hand loeschen.
- **Unter systemd:** der Dienst darf nur unter `/srv`, `/mnt`, `/media` und `/run/media` schreiben
  (`ReadWritePaths`). Liegt ein Ziel woanders, liest der Server es, kann dort aber keine Sidecar ablegen (Warnung
  im Log); dann den Ordner wie eine Quelle in `cinevia-server.service.d/quellen.conf` eintragen (betrieb.md).

Am Pi (Lauf 57): 25 Ordner-Links in `archiv` auf `/mnt/raid2/film-sicherung/archiv/<name>`, Eigentuemer wie der
Quellordner und der Server (`medien`). Mit der dritten Quelle auf demselben Ordner sind die Abbilder dann ein
Titel mit zwei Speicherorten; ohne sie reichten die Links allein.

**Technik** liest der Server aus dem Kopf der Datei; nichts wird dekodiert.

- Matroska:
  - Container, Dauer, Bitrate (Groesse durch Dauer), Kapitelzahl.
  - Video: Codec, Profil, Aufloesung, Bildrate aus `DefaultDuration`, Zeilensprung. HDR aus
    `Colour`, sonst aus der VUI des HEVC-SPS; Dolby Vision aus `dvcC`/`dvvC`.
  - Audio- und Untertitelspuren; Spur = Matroska-TrackNumber.
- Blu-ray-Abbild (`.img`, `.iso` mit BDMV):
  - Hauptfilm (laengste Playlist) oder die Playlist aus der Sidecar.
  - Dauer, Kapitel, `playlist` mit der Zahl weiterer Playlists ueber 20 Minuten.
  - Spuren aus der STN; Spur = PID. HDR bei UHD aus `dynamic_range_type`.
- MP4 und MOV (`ftyp`, `moov`; auch fragmentiert):
  - Dauer, Bitrate, Kapitelzahl (Kapitelspur ueber `tref chap`).
  - Video: Codec aus dem Sample-Eintrag (`hvc1`/`hev1`/`dvh1` HEVC, `avc1` H.264, `av01`, `mp4v`
    MPEG-2), Profil, Aufloesung, Bildrate (Mittel aus `stts`, auf uebliche Raten gerundet), HDR aus
    `colr` (PQ, HLG), Dolby Vision aus `dvcC`/`dvvC`.
  - Audio (`mp4a` mit Objekttyp, `ac-3`, `ec-3`, `fLaC`, `Opus`, `mlpa`, `dts*`, PCM) und Untertitel
    (`tx3g`, `wvtt`); Spur = `track_ID`, Sprache aus `mdhd` (MOV mit Mac-Sprachcodes).
- DVD-Abbild (`.img`, `.iso` mit `VIDEO_TS`):
  - Hauptfilm (laengster Titel) oder der Titel aus der Sidecar; `playlist` heisst `titel-<n>`
    (Nummer wie im Menue), mit der Zahl weiterer Titel ueber 20 Minuten.
  - Dauer aus den Programmketten (BCD, mit Bildrate), Kapitel, Bitrate aus den Bytes der Zellen.
  - Video: MPEG-2 (oder MPEG-1), 720/704/352 x 576/480, Bildrate der Norm (25 bzw. 29,97;
    Zeilensprung und weicher Pulldown aus dem Kopf von `VTS_nn_1.VOB`: bei Pulldown
    `zeilensprung: false` und `film_bildrate: 23.976`), SDR.
  - Ton: AC-3, DTS, LPCM (`pcm`), MPEG (`mp2`) mit Kanaelen und Sprache; nur die Spuren,
    die der Titel benutzt. Spur = Kennung im Programmstrom (AC-3 0x80+n, DTS 0x88+n, LPCM 0xA0+n,
    MPEG 0xC0+n), Kommentarspuren mit `bezeichnung`.
  - Untertitel `vobsub`, Spur 0x20+n (bei 16:9 die Breitbild-Nummer), erzwungene markiert.
  - Kaputte IFO: die `.BUP`. `cinevia-server abbild <datei>` zeigt alle Titel.
- M2TS: nur der Container (M2TS liest der Kern noch nicht).

Grenzen (docs/offen.md 18):

- DTS und DTS-HD haben in Matroska dieselbe CodecID; der Kopf meldet beide als `dts`. Der Spurname
  sagt oft "DTS-HD MA".
- Atmos und HDR10+ stehen erst im Bitstrom.
- Bei Blu-ray-Mehrkanal fehlt die Zahl der Kanaele; die STN sagt nur "mehrkanal".

Ist der Kopf nicht lesbar (Datei wird noch kopiert oder ist defekt), entsteht die Fassung nur mit dem
Container; der naechste Lauf liest erneut.

**Sprachcodes** (Q1): Ton- und Untertitelsprachen stehen im Katalog und in allen Ausgaben in
ISO 639-2/B (`ger`, `eng`, `fre`, `dut`), gleich was die Datei traegt (MKV B- oder T-Form oder
BCP 47, MP4 T-Form, DVD ISO 639-1). Kataloge von vorher schreibt der erste Start einmal um (meta
`sprachcodes`). Eingaben (`sprachen` im Aushandeln) duerfen jede Form haben;
`FilmhortProtokoll.Sprachcode` vergleicht. Ausnahme: `LANGUAGE` im HLS ist BCP 47.

### Titel und Zuordnung

Ein neuer Titel entsteht auf einem von zwei Wegen:

1. Aus der **Sidecar** `<Datei>.mediathek.json`, wenn es eine gibt:
   - je Eintrag in `titel` ein Titel mit der Identitaet daraus; Status und Sperre bleiben,
     `herkunft: sidecar`;
   - steht dort eine `titel_id` dieses Servers und passt der Name, haengt die Fassung am
     bestehenden Titel.
2. Sonst aus einem **Vorschlag** (Abschnitt Zuordnung): Dateiname, Bestandsliste und Disc-Hinweise
   ergeben Titel, Jahr, Serie und Belege; Status `vorschlag` oder `offen`, nie `bestaetigt`.

`PUT /titel/{id}/identitaet` (Recht `pflegen`) folgt den Regeln der Beschreibung:

- `If-Match` mit dem ETag aus GET; falsch: `412 etag_veraltet`. Ohne `If-Match` gewinnt der letzte
  Schreiber.
- `status: bestaetigt` sperrt (`gesperrt_am`, `gesperrt_von` = Token-Name).
- Ein gesperrter Titel aendert sich nur mit `gesperrt: false` im selben Aufruf; sonst
  `409 titel_gesperrt`.
- Eine neue `tmdb_id` oder `wikidata_id` ergibt `vorschlag`.
- `notiz` wird ein Beleg mit Quelle `nutzer`.

Danach schreibt der Server die Sidecar neben jede Datei des Titels neu, in der Form mit Liste `titel`
wie auf Zweig protokoll-2. Fehler, etwa eine nur lesbare Quelle, stehen im Log. Geht der Katalog
verloren, stellt der naechste Lauf die Zuordnungen aus den Sidecars wieder her.

### Zuordnung: Vorschlaege statt Raten

Was der Server ohne Netz weiss, wird je ein `Beleg` (Quelle, Feld, Wert, Vergleich, `passt`); das
Vertrauen ergibt sich aus den Belegen (docs/analyse.md Abschnitt 11):

- **Dateiname**: `Dune (2021)`, Kurznamen wie `the-game` (Titel "The Game"), Punkte und Unterstriche
  als Leerzeichen, Serien `S01E01-E04`, `s01e01-e04`, `S1E2`, `1x02`, ganze Staffel `S03`,
  Kennzeichen `{tmdb-38541}`, `[tmdbid-…]`, `{imdb-tt…}` (setzen `tmdb_id` bzw. eine Notiz).
- **Bestandsliste** `bestand.csv` (Konfiguration `bestandsliste`, sonst `bestand.csv` in einer Quelle
  oder ihrem Elternordner): Semikolon, Spalten `kurzname`, `titel`, wahlweise `format`, `sha256`.
  Treffer ueber Kurzname = Dateistamm oder Ordnername (`archiv/<kurzname>/<kurzname>.img`), sonst
  ueber gleichen Titel. `sha256` wird mit `<datei>.sha256` daneben verglichen (Beleg `disc_id`).
- **Disc**: Titel aus `BDMV/META/DL/bdmt_*.xml` (deutsch vor englisch), Volume-Label (Beleg nur, wenn
  es zum Titel passt; Kuerzel wie `BDROM` zaehlen nicht), Laufzeit der Hauptplaylist bzw. der Datei
  (Beleg `laufzeit`, Quelle `disc`). Bei einem Kurznamen gewinnt der Disc-Titel.
- **Serien aus einer Datei**: nennt der Name einen Folgenbereich und hat die Disc genau so viele
  Stuecke von 15 bis 90 Minuten (ohne "alle abspielen" und ohne Kopien gleichen Inhalts), wird je
  Stueck ein Titel `folge` mit eigener Fassung (Playlist bzw. DVD-Titel) und Beleg `folge`. Sonst ein
  Titel `folge` fuer die Datei ("Akte X S01E01-E04") mit Notiz.

Vertrauen (0 bis 1): die beste Titel-Quelle als Grundwert (nutzer 0,8, bestand 0,7, tmdb/wikidata
0,6, disc 0,55, sidecar/nfo 0,5, dateiname 0,3), je passendem Beleg +0,1 (hoechstens 0,3), je
unpassendem −0,25, ein Jahr +0,05. Ab 0,5 ist der Status `vorschlag`, darunter `offen`. Der
Dateiname allein ("Mad Max Fury Road (2015)") ergibt 0,35 und bleibt `offen`. Das Vertrauen steht
nicht im Protokoll (`Beleg` hat kein Feld dafuer, docs/offen.md 30); `/pruefen` und `titel_pruefen`
nennen es im Text, `kandidaten[].punkte` sind die Punkte der externen Treffer.

Neue Dateien bekommen den Vorschlag beim Einlesen. Bestehende Titel laufen einmal je Regelstand
(`zuordnung_stand` in `meta`, dazu die Zahl der Bestandseintraege) neu durch, wenn kein Mensch sie
angefasst hat: nicht bestaetigt, nicht gesperrt, Herkunft `dateiname`/`bestand`/`disc`/`wikidata`/
`tmdb`, keine Kennung fuer den Film. Ein Serien-Abbild wird dabei geteilt; der alte Titel wird die
erste Folge (Fortschritt bleibt dort).

Wird eine Datei umbenannt (Umzug, erkannt an Groesse und Kopfsumme), liest der Server das Namensmuster neu: ein
Titel, den kein Mensch angefasst hat, bekommt den Vorschlag aus dem neuen Namen (Notizen des Nutzers bleiben,
Kennung, Fortschritt und Merkliste ohnehin); bestaetigte, gesperrte und von Hand gesetzte Titel bleiben, wie sie
sind. Verschieben bei gleichem Namen aendert nichts, solange Namensmuster und Eintrag der Bestandsliste gleich
bleiben. Ein Zusatz hinter dem Klammerjahr faellt weg, mit Bindestrich ("(2020) - HDR10") und ohne ("(2020) SDR",
"(1982) Final Cut"); folgt ein Folgenwort ("Show (2004) S01E01"), bleibt es eine Folge. Regelstand 5.

### Abgleich mit Wikidata und TMDB

Nach jedem Einlesen (Konfiguration `abgleich`, Standard an) fragt der Server fuer jeden Titel, dessen
Stand sich geaendert hat (Suchtext, Jahr, Art, Kennungen):

- **Wikidata** ohne Schluessel: SPARQL an query.wikidata.org, Suche ueber `EntitySearch` (de, dann
  en) oder ueber eine bekannte Kennung. Suchtexte nacheinander, bis ein Treffer eindeutig ist: der
  Titel ohne Disc- und Fassungszusatz (`- disc1`, `- Kinofassung`, `Super Duper Cut`), der Teil nach
  einem Reihen-Vorsatz (`Star Wars – A New Hope` -> `A New Hope`, 0,1 Punkte weniger), mit Umlauten
  statt `ae`/`oe`/`ue`; Typen Film, Spielfilm, Animations-, Fernseh-, Kurzfilm, animierter Kurzfilm, Anime-Kurzfilm,
  Fernsehserie, Miniserie. Gelesen werden Bezeichnung, Aliasse, Titel (P1476, nur in der Originalsprache P364),
  Veroeffentlichung
  (P577, fruehestes Jahr; ohne P577 der Beginn P580, so haben auch Serien ein Jahr), TMDB-Film (P4947), TMDB-Serie (P4983), IMDb (P345), Laufzeit (P2047),
  Filmplakat (P3383, Commons, 500 Pixel).
- **TMDB** nur mit eigenem Schluessel des Kunden: `tmdbSchluessel` in `konfiguration.json` oder `tmdb_schluessel` in
  `PATCH /einstellungen` (v3-Schluessel als `api_key`, sonst als Lese-Token): Details zum besten Treffer (deutscher
  Titel, Laufzeit, Poster), Suche, wenn Wikidata nichts findet.

**TMDB als optionale Einstellung** (Server-Sitzung 65, Owner 16.11.2026: Kundeneinstellung mit eigenem Schluessel,
nicht fest in der App). Ohne Schluessel bleibt alles wie bisher. Mit Schluessel:

- *Poster*: das TMDB-Poster des besten Treffers geht vor dem Bild aus Wikidata (ein Bild aus P18 wird dann nicht mehr
  bewertet). `poster_nachweis` hat `quelle: tmdb`, `seite` https://www.themoviedb.org/ und `nennung` "This product uses
  the TMDB API but is not endorsed or certified by TMDB." (verlangt von den TMDB-Bedingungen; auch fuer Nachweise aus
  aelteren Laeufen, `Katalog.bilder`).
- *Zweite Laufzeit*: bei einem Kandidaten aus Wikidata bleibt dessen Laufzeit, die von TMDB kommt als `tmdbDauer` dazu
  (`Abgleich.tmdbErgaenzen`). `naechsteDauer` vergleicht mit allen; passt nur die von TMDB, nennt der Beleg
  `vergleich_quelle: tmdb` (`Abgleich.dauerQuelle`). Bisher ersetzte die TMDB-Laufzeit die aus Wikidata.
- *Einrichtung*: im Web-Client unter Einstellungen ("Filmdaten von TMDB") mit Hinweis auf die Bedingungen
  (https://www.themoviedb.org/api-terms-of-use), Link zur Schluesselseite und der Nennung; der Schluessel steht danach
  nirgends mehr im Klartext (Feld leer, `tmdb_schluessel_gesetzt`). Er liegt in `einstellungen.json` (0600) im
  Datenverzeichnis und damit in den Sicherungen.
- Am Pi ist kein Schluessel gesetzt (Auftrag 59: nichts am Pi setzen).

Punkte je Kandidat: Titel gleich 0,6 (auch Alias oder Originaltitel), aehnlich 0,48; Jahr gleich
+0,25, ein Jahr daneben +0,1, sonst −0,3; Laufzeit innerhalb 3 Minuten +0,15, sonst −0,15 (bei
PAL-DVDs mit 25 Bildern/s auch gegen 24/25 der Kinolaufzeit: sie laufen 4 % schneller); mit
TMDB-Kennung +0,1; Serie statt Film (oder umgekehrt) halbiert. Eindeutig ist der beste Kandidat ab
0,7 Punkten und 0,15 vor dem naechsten. Dann setzt der Server `wikidata_id` und `tmdb_id` (bei
Folgen die der Serie), `laufzeit_soll`, fehlendes Jahr und Originaltitel und legt Belege an
(Titel, Jahr, Laufzeit gegen die Datei mit Toleranz 180 s). Status nach Vertrauen, nie `bestaetigt`;
gesperrte und bestaetigte Titel aendert er nicht. Die Kandidaten bleiben fuer `/pruefen`.

**Kandidaten mit Bild und Jahr** (Server-Sitzung 54): am Fernseher sind Kandidaten nur mit Bild und Jahr
zu unterscheiden. Jeder Kandidat in `/pruefen` (und `offene_zuordnungen`) traegt deshalb, soweit die
Quelle es hergibt, `jahr`, `originaltitel`, `quelle` (`wikidata` oder `tmdb`), `punkte`, `bild` und
`gruende`. `bild` ist eine Adresse des Servers, `/titel/{id}/kandidaten/{kandidat}/bild` (`kandidat` =
Wikidata-ID, sonst `tmdb-<id>` bzw. `tmdb-serie-<id>`): Poster aus dem Abgleich (TMDB, sonst P3383, sonst
P18, bei Serien sonst das Logo P154), beim ersten Abruf geholt und in `bilder/` abgelegt wie die
Titelbilder; ein Client fragt nie selbst bei TMDB, Wikidata oder Commons an. Ob es hochkant ist, prueft
der Server hier nicht (zum Unterscheiden taugt auch ein queres Bild). `gruende` nennt die Punkte als
Meldungen (`kandidat_titel_gleich`, `kandidat_jahr_anders` mit `jahr` und `erwartet`,
`kandidat_laufzeit_passt` mit `minuten`, `kandidat_ist_serie` usw.). Weil Jahr (P580) und Gruende neu
sind, hebt der Server den Stand des Abgleichs auf 8: nach dem Einspielen gleicht er jeden Titel einmal
neu ab, mit neuen Wikidata-Abfragen (die Abfrage selbst ist neu, der Zwischenspeicher hilft nicht; Takt eine
je Sekunde, am Pi mit rund 700 Titeln, davon viele Folgen derselben Serie, wenige Minuten); bis dahin fehlen
`gruende`, `bild` steht schon da.

**Offene Zuordnungen nach Lauf 52** (Server-Sitzung 55): von 628 Titeln am Pi blieben 39 offen, in zwei
Klassen; drei Regeln kamen dazu, der Stand des Abgleichs steigt auf 9 (nach dem Einspielen gleicht der
Server jeden Titel einmal neu ab, wie bei 8).

- *Mehrere gleichwertige* (37 Folgen einer Serie ohne Jahr): der Kandidat mit genau dem Namen kam auf 0,7
  Punkte, zwei Serien, deren Name nur mit ihm beginnt, auf 0,58; 0,12 Abstand war kein Sieger. Jetzt ist der
  beste auch eindeutig, wenn er mindestens 0,7 hat, als einziger der richtigen Art genau so heisst (auch ueber
  Alias oder Kennung) und alle, die ihm naeher als 0,15 kommen, nur aehnlich heissen. Er traegt dann den Grund
  `kandidat_einziger_gleicher` mit `anzahl` (kein stiller Sieger). Zwei gleich benannte bleiben ein Gleichstand.
- *Disc mit Bestandsliste* (2 Abbilder): Bestandsliste englisch mit Reihen-Vorsatz ("Reihe – Titel"), Disc-Titel
  und Wikidata-Bezeichnung deutsch, Originaltitel (P1476) mit Episode davor oder abgeschnitten. Titel- und
  Disc-Belege vergleicht der Server nun ueber `gleichesWerk`: aehnlich ueber die Suchtexte beider Seiten (ohne
  Fassung, Disc- und Traeger-Zusatz wie " - Blu-ray™", ohne Reihen-Vorsatz), oder der Name endet mit dem Titel
  ohne seinen Reihen-Vorsatz (mindestens zwei Woerter, acht Zeichen). Die Abfrage holt die englische Bezeichnung
  dazu (`rdfs:label` en, sonst `mul`; Wikidata fuehrt sie oft nur noch als `mul`) und vergleicht sie als Namen.
  Ein Disc-Titel, der nicht zum Bestand passte, passt nach dem Abgleich, wenn der Kandidat (dessen Titelbeleg
  passt) ihn als Namen traegt; der Beleg vergleicht dann mit dem Kandidaten. Beim Einlesen zaehlt ein Disc-Titel
  jeder Sprache der Disc (bdmt), nicht nur der deutsche.
- *Laufzeit*: verglichen wird der Disc-Beleg mit der Laufzeit der Hauptfassung (ein Titel mit mehreren Dateien
  hat mehrere), ohne sie der erste. Ganze Zahlen kommen aus der Datenbank als `ganz` zurueck; bis Sitzung 55 fiel
  ein solcher Beleg durch und jeder Lauf haengte einen weiteren aus der Fassung an.

Lokal gemessen auf Kopien von `/pruefen` und `/titel` des Pi (Server-Sitzung 55): offen 39 -> 1 (der eine braucht
die englische Bezeichnung, die die Kopie nicht hat; erwartet am Pi 0), keine Bestaetigung, neue Sieger nur die
eine Serie (37 Folgen offen, 37 Folgen hat die Serie), Vertrauen bei 48 Vorschlaegen hoeher, bei keinem
niedriger. Die Laufzeit der Hauptplaylist ist bei manchen Blu-rays falsch (5,2 h bei drei verschiedenen Discs
einer Reihe): das bleibt ein Gegenbeleg (docs/offen.md, Liste 56).

**Laufzeit, Originaltitel, Artikel** (Server-Sitzung 56, Stand des Abgleichs 10, der Metadaten 2; nach dem
Einspielen gleicht der Server jeden Titel einmal neu ab):

- *Veraltete Laufzeit der Disc*: die 5,2 h (18750,7 s) waren nicht die Auswahl von heute, sondern ein Beleg aus dem
  ersten Einlesen, als die Hauptplaylist noch die Verwirr-Playlist 00020 war (ein Clip 301-mal). Die Technik der
  Fassung ist seitdem neu gelesen (00800, 8087,4 s), der Beleg blieb. Am Pi 21 Filme mit solchen Belegen (18750,7,
  15291,4, 14611,3, 14292,3, 13961,3, 13887, 13079,1 s ...), bei allen trifft die heutige Auswahl den Film. Der
  Abgleich behaelt bei Filmen nur noch Disc-Laufzeiten, die zur Dauer einer Originalfassung passen (auf 0,1 s); hat
  eine Fassung keine Dauer, bleibt alles. Folgen tragen die Laufzeit ihrer Playlist und behalten sie.
- *Originaltitel nach Sprache*: P1476 hat oft Werte in vielen Sprachen (Q42051: acht), genommen wurde der erste
  (am Pi koreanisch). Die Abfrage nimmt nur den Wert, dessen Sprache zur Originalsprache passt (P364 mit P424 oder
  P218, `LANGMATCHES`); damit liefert sie eine Zeile je Film statt je Sprache (LIMIT 1000 bei 50 Suchtreffern). Ein
  Rueckfall auf "irgendeinen" Wert geht in derselben Abfrage nicht: Blazegraph wertet `FILTER` mit `EXISTS` oder
  `BOUND` innerhalb von `OPTIONAL` nicht aus (an Q42051 geprueft); ohne passende Sprache bleibt der Originaltitel
  leer. Die Metadaten waehlen genauso unter allen Werten (`sprache` aus P364), sonst den einzigen. Ein
  Originaltitel aus einem frueheren Abgleich desselben Werks weicht dem neuen; einen von Hand gesetzten aendert der
  Abgleich nicht.
  **Rueckfall in Swift** (Server-Sitzung 57): die Abfrage nach Kennung (Wikidata- oder TMDB-ID, ein Objekt) bringt
  zusaetzlich alle Werte von P1476 mit Sprache und die Codes von P364. Fand die Abfrage keinen Titel in der
  Originalsprache, gilt zuerst der Wert, dessen Sprache ohne Region passt (P364 "amerikanisches Englisch" `en-us`
  gegen den Titel in `en`; `LANGMATCHES` verlangt den ganzen Code), dann der einzige Wert (Filme ohne P364; auch
  derselbe Text in mehreren Sprachen), bei mehreren verschiedenen keiner. Die Suche bleibt bei einer Zeile je Film.
  Kein neuer Stand: am Pi (Lauf 54) fehlt keinem Kandidaten deshalb ein Originaltitel, der anders hiesse als die
  Bezeichnung.
- *Disc-Bezeichnung ohne Artikel*: "EMPIRE_STRIKES_BACK" passt zu "Star Wars – The Empire Strikes Back"
  (`gleicheBezeichnung`: Artikel the, a, an, der, die, das, ein, eine am Anfang beider Seiten weg, Rest mindestens
  zwei Woerter und acht Zeichen). Nur fuer Disc-Titel und -Bezeichnungen; Titel untereinander vergleicht der
  Server weiter mit Artikel.
- *Kurzfilme*: Big Buck Bunny (Q282456) und Sol Levante (Q90691447) sind bei Wikidata nur "animierter Kurzfilm"
  (Q17517379) bzw. "Anime-Kurzfilm" (Q117209498), nicht "Kurzfilm"; ohne diese Typen fand der Abgleich keinen
  Kandidaten (Lauf 53).

**Laufzeit mit mehreren Werten und anderer Fassung** (Server-Sitzung 59, Owner 13.11.2026, Stand des Abgleichs 11;
nach dem Einspielen gleicht der Server jeden Titel einmal neu ab, die Antworten von Wikidata kommen meist aus dem
Zwischenspeicher):

- *(a) Alle Werte von P2047*: Wikidata fuehrt bei manchen Filmen mehrere Laufzeiten, meist ohne Qualifikator (Kino-
  und laengere Fassung; Blade Runner 112 und 116 min, Return of the Jedi 130 und 134, Herr der Ringe drei). Die
  Zeilen kamen schon immer, gelesen wurde der erste. Jetzt traegt der Kandidat alle (`dauern`, nur bei mehreren),
  und Punkte, Gruende und Laufzeit-Beleg vergleichen mit der ersten passenden, sonst der naechsten; die wird auch
  `laufzeit_soll`. Die Laufzeit von TMDB (`dauer`) zaehlt daneben weiter.
- *(b) Andere Fassung*: laeuft die Datei mehr als 3 Minuten, aber hoechstens 8 % laenger als die naechste Laufzeit,
  und stuetzt ein zweiter Beleg das Werk, ist der Laufzeit-Beleg neutral (`passt: null`) mit `hinweis_code`
  `laufzeit_andere_fassung` (Werte `minuten`, `prozent`) statt `passt: false`. Zweiter Beleg heisst: der Titel des
  Kandidaten passt, das Jahr widerspricht nicht, und dazu die Pruefsumme der Bestandsliste (`disc_id`), Titel und
  Jahr der Bestandsliste (der Titelbeleg vergleicht mit dem Bestand, dessen Jahr hoechstens eins daneben) oder die
  Bezeichnung der Disc (`disc_titel` passt). Kuerzer als Wikidata, mehr als 8 % laenger oder ohne zweiten Beleg
  bleibt `passt: false`, die Laufzeit sagt also gegen Namensvettern weiter etwas.
- Nachgestellt aus der Kopie des Pi-Katalogs (`AbgleichLaufzeitTests`): von den 30 `vorschlag_unpassend` passen 6
  ueber (a) (Blade Runner, Return of the Jedi, Der Hobbit, je MKV und Abbild), 10 werden Hinweis (b) (Star Wars I,
  IV, V je zweimal, Mad Max, Savages mit 7,8 %, Shaun of the Dead, World War Z), 14 bleiben unpassend (Deadpool 2
  Super Duper Cut mit 12,6 %, Dune, die sieben Herr-der-Ringe-Discs, die je nur einen Teil tragen, The Purge und
  Vendetta kuerzer, Fight Club und Sex and the City als falsche Doppel).

**Teil-Discs als Summe und Fassungswort** (Server-Sitzung 65, Owner 16.11.2026, Stand des Abgleichs 14; nach dem
Einspielen gleicht der Server jeden Titel einmal neu ab, Wikidata meist aus dem Zwischenspeicher):

- *Teile einer Fassung*: Filme, deren Dateinamen sich nur in einer Teil-Angabe am Ende unterscheiden (`disc1`/`disc2`,
  `Disc 1`, `Teil 2`, `Part A`, `CD-2`, `DVD 1`; Teile 1 bis 9 oder a bis d) und die denselben Titel und dasselbe Jahr
  tragen, sind Teile einer Fassung (`Abgleich.teilAngabe`, `Katalog.teilGruppen`). Je Teil zaehlt die erste Datei (MKV
  und Abbild desselben Teils nur einmal), erst ab zwei verschiedenen Teilen. Passt die Datei allein nicht, vergleicht der
  Laufzeit-Beleg die Summe aller Teile; passt sie, ist der Beleg `passt: true` mit `hinweis_code` `laufzeit_teile`
  (`teile`, `minuten`), `wert` bleibt die Laufzeit der Datei, `vergleich_wert` und `laufzeit_soll` die der ganzen Fassung.
  Ist die Summe laenger, gelten fuer sie die Regeln der anderen Fassung. Punkte und Gruende der Kandidaten sehen die
  Summe ebenso. Die Summe steht im Stand des Abgleichs: kommt ein Teil dazu oder geht einer, gleicht der Server die
  Teile neu ab. Die Teile bleiben eigene Titel (ein Titel mit Teil-Fassungen, die nacheinander spielen, waere eine
  Protokollfrage). Am Pi: die sechs Herr-der-Ringe-Discs (je zwei PAL-DVDs der Extended Edition) passen auf 9 bis 22 s.
- *Fassungswort*: steht im Titel oder Dateinamen ein Wort fuer eine laengere Fassung (Extended, Director's Cut, Super
  Duper Cut, Langfassung, Unrated, Uncut, Final Cut, Ultimate Cut/Edition, Special Edition, erweiterte Fassung, Redux;
  `Abgleich.fassungsWoerter`), gilt fuer den Hinweis `laufzeit_andere_fassung` 25 % statt 8 %. Der zweite Beleg bleibt
  noetig. Traegt das Wort den Hinweis (mehr als 8 %), nennt `hinweis_werte.fassung` es. Am Pi: Deadpool 2 Super Duper
  Cut (12,6 %).
- Erwartet am Pi nach dem Einspielen: `vorschlag_unpassend` 13 -> 6 (die sechs Discs und tit-40 werden passend bzw.
  Hinweis; bleiben Fight Club und Sex and the City bis zur Doppel-Reparatur, Dune 1984, Purge, Vendetta zweimal).
  Tests: `AbgleichTeileTests`.

Zwischenspeicher `abgleich.sqlite` im Datenverzeichnis: Antworten 30 Tage, Fehlschlaege 1 Tag,
Bilder 180 Tage in `bilder/`. Takt: Wikidata eine Abfrage je Sekunde, TMDB 10 je Sekunde, Bilder 5;
nach `429`/`502`/`503`/`504` wartet der Server `Retry-After` (sonst 10 s) ab (hoechstens zwei neue Versuche) und verdoppelt den
Abstand fuer diesen Rechner (bis 8-fach).
Ein Zeitlimit (SPARQL 65 s) ueberspringt den Titel; nach drei Fehlern in Folge endet der Lauf, der
naechste macht weiter. Eigener HTTP-Client auf swift-nio und swift-nio-ssl (keine weitere
Bibliothek), Zertifikate gegen die Wurzeln des Systems, `User-Agent: Cinevia/<version>
(Medienserver; <abgleichKontakt>) swift-nio/2` nach der Wikimedia-Richtlinie (Kontakt aus der
Konfiguration, ohne Angabe https://github.com/cinevia-app/cinevia). Eine 200-Antwort zaehlt nur mit
vollstaendigem JSON (und passender `Content-Length`): sonst bis zu zwei neue Versuche mit Pause,
danach ein Fehler mit Status, Content-Type, Laenge und Koerperanfang im Log, und nichts kommt in den
Zwischenspeicher; ein schon gespeicherter ungueltiger Eintrag wird neu geholt. Fehlerstatus stehen
mit dem Koerperanfang im Log ("Wikidata antwortet 403: <!DOCTYPE html>..."). Der TMDB-Schluessel steht nie im Speicherschluessel.

Am Pi (08./09.11.2026, zweite Instanz auf einer Kopie des Katalogs, `sidecars: false`, 1030 Dateien,
290 Eintraege in `bestand.csv`): 474 unberuehrte Titel in 8 s neu vorgeschlagen, Serien-Abbilder
geteilt (Dr. House, Game of Thrones, King of Queens, American Horror Story, Akte X, Ein Colt fuer
alle Faelle, Misfits, Der Tatortreiniger): 862 Titel. Abgleich ueber 859 Titel in 1,5 min mit 54
Abrufen (der Rest aus dem Zwischenspeicher): 200 von 222 Filmen und 630 von 640 Folgen mit
Wikidata-Kennung, 851 `vorschlag`, 10 `offen`, kein unpassender Titel-Beleg; 80 Titel mit
abweichender Laufzeit (meist andere Schnittfassung, z. B. Blade Runner Final Cut, Deadpool 2 Super
Duper Cut). Ohne Treffer u. a. Insidious Chapter 3, The Purge - Anarchy, Heat (1995), Control (2004),
private Aufnahmen. Poster nur fuer 6 Titel: Wikidata fuehrt Filmplakate (P3383) selten, mit
`tmdbSchluessel` kaemen sie von TMDB. MCP gegen diesen Katalog: `offene_zuordnungen`, `titel_pruefen`,
`zuordnung_setzen` (-> `vorschlag`), `zuordnung_bestaetigen` (-> `bestaetigt`, gesperrt) bestanden.

### Hintergrundbilder

Zu Poster gibt es je Titel und Serie ein Querformat-Bild fuer Detailseiten und TV-Oberflaechen:
mit `tmdbSchluessel` das TMDB-Backdrop (`w1280`), sonst Wikidata P18, wenn es mindestens 4:3 breit
ist. Ob P18 quer ist, sagt erst das Bild selbst: der Abgleich holt es dazu einmal in `bilder/` (aus dem
es spaeter auch ausgeliefert wird) und liest Breite und Hoehe aus dem Kopf (JPEG, PNG, WebP,
`Bildmasse`). Hochkant oder nicht abrufbar: kein Hintergrund, der naechste Abgleich versucht es
wieder. Gespeichert wird nur die Adresse, die taugt (Spalte `hintergrund` in `abgleich` und
`serienabgleich`), deshalb nennt `Titel.bilder.hintergrund` bzw. `Serie.hintergrund` den Pfad nur, wenn
es das Bild gibt. Eine Folge ohne eigenes erbt den Hintergrund ihrer Serie, wie beim Poster.

**Poster nur hochkant** (seit Server-Sitzung 15, docs/offen.md 60): ein Poster aus Commons (P3383, der
Rueckfall P18 und fuer Serien das Logo P154) holt der Abgleich ebenfalls einmal und nimmt es nur, wenn
es hoeher als breit ist. Ein queres P18 (Akte X und andere, 500 x 375) ist damit nur noch Hintergrund;
der Titel hat dann kein Poster, und der Client zeigt seinen eigenen Platzhalter, statt ein Querbild
hochkant zu beschneiden. TMDB-Poster sind immer hochkant. Antwortet Commons beim Abgleich nicht, bleibt
das Poster ungeprueft stehen. Der Stand des Abgleichs ist dafuer auf 7 (Titel) und 3 (Serien)
gestiegen: nach dem Update laeuft der Abgleich einmal ueber alle Titel und Serien (am Pi rund 520
Abfragen an Wikidata, die Bilder kommen meist aus `bilder/`).

**Poster aus dem Kandidatenbild** (Server-Sitzung 60, Auftrag 54 Punkt 2, Befund 17 der App): am Pi hatten 7 von
632 Titeln ein Poster, weil Wikidata selten ein Filmplakat (P3383) fuehrt und ein queres P18 oder ein Logo nach der
Regel oben kein Poster wird; am Apple TV blieben fuenf von sechs Kacheln in "Weiterschauen" leer. Hat ein Titel weder
Plakat noch Vorschaubild, liefert `GET /titel/{id}/bilder/poster` jetzt das Bild des Kandidaten der Zuordnung: der
Kandidat aus dem Abgleich mit derselben Wikidata-ID (ohne sie derselben TMDB-ID eines Films), nur bei `vorschlag` oder
`bestaetigt`, und nur, wenn er ein Bild hat (Poster, sonst Logo, wie `/titel/{id}/kandidaten/{kandidat}/bild`;
derselbe Zwischenspeicher `bilder/`). Reihenfolge: Plakat aus dem Abgleich, Poster der Serie (Folgen), Vorschaubild,
Kandidatenbild. Additiv im Protokoll:

- `Titel.bilder.poster_herkunft` und `poster_herkunft` der Titelliste (`TitelKurz`): `abgleich`, `serie`,
  `vorschaubild`, `kandidat`. Ein Client, der Kacheln hochkant beschneidet, zeigt `vorschaubild` und `kandidat` besser
  eingepasst (oft quer oder ein freigestelltes Logo). Aeltere Clients sehen nur `poster` und zeigen das Bild wie bisher
  das quere Vorschaubild.
- `Titel.bilder.hintergrund_nachweis` (`BildNachweis`, seit Server-Sitzung 66, additiv): nur neben `hintergrund`.
  Vom TMDB-Backdrop `quelle: tmdb` mit `seite` und `nennung` wie beim Poster; aus Commons der Nachweis des Kandidaten
  des Titels zu derselben Datei (Lizenz, Urheber; bei Folgen meist der Kandidat der Serie), sonst nur `quelle:
  commons` und `seite` (Dateiseite, dort steht die Lizenz). `GET /titel/{id}` fragt dafuer nichts ab.
- `Titel.bilder.poster_nachweis` (`BildNachweis`): `quelle` (`commons`, `tmdb`, `umwandler`), `seite` (Commons-
  Dateiseite), `lizenz`, `lizenz_url`, `urheber` (Klartext). Den Nachweis holt der Abgleich fuer das Bild des
  Kandidaten der Zuordnung einmal bei Commons (`imageinfo` mit `extmetadata` LicenseShortName, LicenseUrl, Artist;
  Zwischenspeicher wie die Wikidata-Antworten, 30 Tage), `GET /titel/{id}` fragt nie selbst. Stand des Abgleichs 12:
  nach dem Einspielen gleicht der Server jeden Titel einmal neu ab (Wikidata meist aus dem Zwischenspeicher, dazu je
  Titel mit Commons-Bild eine Abfrage an Commons, im Takt 0,2 s). Bis dahin steht beim Kandidatenbild nur `quelle:
  commons`. Der Nachweis aendert den `ETag` des Titels nicht (wie `poster`).

**Bildquelle bewerten** (Server-Sitzung 64, Auftrag 58 Punkt 2, Befund 19 der App): am Apple TV stand bei Shaun of the
Dead ein Messefoto als Plakat. Wikidata P18 ist "irgendein Bild zum Objekt", kein Plakat: von den 21 Bildern aus P18,
die der Pi am 15.11.2026 als Poster zeigte, waren 11 Fotos oder sachfremd (Cosplay auf einer Messe, Premiere, Festival,
Drehort, Buswerbung, Freizeitpark, Studiofuehrung, ein Bildschirmschoner bei Matrix) und 10 Plakate oder Schriftzuege.
Seit Abgleich-Stand 13 gilt am Kandidaten der Zuordnung die Reihenfolge **P3383 (Plakat), P154 (Logo), P18 nur, wenn
es zum Werk passt** (`Abgleich.bildUrteil`, `Abgleich.bewertet`):

- Der Abgleich fragt Commons zu einem Bild aus P18 nach Kategorien und Beschreibung (dieselbe Abfrage wie fuer den
  Nachweis, zwei Felder mehr; keine zusaetzliche Anfrage).
- **Foto** (`bild_foto`): eine Kategorie nennt Kamera, Flickr, Cosplay, Premiere, Festival, Messe, Drehort,
  Studiofuehrung, Museum oder Werbung (`Abgleich.fotoWoerter`). Ein Foto bleibt ein Foto, auch wenn sein Name "Poster"
  sagt.
- **Plakat**: ohne Foto-Merkmal nennen Kategorien, Dateiname oder Beschreibung ein Plakat (`poster`, `plakat`,
  `affiche`, `locandina`). Zaehlt wie P3383: hochkant wird es das Plakat (`abgleich`), sonst das Kandidatenbild.
- **Schriftzug**: sie nennen ein Logo oder Titelbild (`logo`, `title card`, ...). Gilt nur, wenn der Kandidat kein Logo
  aus P154 hat (sonst das Logo).
- **Sonst** (`bild_ohne_bezug`) und wenn Commons beim Abgleich nicht antwortet (`bild_ungeprueft`): kein Poster aus
  diesem Bild. Hat der Kandidat ein Logo (P154), zeigt der Titel das Logo (`kandidat`); sonst hat er kein Poster,
  `GET /titel/{id}/bilder/poster` antwortet `404 kein_bild`, und **`Titel.bilder.poster_grund`** nennt den Grund
  (additiv; nur ohne `poster`, nur bei `vorschlag` und `bestaetigt`). Lieber kein Poster als ein falsches: der Client
  zeigt seinen Platzhalter.
- Das Seitenverhaeltnis macht aus einem Foto kein Poster (das Messefoto war 3:4 hochkant); es entscheidet wie bisher
  nur, ob ein Plakat als `abgleich` (hochkant) oder eingepasst als `kandidat` erscheint.
- Bilder der uebrigen Kandidaten (Pruefliste, `/titel/{id}/kandidaten/{kandidat}/bild`) und der Hintergrund bleiben
  unbewertet: dort hilft das Bild beim Auswaehlen bzw. ist ein Querformat-Bild zum Werk gewollt. Serien: dieselbe Regel
  fuer das Poster der Serie (Serien-Stand 4).
- `bild_ungeprueft` bleibt bis zum naechsten Abgleich des Titels stehen (neuer Stand, geaenderte Zuordnung).
- **Am Pi nach dem naechsten Einspielen erwartet** (gerechnet an den 88 Bildern vom 15.11.): der Server gleicht jeden
  Titel einmal neu ab; `abgleich` 7 -> 4, `kandidat` 81 -> 75, **9 Titel ohne Poster mit `poster_grund`** (`bild_foto`
  5: Deadpool 2 zweimal, Monsieur Claude zweimal, World War Z; `bild_ohne_bezug` 4: Matrix Reloaded und Revolutions je
  zweimal); 7 Titel wechseln vom Foto zum Logo (Shaun of the Dead, Deadpool, Gravity, Avatar, Inception, Matrix
  zweimal). Tests: `BildurteilTests` (die Bilder des Pi als Beispiele, ganzer Weg ueber HTTP).

Der Web-Client zeigt das Poster seit Server-Sitzung 61 auf der Titelseite, `kandidat` und `vorschaubild` eingepasst
statt beschnitten, darunter den Bildnachweis (Urheber, Lizenz, Quelle mit Links); der Beispielserver liefert im
Demo-Katalog dasselbe (FilmhortMCP/LIESMICH.md). Am Pi mit 2a5276d (Lauf 56): 81 Filme mit `kandidat`, alle 81 mit
Urheber, Lizenz und Seite.

Ohne jedes Bild bei Wikidata (am Pi Running Man, Arbitrage) bleibt es bei `404 kein_poster`; Plakate gaebe es mit
`tmdbSchluessel` (docs/offen.md, Liste 61). An der Kopie des Pi-Katalogs vom 13.11. bekommen 81 Filme so ein Bild,
darunter Blade Runner 2049 (Logo), beide Dune (Logo) und Sol Levante (Titelkarte).

### Metadaten je Titel

Am Ende jedes Abgleichs holt der Server Metadaten fuer Titel mit Wikidata- oder TMDB-ID, deren Stand
fehlt oder deren IDs sich geaendert haben (Tabelle `metadaten`: Stand, Satz als JSON in de und en,
Zeitpunkt). Beim ersten Start mit dieser Tabelle betrifft das alle bestehenden Titel (einmaliger
Nachlauf), hoechstens 200 je Lauf; der naechste Lauf macht weiter.

- **Wikidata** (eine SPARQL-Abfrage je 8 Objekte, `Abgleich.metadatenSparql`; Serien mit vielen Darstellern machen die Antwort gross, 25 Objekte ergaben am Pi bis 1 MB): Genres (P136, Name
  de/en, Q-ID), Regie (P57), Besetzung (P161, hoechstens 10: Ordnungszahl P1545 bis 10 zuerst, dann mit
  Rolle als Objekt P453 (bei Serien die Hauptfiguren; Gaeste haben meist nur den Rollennamen P4633),
  dann der Rest, jeweils nach Sitelinks), Laufzeit (P2047 in Minuten), Erscheinen (P577: fruehestes taggenaues Datum, wenn es
  im fruehesten Jahr liegt, sonst nur das Jahr), Originaltitel (P1476), IMDb (P345), FSK (P1981, Stufe
  aus der Bezeichnung "FSK 12"), Originalsprache (P364/P219, ISO 639-2/B), Beschreibung de/en.
- **Folgen**: Genres, Besetzung, Regie, FSK, Sprache und Beschreibung von der Serie, soweit die Folge
  keine eigenen hat; Folgentitel und -beschreibung ueber Staffel (P179 mit P1545) und Folge (P4908
  mit P1545), Abfrage je Folge.
- **TMDB** nur mit `tmdbSchluessel`: `/movie/{id}` bzw. `/tv/{id}/season/{s}/episode/{f}` in de-DE
  und en-US fuer Handlung (`inhalt`), Bewertung, Folgentitel und -beschreibung.

Alle Abrufe gehen durch Zwischenspeicher und Takt des Abgleichs (30 Tage, Backoff bei 429/5xx);
schlaegt Wikidata fehl, speichert der Lauf nichts und der naechste versucht es erneut. Ohne IDs (etwa
nach dem Entfernen der Zuordnung) loescht er die Metadaten des Titels.

`GET /titel/{id}` liefert `metadaten` in einer Textsprache: `sprache=` (de, en, ger, eng, deu, de-DE),
sonst `Accept-Language`, sonst de; fehlt ein Text dort, kommt er aus der anderen (`Vary:
Accept-Language`). Der ETag traegt die Zeit der Metadaten und die Sprache
(`"tit-1-v3.m1762700000-en"`); `If-Match` beim Aendern der Identitaet nimmt ihn wie den ETag der
Identitaet. `GET /titel` hat nur die Kurzfassung: `genres` (Familien, siehe unten), `laufzeit`
(Metadaten, sonst `laufzeit_soll`), `jahr` (Identitaet, sonst aus dem Erscheinungsdatum).

**Genre-Familien.** Wikidata fuehrt Film- und Seriengenres getrennt und fein ("Dramaserie",
"Filmdrama", "Krimidrama"), manche ohne deutsche Bezeichnung ("fantasy television series"; am Pi
93 Genres bei 556 Titeln). Der Server fasst sie zu 18 Familien nach der Genre-Liste von TMDB zusammen
(Action, Abenteuer, Animation, Dokumentation, Drama, Familie, Fantasy, Historie, Horror, Komoedie,
Krieg, Krimi, Musik, Mystery, Romantik, Science-Fiction, Thriller, Western), Namen de/en immer in der
angefragten Sprache; Genres ohne Familie stehen unter `sonstiges` mit ihrem Namen aus Wikidata.
Zuordnung zuerst ueber die Tabelle `GenreFamilien.zuordnung` im Protokoll-Paket (Q-ID -> Familien,
auch mehrere: Actionkomoedie), sonst ueber Wortregeln auf den Namen ("horror", "komödi", "crime"
...); Seite `protokoll/genre-familien.md`. Im Detail stehen die Genres aus Wikidata (`genres`,
`genre_ids`) und die Familien (`familien` mit `id`, `name`); die Kurzfassung nennt die Familien und
danach die Genres ohne Familie. Die Familien rechnet der Server beim Aufbau der Titelliste aus den
gespeicherten Genres; eine neue Tabelle wirkt ohne neuen Abgleich.

### Pruefberichte

`GET`/`PUT /titel/{id}/pruefberichte` nach Beschreibung (protokoll-3): Tabelle `pruefbericht`, je
Fassung, Modell, Software und Version der neueste (`Pruefbericht.schluessel`), `400` bei
`Pruefbericht.widerspruch` oder fremder Fassung, danach `titel.geaendert` und neue Version des
Titels. `letzte_pruefung` im Titel ist der neueste Bericht; MCP-Werkzeug `pruefbericht_lesen`.

### Meldungen

Texte, die der Server erzeugt, haben einen stabilen Code mit Werten (`Meldung` im Protokoll-Paket,
Liste in protokoll/meldungen.md, geschrieben von `FilmhortProtokoll/scripts/meldungen.py`): neben
`detail` (Fehler) steht `detail_code`/`detail_werte`, neben `text` (Gruende, Vorschlag) `text_code`,
neben `grund` (Pruefliste, gleiche Filme) `grund_code`, neben `wert` eines Belegs aus dem Server
`wert_code`, neben `meldung` eines Auftrags `meldung_code`, in `felder[]` `meldung_code`. Der deutsche
Text bleibt und entsteht aus derselben Vorlage. Fehler ohne feinere Meldung haben `detail_code` =
`code`. Nicht dabei: Texte der MCP-Werkzeuge (lesen Modelle, nicht Clients) und Meldungen, die ein
Umwandler selbst schickt. `MeldungTests` prueft, dass jeder Code im Quelltext eine Vorlage hat.

### Suche

`GET /titel?suche=...` und MCP `titel_suchen` (seit Server-Sitzung 30 ein Baustein fuer Server und
Beispielserver: `Titelsuche` in FilmhortProtokoll). Je Titel liegt eine Normalform bereit (in der
Titelliste, mit ihr erneuert), eine Anfrage vergleicht nur.

- **Normalform:** klein, Akzente weg, Umlaute auf den Grundvokal und "ae", "oe", "ue" ebenso
  ("Müller" = "Mueller" = "Muller"), "ß" = "ss"; Satzzeichen trennen Woerter; Artikel (der, die, das,
  den, dem, des, ein..., the, a, an, le, la, les, l, un, une, el, los, las, il, lo, gli, i) fallen weg,
  solange ein anderes Wort bleibt ("Die Hard" = "hard", "Der Herr der Ringe" = "herr ringe").
- **Ein Wort trifft** ganz, als Wortanfang, als Teilwort ab drei Zeichen ("bruecke" in
  "Haengebruecke") oder mit einem Tippfehler: Abstand 1 ab vier Zeichen (Einfuegen, Loeschen, Ersetzen,
  Vertauschen zweier Nachbarn), auch gegen den Anfang eines laengeren Wortes ("termni" fuer "Terminator").
- **Zusammengeschrieben** (Server-Sitzung 33): die ganze Anfrage ohne Leerzeichen (Jahr und Folge als Filter
  vorher heraus) gegen Titel, Originaltitel und Serie ohne Leerzeichen, mit allen Artikeln und ohne den
  vorderen ("bladerunner", "bladerunner2049", "thedarkknight", "darkknight", "herrderringe", umgekehrt
  "spider man" fuer "Spiderman"): ganz wie `titel` (bzw. Originaltitel, Serie), als Anfang wie
  `titel_anfang`, ab einer Wortgrenze ueber mindestens eine weitere ("runner2049", ab vier Zeichen) wie
  `titel_woerter`, mit einem Tippfehler ab sechs Zeichen wie `tippfehler`. Es zaehlt der bessere der beiden
  Vergleiche, bei Gleichstand der wortweise; Abkuerzungen ("br2049") nicht.
  Namen (Besetzung, Regie) ganz, als Anfang ab drei Zeichen oder mit Tippfehler; Beschreibung und
  Handlung nur ganz oder als Anfang ab drei Zeichen. Jedes Wort der Anfrage muss treffen, die Felder
  duerfen sich mischen ("matrix reeves").
- **Filter in der Anfrage:** ein Jahr (vierstellig, 1870 bis 2100), das nicht als Wort im Titel steht,
  verlangt dieses Jahr ("Running Man 1987" trifft die Fassung von 1987, nicht die von 2025, und keinen
  Titel ohne Jahr; "Blade Runner 2049" bleibt ein Titel). `s01` und `s01e02` verlangen Staffel und Folge.
- **Reihenfolge** (`treffer_grund`, Rang): ganzer Titel `titel` (0), Originaltitel (1), Serie (2);
  Titelanfang `titel_anfang` (3), dann Originaltitel (4), Serie (5); alle Woerter im Titel
  `titel_woerter` (6), Originaltitel (7), Serie mit Folgentitel (8); Teilwort `titel_teilwort` (9 bis 11);
  `besetzung` (12), `regie` (13); `tippfehler` (14); Name mit Tippfehler (17); `inhalt` (18). Bei
  gleichem Rang kurze Titel vor langen (Anteil der Anfrage an den Woertern des Feldes), dann die
  Katalogreihenfolge, Folgen derselben Serie nach Staffel und Folge. Nur ein Jahr oder eine Folge als
  Anfrage: `jahr`. `relevanz` (0 bis 1) faellt mit dem Rang. `sortierung=` ersetzt die Reihenfolge.
- **Schnell:** Woerter als Bytes mit einer Zeichenmaske (Teilwort und Tippfehler nur, wenn die Zeichen
  passen koennen), Abstand 1 linear statt als Matrix, Namen und Texte sortiert mit Binaersuche; ein Wort,
  das nirgends trifft, beendet den Vergleich des Titels.

Ohne `suche` sortiert der Server nach Titel ohne Artikel, dann nach Jahr. Der Cursor (`weiter`, `nach`)
ist undurchsichtig.

Filter (alle zusammen): `genre=` (Familie als ID oder Name de/en, sonst Q-ID oder Name eines
Genres aus Wikidata; `sonstiges` trifft Titel mit einem Genre ohne Familie), `jahr_von=`/`jahr_bis=` (vierstellig, Titel
ohne Jahr fallen heraus), `fsk=` (0, 6, 12, 16, 18: nur Titel mit bekannter FSK bis dahin),
`sortierung=` `name`, `jahr`, `hinzugefuegt`, `laufzeit`, mit `-` absteigend (ersetzt die
Relevanzreihenfolge; Titel ohne Wert stehen hinten), `sprache=` fuer die Genre-Namen. Falsche Werte:
`400` mit `jahr_zahl`, `jahr_reihenfolge`, `fsk_stufe`, `sortierung_wert`, `textsprache`.
`GET /genres` zaehlt die Titel je Familie (ein Titel einmal je Familie), haeufigste zuerst,
`sonstiges` zuletzt, und nennt je Familie in `genres` die Wikidata-Genres darin mit ihrer Zahl.

### Einlesen schonen

Server-Sitzung 36 (Auftrag 30 Punkt 3). Ein Stream hat Vorrang vor allem, was der Server im Hintergrund liest:
Technik beim Einlesen, Kopfsummen (Umzug erkennen), Pruefsummen beim Scan und die taegliche Sicherung.

**Was ein voller Durchlauf kostet.** Am Pi (4 Kerne, RAID aus drehenden Platten, `/mnt/raid`, 683 Dateien in
141 Ordnern; nur aus dem Log, Server unter `/tmp`):

| Lauf | Dateien mit Technik | Dauer | gedrosselt (alte Pause je Datei) |
|---|---|---|---|
| 09.11. 21:51 (Neulesen nach Aktualisierung, kein Stream) | 235 | 33 s | 0 |
| 09.11. 22:31 (Neulesen, Stream lief) | 122 | 55 s | 29 |
| 10.11. 15:37 (Neulesen, Stream lief) | 146 | 405 s | 26 |
| jeder Start seit 10.11. (nichts geaendert) | 0 | 0 s | 0 |
| Beobachter nach 60 s Ruhe, eine neue Datei (10.11. 21:15 bis 21:23) | 1 | 0 bis 1 s (mit Kopfsumme) | 1 |

**Ein Lauf ohne Aenderung schreibt nichts** (Server-Sitzung 42). Vorher merkte jeder Lauf an jeder Zeile der
Tabelle `datei`, dass er die Datei gesehen hat (`gesehen`; daran haengen das Loeschen, die Doppel und die
Umzuege), und schrieb damit alle zehn Minuten die ganze Tabelle neu: 40 KiB je Lauf bei 123 Dateien. Jetzt
vergleicht er zuerst (`Katalog.einlesenUnveraendert`): steht jede gefundene Datei mit Groesse, Zeit und Knoten
schon so da, bleiben fehlende Dateien fehlend (Sidecar noch da), gibt es keinen Umzug und keine Zeile einer
entfernten Quelle, dann endet der Lauf ohne Transaktion. `zuletzt_gesehen` der Speicherorte nennt trotzdem den
letzten Lauf (aus dem Speicher, je Quelle). Im Zweifel laeuft das Einlesen wie immer. Test
`einlesenOhneAenderungSchreibtNichts`; betrieb.md "Was der Pi schreibt".

Ein Lauf ohne Aenderung ist also nur `stat` je Datei (unter einer Sekunde fuer 683 Dateien); teuer ist allein das
Lesen der Technik, und das vor allem bei Abbildern: viele kleine Zugriffe quer durch die Datei (UDF, MPLS, CLPI, der
Anfang des ersten Clips bzw. VOBs), auf einer drehenden Platte also Kopfbewegungen. Lokal (Mac, SSD, Debug-Bau,
`FILMHORT_MESSEN=1 swift test --filter EinlesenKostenTests`, Testmedien und zwei Abbilder als APFS-Klon):

| Datei | Groesse | Zugriffe | gelesen | Zeit (SSD) | Wartezeit bei Stream (gerechnet) |
|---|---|---|---|---|---|
| Blu-ray-Abbild (`the-loved-ones.img`) | 20 GB | 180 | 8,3 MiB | 9 ms | 7,9 s |
| DVD-Abbild (`gattaca.img`) | 4,2 GB | 27 | 8,2 MiB | 8 ms | 1,5 s |
| M2TS (Testmedien) | 8 MB | 2 | 8 MiB | 6 ms | 0,8 bis 0,9 s |
| MKV (Testmedien, 2 bis 16 MB) | | 1 | 64 KiB | unter 1 ms | 0 |

Einlesen aller 8 Dateien 0,08 s (dazu Kopfsummen: 16 MiB in 16 Zugriffen), ein zweiter Lauf ohne Aenderung
0,001 s; SHA-256 im Release-Bau 307 MiB/s (4 GB in 13 s, SSD). Auf der Platte des Pi kostet jeder Zugriff eine
Kopfbewegung (um 10 ms): ein Blu-ray-Abbild also knapp 2 s reine Plattenzeit, das passt zu 2,8 s je Datei im Lauf
vom 10.11. Bei der Pruefsumme begrenzt am Pi vermutlich die Platte (um 100 MB/s am Stueck), SHA-256 ist dort nicht
gemessen; 1 TB dauert so knapp drei Stunden, waehrend eines Streams mit 8 MiB/s gut 34 Stunden (darum gehoert der Scan mit Pruefsummen ins
Nachtfenster).

**Entscheidung: eine Lesebremse fuer alles im Hintergrund** (`Lesebremse.swift`). Laeuft kein Stream, liest der
Server so schnell, wie die Platte kann (das Einlesen soll fertig werden). Laeuft einer (`stream_laeuft` in
`/server`: Medienanfrage in den letzten 20 s), duerfen Technik, Kopfsummen und Pruefsummen **zusammen hoechstens
8 MiB/s** belegen, und jeder Zugriff, der nicht an den vorigen derselben Datei anschliesst, kostet **512 KiB
zusaetzlich** (Kopfbewegung); ein Vorsprung von 0,25 s ist frei. Begruendung:

- Zwei Streams zu 40 Mbit/s brauchen 10 MB/s, eine UHD-Blu-ray bis 16 MB/s; eine drehende Platte liefert am Stueck
  um 100 MB/s, schafft aber nur rund 100 Zugriffe je Sekunde. 8 MiB/s und 512 KiB je Sprung lassen dem Stream
  mindestens drei Viertel der Platte, beim Lesen von Abbild-Koepfen (fast nur Spruenge) hoechstens 16 Zugriffe je
  Sekunde.
- Bis Sitzung 35 wartete das Einlesen nach jeder Datei so lange, wie das Lesen gedauert hatte (mindestens 0,2 s),
  die Pruefsumme nach jedem MiB ebenso. Das bremste eine grosse Datei erst hinterher und die Pruefsumme nur auf
  die Haelfte der Plattenrate (bei 100 MB/s also 50 MB/s neben dem Stream); der Lauf vom 10.11. 15:37 brauchte
  trotzdem 405 s.
- Eine Grenze je Art haette bei gleichzeitigem Einlesen und Pruefsummen-Scan die doppelte Last erlaubt; darum ein
  Eimer fuer alle. Die Rate ist fest (keine Einstellung): der Zielkunde stellt so etwas nicht ein, und ohne Stream
  wirkt sie nicht.
- Die **taegliche Sicherung** liest nur das Datenverzeichnis (`VACUUM INTO`, einige MB) und wartet, solange ein Stream
  laeuft, hoechstens 3 Stunden (Log "Sicherung wartet: ein Stream laeuft: GET /dateien/{…}/… dat-n von <Adresse>",
  danach "Sicherung nach n min Aufschub (zuletzt: …)"; genannt ist die Anfrage, die zuletzt als Stream zaehlte. Auch
  der Umwandler zaehlt, wenn er nachts eine Bildspur holt: liefen die Untertitel um 03:30 noch, beginnt die Sicherung
  nach dem laufenden Auftrag).
- Die Umwandlung hat ihre eigenen Regeln (Nachtfenster, `umwandlungen_je_tag`) und laeuft im Umwandler, nicht hier.

Zu sehen in `GET /metrics` (Recht `messen`): `filmhort_einlesen_laeufe_total`, `filmhort_einlesen_sekunden_total`,
`filmhort_einlesen_letzter_lauf_sekunden` (mit `_technik_dateien`, `_gebremst_dateien`),
`filmhort_einlesen_laeuft_sekunden` (laeuft gerade einer, seit wann), `filmhort_hintergrund_gelesen_bytes_total{art}`,
`filmhort_hintergrund_zugriffe_total{art}` und `filmhort_hintergrund_gewartet_sekunden_total`; im Log "Einlesen
gedrosselt (Stream laeuft): n Dateien mit Pause, s s gewartet". Tests: `LesebremseTests` (Rate, Suchkosten,
Vorlauf, Ende des Streams, fortlaufendes Lesen, Einlesen mit und ohne Stream, Metriken, Aufschub der Sicherung).

**Defekte Dateien nur einmal** (Server-Sitzung 37, gefunden im Soak mit neuer Datei): Eine Datei, deren Kopf nicht
lesbar ist (abgebrochener Download, halbe Kopie), bekam nie einen `technik_stand` und stand darum bei *jedem*
Einlesen wieder in `technikOffen`, ueber alle Quellen. Der Beobachter-Lauf fuer eine einzige neue Datei las so im
Probe-Soak 2001 Dateien (1997 davon unter Stream gedrosselt, 133 s, die neue Datei kam erst nach 195 s an). Jetzt
merkt sich der Katalog den Stand (`groesse-geaendert`) des Fehlversuchs: gleicher Stand, kein neuer Versuch bis zum
naechsten Start; aendert sich die Datei (Kopie fertig), wird sie sofort wieder gelesen. Im Speicher, nicht in der
Datenbank: ein Neustart (auch nach einer Aktualisierung mit besserem Leser) versucht alle einmal. Test
`KatalogTests.defekteDateiNurEinmalJeStand`.

**Absturz durch die Stream-Frage** (Server-Sitzung 37, Soak): Die Lesebremse hielt die Frage "laeuft ein Stream?"
als Closure direkt in einem `NIOLockedValueBox`. `withLockedValue { $0 }` uebergibt den Inhalt `inout`; die Closure
wurde dabei reabstrahiert und in einen weiteren Thunk gewickelt zurueckgeschrieben, bei **jedem** Aufruf von
`gelesen`, auch ohne Stream. Nach rund 36.700 Aufrufen (Technik 10.025, Kopfsummen 20.040, Pruefsummen 6.684 je
MiB) lief der Stapel beim Aufruf der Frage ueber: SIGBUS "Thread stack size exceeded due to excessive recursion",
19 Minuten in den Soak mit Pruefsummen-Scan (`pruefen/berichte/soak-server-37-lokal-absturz.md`). Behoben in
daa5cf9 (Closure in einer Klasse `Rueckruf`, ebenso der Rueckruf der Quellenverwaltung); Test
`LesebremseTests.streamFrageWaechstNichtMitJedemZugriff` stuerzt mit dem alten Stand ab (Signal 10). Betroffen
sind alle Staende seit db17d68, also auch 16c69e9 am Pi: dort droht der Absturz nach einigen zehntausend
Lesezugriffen seit dem Start (die Grenze haengt an der Stapelgroesse der Threads unter Linux/musl und ist am Pi
nicht gemessen), am ehesten bei einem Scan mit `pruefsummen` (ein Zugriff je MiB, also schon bei einigen zehn GB);
ohne systemd startet der Server danach nicht neu.

### Vorrang des Streams auch gegen fremde Last

Server-Sitzung 43 (Auftrag 37 Punkt 2). Die Lesebremse oben kannte nur den eigenen Stream. Am Pi laufen aber auch
andere Programme auf derselben Platte: im 39. Lauf ein `shasum -c` ueber eine Sicherung (Last 3,3), im 40. GitLab
(`puma`, `sidekiq`, `redis` mit `bgsave`), ein `sha256sum` ueber ein Abbild und ein `rsync` (Loadavg 4 bis 15,8, iowait
um 45 %, protokoll/abgleich.md). Zwei HLS-Clients bekamen dort zwar alles ohne Fehler, aber einzelne Segmente erst
nach 2,3 s. Was der Server selbst im Hintergrund tut, soll dann noch mehr zuruecktreten.

**Hohe Last erkennen** (Fassung von Sitzung 43, **seit Sitzung 44 ersetzt**, siehe "Lastdruck: eigene und fremde Last" unten; `Lastdruck`, `Hintergrund.swift`, nur Linux): hoch ab einer Loadavg (1 min) von **0,75 je
Kern** (am Pi 3,0) oder ab **25 % iowait** (Anteil seit der vorigen Messung aus `/proc/stat`), wieder normal erst unter
**0,5 je Kern und 10 %**. Die Hysterese haelt die Bremse ruhig, wenn die Last um eine Schwelle pendelt. Gemessen wird
beim Fragen (jeder Zugriff der Lesebremse, die Sicherung jede halbe Minute), hoechstens alle 2 s; ohne Arbeit im
Hintergrund misst niemand. Unter macOS fehlt iowait, und die Loadavg zaehlt dort anders: dort nie hoch.

**Was dann gilt:**

| | ohne Stream | Stream laeuft |
|---|---|---|
| Last normal | ungebremst | 8 MiB/s, 512 KiB je Sprung (wie bisher) |
| Last hoch | 8 MiB/s (seit Sitzung 44: **16 MiB/s**, milde Stufe) | **2 MiB/s**, 512 KiB je Sprung |

Dazu wartet die faellige **Sicherung** auch bei hoher Last ohne Stream, zusammen hoechstens 3 Stunden wie bisher
(Log "Sicherung wartet: die Last ist hoch").

**Niedrige Prioritaet je Thread** (`Hintergrund`): Technik lesen, Kopfsummen, Pruefsummen und die Sicherung laufen
auf **zwei eigenen Threads**, nicht mehr auf denen der Swift-Nebenlaeufigkeit (auf denen auch HLS-Segmente und andere
Anfragen laufen, deren Prioritaet nicht sinken darf). Jeder dieser Threads senkt beim Start seine eigene Prioritaet:
unter Linux `setpriority` auf **nice 10** und `ioprio_set` auf **best effort, Stufe 7**, unter macOS QoS `utility`.
`syscall` ist variadisch und aus Swift nicht aufrufbar, darum steht der Aufruf als kleine Funktion im vorhandenen
C-Kopf `Sources/CSQLite/shim.h` (keine neue Bibliothek). Gelingt es nicht (Container ohne Rechte), laeuft die Arbeit
mit normaler Prioritaet weiter, und Log und Metrik sagen es. Nicht auf diesen Threads: das Kopfsummen-Lesen beim
Erkennen eines Umzugs waehrend des Einlesens (je umgezogener Datei 2 MiB, synchron im Einlesen) und das Einlesen
selbst (`stat` je Datei, SQLite).

Entscheidungen (ohne Rueckfrage, begruendet):
- *Bremsen statt anhalten:* auch bei dauernd hoher Last (GitLab am Pi) muss das Einlesen fertig werden, neue Filme
  sollen erscheinen. 2 MiB/s mit Stream heissen fuer ein Blu-ray-Abbild (8,3 MiB Technik in 180 Zugriffen) rund 32 s Warten
  statt 7,9 s (gerechnet wie in der Tabelle oben); ohne Stream bleiben 8 MiB/s.
- *ioprio "best effort 7", nicht "idle":* die Klasse idle bekommt unter dauernder fremder E/A nie etwas, das Einlesen
  bliebe stehen. Die E/A-Prioritaet wirkt nur mit einem Scheduler, der sie kennt (BFQ; mq-deadline und none uebergehen
  sie); nice wirkt immer und senkt die Rechenzeit fuer SHA-256 und das Lesen der Koepfe.
- *Eigene Threads statt Task-Prioritaet:* `Task(priority: .background)` aendert unter Linux weder nice noch ioprio,
  und die gemeinsamen Threads der Nebenlaeufigkeit zu senken traefe die Streams.
- *Schwellen fest, keine Einstellung:* der Zielkunde stellt so etwas nicht ein; 0,75 je Kern heisst, dass ein Kern
  frei bleibt, 25 % iowait, dass die Platte schon spuerbar wartet.
- *Keine HLS-Vorausberechnung zu drosseln:* der Server baut HLS-Segmente nur auf Anfrage (remux je Segment, danach im
  Zwischenspeicher); es gibt keine Arbeit im Voraus, die hier haette warten koennen. Umwandeln gehoert zum Umwandler
  (Nachtfenster).

Zu sehen in `GET /metrics`: `filmhort_last_hoch` (0/1), `filmhort_last_hoch_sekunden_total`,
`filmhort_last_hoch_wechsel_total`, `filmhort_hintergrund_gewartet_last_sekunden_total` (Teil von
`filmhort_hintergrund_gewartet_sekunden_total`), `filmhort_hintergrund_zugriffe_last_total`,
`filmhort_hintergrund_threads` und `filmhort_hintergrund_prioritaet_gesenkt{art="cpu"|"io"}`. Im Log beim Start
"Hintergrund: 2 Threads mit niedriger Prioritaet (nice 10, E/A best effort 7)" und bei jedem Wechsel "Last hoch
(Loadavg 6,8 bei 4 Kernen, iowait 48,5 %): Lesen im Hintergrund gebremst, Sicherung wartet" bzw. "Last wieder normal
(...) nach n s mit hoher Last seit dem Start". Tests: `HintergrundarbeitTests` (Hysterese fuer Last und iowait,
Messabstand, macOS ohne, Bremse je nach Stream und Last, Prioritaet der Threads, Lesen und Pruefsumme dort,
Sicherung, Metriken).

### Lastdruck: eigene und fremde Last

Server-Sitzung 44 (Auftrag 38 Punkt 2). Mit der Fassung von Sitzung 43 galt die Last am Pi des Owners fast immer als
hoch: im 41. Lauf (protokoll/abgleich.md) von 13:18 bis zum Ende, vier Stunden mit einem einzigen Wechsel, obwohl
iowait zuletzt bei 2 bis 5 % lag und die Loadavg bei 2,2/1,4/1,0. Drei Gruende:
- Die **Loadavg** zaehlt unter Linux auch Prozesse, die auf E/A warten (Zustand D: GitLab, die `md`-Threads des RAID),
  und die eigenen Threads des Servers. Sie misst die Platte also ein zweites Mal (iowait tut das schon) und den Server
  selbst mit; dazu haengt sie eine Minute nach. 2,2 bei 4 Kernen lag ueber der Aus-Schwelle 0,5 je Kern.
- **iowait** galt fuer den ganzen Rechner, auch fuer die E/A des Servers: liest er selbst ein, hob er die eigene Bremse.
- Gemessen wurde nur beim Fragen; ohne Arbeit im Hintergrund fragte niemand, und `filmhort_last_hoch` blieb auf dem
  letzten Stand stehen.

**Jetzt zaehlt nur, was andere Programme tun**, jeweils ueber die Zeit seit der vorigen Messung:

| Groesse | Quelle | Bedeutung |
|---|---|---|
| fremde Rechenzeit | `/proc/stat` (belegt = alles ohne idle und iowait) minus `/proc/self/stat` (utime + stime) | Prozent aller Kerne, die andere Programme rechnen; der Umwandler zaehlt als fremd |
| eigener E/A-Anteil | `/proc/self/io` (read_bytes + write_bytes) gegen `/proc/vmstat` (pgpgin + pgpgout) | wie viel der Platten-E/A vom Server kommt; beide zaehlen beim Abschicken an die Platte, Treffer im Seitencache nicht, die Kopien eines RAID nicht doppelt |
| fremdes iowait | iowait mal (1 - eigener Anteil) | Warten auf die Platte, das andere verursachen |

Beide Werte werden **geglaettet** (exponentiell, Zeitkonstante 20 s; das Gewicht einer Messung richtet sich nach der
vergangenen Zeit, so stimmt es auch bei unregelmaessigen Messungen), damit ein einzelner Schub von zwei Sekunden nichts
umschaltet. Die Loadavg bleibt nur Auskunft (Log, `filmhort_last_loadavg`, `/server` `last`).

**Schwellen** (fest, keine Einstellung; der Zielkunde stellt so etwas nicht ein):
- *fremdes iowait an ab 25 %, aus unter 10 %:* im 40. Lauf (GitLab mit `bgsave`, `rsync`, `sha256sum`) 34 bis 48 %,
  im 41. (ruhig) 0,3 bis 5 %. Ab einem Viertel wartet die Platte spuerbar, und der Stream teilt sie mit diesen Lesern.
- *fremde Rechenzeit an ab 75 %, aus unter 50 % aller Kerne:* HLS braucht am Pi wenig (3 % im Mittel im 40. Lauf, remux
  ohne Dekodieren); eng wird es erst, wenn fast alle Kerne belegt sind. 75 % heisst am Pi: drei von vier Kernen.
- *Haltezeit 60 s, nur zurueck:* auf "normal" geht es fruehestens eine Minute nach dem letzten Wechsel; auf "hoch"
  sofort, sobald der geglaettete Wert die An-Schwelle erreicht (der Stream zuerst). Mit der Glaettung zusammen springt
  die Bremse nicht, wenn GitLab in Schueben arbeitet; eine Pause von GitLab ueber rund 20 s kann aber fuer kurze Zeit
  "normal" ergeben (Lauf 42: 18:39:37 normal bei fremdem iowait 9,8 %, 18:40:07 wieder hoch).
- Gemessen wird beim Fragen (Lesebremse, Sicherung) **und bei jedem `GET /metrics`**, hoechstens alle 2 s.

**Was dann gilt** (die Bremse nur so stark, wie ein eigener Stream es braucht):

| | ohne Stream | Stream laeuft |
|---|---|---|
| fremde Last normal | ungebremst | 8 MiB/s, 512 KiB je Sprung |
| fremde Last hoch | **16 MiB/s** (milde Stufe), 512 KiB je Sprung | **2 MiB/s**, 512 KiB je Sprung |

Ohne eigenen Stream gibt es nichts zu schuetzen ausser der Ruecksicht auf die anderen Programme: 16 MiB/s sind ein
Sechstel der Platte am Pi, ein Abbild mit 50 GB ist in 53 Minuten durchgerechnet (mit den 8 MiB/s von Sitzung 43: 1 h
46 min, und das am Pi des Owners fast immer). Laeuft ein Stream, braucht er die Platte; dann 2 MiB/s wie bisher. Eigene
Last (die Streams selbst, das eigene Einlesen) schaltet nichts mehr: der Stream ist durch die 8 MiB/s schon geschuetzt.
Die Sicherung wartet weiter bei Stream oder hoher fremder Last (hoechstens 3 h).

Zum Pi des Owners: die Platten dort laufen mit **mq-deadline** (`/sys/block/sd*/queue/scheduler`, Lauf 41). Dieser
Scheduler kennt seit Linux 5.14 die Klassen der E/A-Prioritaet (Echtzeit, best effort, idle), aber nicht die Stufen
darin; "best effort 7" wirkt dort wie jede andere best-effort-E/A. Was den Stream dort schuetzt, sind die Bremse und
nice 10.

Metriken neu: `filmhort_last_fremd_cpu_prozent`, `filmhort_last_eigen_cpu_prozent`, `filmhort_last_fremd_iowait_prozent`
(geglaettet), `filmhort_last_eigen_io_anteil_prozent` (seit der vorigen Messung); `filmhort_last_hoch` und
`_sekunden_total`, `_wechsel_total` bleiben mit derselben Bedeutung (jetzt: fremde Last). Log beim Wechsel: "Last hoch
durch andere Programme (CPU fremd 12,3 %, eigen 1,0 %, iowait fremd 30,1 % (eigen 5,0 % der E/A), Loadavg 4,2 bei 4
Kernen): Lesen im Hintergrund gebremst (ohne Stream 16 MiB/s, mit 2 MiB/s), Sicherung wartet" bzw. "Last wieder normal
(...) nach n s mit hoher Last seit dem Start". Tests in `HintergrundarbeitTests`: eigene E/A und eigene Rechenzeit
zaehlen nicht, die Loadavg schaltet nicht, Glaettung und Haltezeit, `GET /metrics` misst neu, Lesen von `/proc`.

## Auftraege und Umwandler

Der Umwandler ist ein eigenes Programm (`cinevia-umwandler dienen`, docs/umwandler.md Abschnitt 7).
Der Server dekodiert nie: Er vergibt Auftraege, nimmt Ergebnisse an und fuehrt sie als neue Fassung.

**Arten** (offene Werte von `AuftragArt`, noch nicht in der Beschreibung):

| Art | Ziel und Parameter | Standard |
|---|---|---|
| `glaetten` | `parameter.bildrate` (24 bis 120), `ziel.video`, `ziel.container` | 60 Bilder/s; HEVC; MP4 (so schreibt der Umwandler, und der Server liest daraus die Bildrate) |
| `ton_umwandeln` | `ziel.audio` (Pflicht, z. B. `eac3`, `flac`, `pcm`, `aac`), `parameter.spuren` (Spurnummern aus `technik.audio`), `parameter.kanaele` (1 bis 8) | alle DTS-, DTS-HD- und TrueHD-Spuren; MKV |
| `video_umwandeln` | nur DVD-Abbilder (`iso`, `img`) mit MPEG-2; `parameter.crf` (10 bis 30), `parameter.preset` (libx264), `parameter.nur_sekunden` (Probe, ab 10) | Haupttitel der DVD nach H.264 High, CRF 18, Preset beim Umwandler (Pi `veryfast`, Mac `medium`); MKV |

`POST /auftraege` (Recht `pflegen`) braucht `datei_id` oder `titel_id`; mit `titel_id` nimmt der
Server die erste Original-Fassung:

    {"art": "glaetten", "datei_id": "dat-7"}
    {"art": "ton_umwandeln", "titel_id": "tit-3", "ziel": {"audio": "eac3"}}

Antworten:

- `201` mit dem Auftrag; Ziel und Parameter sind aufgeloest (z. B. `parameter.spuren: [2, 4]`).
- `200` mit dem vorhandenen Auftrag, wenn schon ein gleicher offen ist; er wird nicht doppelt
  angelegt.
- `400`, wenn nichts zu tun ist (Bildrate schon erreicht, keine DTS- oder TrueHD-Spur, Video der DVD
  schon kein MPEG-2: `video_schon`), bei `video_umwandeln` auch fuer andere Dateien als DVD-Abbilder
  (`video_umwandeln_nur_dvd`) und unlesbare IFO (`dvd_unlesbar`, `dvd_titel_fehlt`).

**`video_umwandeln`** (Server-Sitzung 15). Der Server liest die IFO des Titels (die Fassung nennt ihn
in `playlist`, sonst der Haupttitel) und schreibt alles, was der Umwandler braucht, in `parameter`:

- `dvd_titel`, `dauer`, `groesse` (Bytes des Titelstroms), `norm` (`pal`, `ntsc`), `seitenverhaeltnis`
  (`4:3`, `16:9`), `bild` (`progressiv`, `zeilensprung` laut Kennzeichen, `weicher_pulldown` bei NTSC
  mit Filmbildrate), `bildrate`;
- `ton`: je Spur `strom` (Kennung im Programmstrom, AC-3 `0x80+n`, DTS `0x88+n`, LPCM `0xA0+n`, MPEG
  `0xC0+n`), `codec`, `kanaele`, `sprache`, `kommentar`;
- `untertitel`: je Spur `strom` (`0x20+n`), `sprache`, `erzwungen`; dazu `farbtabelle` (16 Farben RGB
  aus der YCrCb-Tabelle der PGC);
- `kapitel` (Sekunden) und `abschnitte`: Byte-Bereiche von `GET /dateien/{id}/titelstrom` an
  VOBU-Grenzen, etwa alle 300 s, mit `start` in Sekunden (aus der Zeitkarte, sonst an Zellgrenzen).

Der Umwandler holt den Auftrag nur mit `kann.video: ["h264"]`. Das Ergebnis heisst `<Name>.titel-N.h264.mkv`
und wird Fassung `umgewandelt` neben dem Abbild; der Server prueft beim Annehmen eine H.264-Spur.

**Folgen-DVDs** (Server-Sitzung 16). Liegen mehrere Folgen auf einer DVD, teilt der Server das Abbild
beim Einlesen in je einen Titel pro DVD-Titel (15 bis 90 min, gleiche Inhalte nur einmal) und gibt
jeder Folge eine eigene Fassung mit `playlist` = DVD-Titel. `video_umwandeln` fuer eine Folge liest
genau diesen DVD-Titel (eigene Dauer, Kapitel, Abschnitte); das Ergebnis heisst
`<Abbild>.titel-N.h264.mkv` und haengt an der Folge (`abgeleitet_von` = ihre DVD-Fassung). Fuer eine
ganze Staffel gibt es **`POST /auftraege/stapel`** (Recht `pflegen`, MCP `auftraege_anlegen`):

```json
{"art": "video_umwandeln", "serie_id": "ser-1408", "staffel": 6}
```

- genau eines von `titel_ids` (hoechstens 500) und `serie_id` (alle Folgen, mit `staffel` nur diese;
  `staffel` ohne `serie_id`: `400 staffel_ohne_serie`, beides oder keines: `400 stapel_titel_oder_serie`,
  unbekannte Serie: `404 serie_unbekannt`); `ziel` und `parameter` gelten fuer jeden Titel;
- Antwort `StapelErgebnis`: `eintraege` (je Titel der angelegte oder schon offene Auftrag, in
  Spielreihenfolge), `neu` (wie viele angelegt), `abgelehnt` (je Titel `titel_id`, `grund`,
  `grund_code`, `grund_werte`: dieselben Gruende wie beim einzelnen Anlegen, dazu `schon_umgewandelt`
  fuer Titel mit einer Fassung `umgewandelt`); `201`, wenn etwas neu ist, sonst `200`.
- Der Stapel ist kein Gegenstand: jeder Auftrag steht fuer sich in `GET /auftraege` und laesst sich
  einzeln abbrechen.

**Alle DVDs einreihen** (Server-Sitzung 18). **`POST /auftraege/einreihen`** (Recht `pflegen`, MCP
`dvds_einreihen`) legt `video_umwandeln` fuer jeden Titel mit `umwandlung: moeglich` an (DVD-Original mit
MPEG-2, keine Fassung `umgewandelt`, kein offener Auftrag), hoechstens `grenze` je Aufruf (Standard
100, hoechstens 500, sonst `400`). Der Koerper ist freiwillig:

```json
{"grenze": 250, "parameter": {"crf": 18}}
```

- Reihenfolge: zuerst Filme (angefangene, zuletzt geschaut zuerst; dann nach Jahr, neuere zuerst, ohne
  Jahr zuletzt; dann nach Titel), danach Serien (angefangene zuerst, sonst nach Jahr der fruehesten Folge
  und Name), je Serie Staffel fuer Staffel in Spielreihenfolge. Eine Staffel wird an der Grenze nicht
  geteilt (sie kommt ganz im naechsten Aufruf), ausser sie allein ist groesser als die Grenze.
- `?probe=1` (oder `"probe": true`): nur zaehlen und die Reihenfolge zeigen, nichts anlegen.
- Antwort `Einreihung`: `moeglich` (vorher), `neu`, `uebrig` (danach noch moeglich, der naechste Aufruf
  nimmt sie), `filme`, `folgen`, `dauer` (Summe der Laufzeiten in Sekunden), `titel` (je Titel
  `titel_id`, `titel`, `jahr`, Serie mit `serie_id`/`staffel`/`folge`, `auftrag_id` und `platz`),
  `abgelehnt` (wie beim Stapel; diese Titel bleiben `moeglich`), `nachtfenster` und `nachtfenster_offen`
  (wenn `umwandlungNachtfenster` gesetzt ist), `meldung` mit `meldung_code` `einreihung` bzw.
  `einreihung_probe`. `201`, wenn etwas neu ist, sonst `200`.
- `uebersprungen` (Server-Sitzung 19): warum DVD-Abbilder nicht dabei sind. Titel mit Original auf einem
  Abbild ohne `umwandlung: moeglich` (`schon_umgewandelt`, `uebersprungen_auftrag_offen` mit Auftrag und
  Status, `uebersprungen_technik_fehlt`; `video_umwandeln_nur_dvd` fuer MPEG-2 ausserhalb eines Abbilds)
  und Abbild-Dateien ohne eigenen Titel mit `quelle_id` und `pfad`: `uebersprungen_gleiche_datei`
  (Hardlink oder gleicher Inhalt, gezaehlt beim anderen Pfad), `uebersprungen_nicht_gelesen` und
  `uebersprungen_abbild_fehlt` (nur die Sidecar liegt noch da, `folgen` aus ihr). Die Vorschau erklaert so
  den Abstand zwischen der Zahl der Abbilder im Ordner und `moeglich`.
- Die Auftraege sind gewoehnliche Auftraege: sie warten auf einen Umwandler und das Nachtfenster und
  lassen sich einzeln abbrechen. Das Anlegen liest je Titel die IFO (Parameter, Abschnitte); bei 250
  Titeln dauert der Aufruf entsprechend.

**Warteschlange.** `GET /auftraege` nennt bei wartenden Auftraegen `platz` (1 = als naechstes) und
bei laufenden `restzeit` (Sekunden, vom Umwandler gemeldet). Andere Arten gehen vor, nach Anlage.
`video_umwandeln` danach in der Reihenfolge von `umwandlungReihenfolge` in `konfiguration.json`:

- `weiterschauen` (Standard): zuerst Titel, die in einem Profil angefangen und nicht zu Ende gesehen
  sind (zuletzt gesehen zuerst), dann nach Jahr (neuere zuerst), dann nach Anlage. Folgen einer Serie
  bleiben beisammen und stehen in Spielreihenfolge (Staffel, Folge): die Serie zaehlt als angefangen,
  sobald eine ihrer Folgen gesehen oder angefangen ist (auch fertig gesehene), ihr Jahr ist das der
  fruehesten Folge. Wer Folge 3 schaut, bekommt so Folge 4 vor einem Film, nicht Folge 4 nach allen
  Filmen. Ohne Fortschritt kommen Filme vor Serien (Server-Sitzung 18, wie beim Einreihen);
- `angelegt`: nur nach Anlage.

`umwandlungNachtfenster` (z. B. `"23:00-06:30"`, Ortszeit des Servers, auch ueber Mitternacht) vergibt
`video_umwandeln` nur in diesem Fenster. Ausserhalb bleiben die Auftraege `wartet` mit der Meldung
`wartet_auf_nachtfenster` ("Wartet auf das Nachtfenster (23:00 bis 06:30)"). Laufende rechnen weiter, Ton und
Glaetten sind nicht betroffen.

**Einstellungen zur Laufzeit** (Server-Sitzung 19). `GET /einstellungen` und `PATCH /einstellungen`
(Recht `verwalten`, MCP `einstellungen_lesen`/`einstellungen_setzen`):

```json
{"umwandlung_nachtfenster": "23:00-06:30", "umwandlung_gleichzeitig": 1, "umwandlung_je_tag": 3}
```

- `umwandlung_nachtfenster` und `umwandlung_reihenfolge` wie oben; `umwandlung_gleichzeitig`: hoechstens so
  viele `video_umwandeln` laufen zugleich (ueber alle Umwandler); `umwandlung_je_tag` (bis 1.0.0-entwurf.1
  `umwandlungen_je_tag`, der alte Name gilt bis Protokoll 1.0.0 mit Kopf `Deprecation`): hoechstens so
  viele beginnen je Tag, mit Nachtfenster je Nacht (der Tag beginnt mit dem Fenster), sonst ab
  Mitternacht. Ein unterbrochener Auftrag, der schon einmal begonnen hatte, zaehlt nicht noch einmal.
  Beides gilt nur fuer `video_umwandeln`; Ton und Glaetten sind einzelne Auftraege von Hand.
- `sicherung_taeglich` ("03:30", Ortszeit): taeglich das Datenverzeichnis sichern (docs/betrieb.md 10,
  `sicherung_behalten` Staende, Standard aus); `sicherung_letzte` zeigt nur lesend die letzte seit dem Start,
  `naechste_sicherung` den naechsten Beginn (Server-Sitzung 25: eine schon vergangene Uhrzeit wird nur
  nachgeholt, wenn die Einstellung zu ihr schon galt und die letzte Sicherung fehlt oder aelter als 24 h ist).
- `sicherung_wiederhergestellt` (nur lesend, Server-Sitzung 38): `stand`, `am` und `version` aus
  `<daten>/wiederhergestellt.json`, das `cinevia-server wiederherstellen` schreibt; fehlt, wenn nie
  wiederhergestellt. Die Sicherung enthaelt seitdem auch `quellen.json`; ein fehlender Sicherungsordner
  ausserhalb des Datenverzeichnisses wird nicht angelegt (Platte nicht eingehaengt), docs/betrieb.md
  "Wenn der Pi kaputt ist".
- `sicherung_geprueft` (nur lesend, Server-Sitzung 44, auch in `GET /server` und `GET /gesundheit`): Trockenlauf der
  Wiederherstellung des neuesten Standes nach jeder Sicherung (`Sicherung+Pruefung.swift`): `wiederherstellen` in
  `.pruefen-<Stand>` im Ordner der Sicherungen, dort Pruefsummen, `quick_check` je Datenbank (geoeffnet mit
  `immutable=1`, schreibt nichts) und die Zahlen aus `stand.json` `inhalt` (Tokens, Kopplungen, Titel,
  Wiedergabestaende, Listeneintraege, Einstellungen, Quellen), danach geloescht. `ergebnis` `ok` oder `fehler`, ein
  Satz `befund` ohne Pfade und Zahlen (ohne Token lesbar), `befund_code` `pruefsumme`, `nicht_lesbar`,
  `unvollstaendig`, `schema_neuer`, `keine_sicherung` oder `fehler`. Bei `fehler` nennt `GET /gesundheit` den Grund
  `sicherung_nicht_wiederherstellbar`. Ueberlebt Neustarts in `<daten>/sicherung-geprueft.json`. Tests:
  `SicherungPruefenTests`; Pruefpunkt S75. Begruendung (taeglich, Ort des Wegwerf-Verzeichnisses) in docs/betrieb.md
  "Sicherung pruefen ohne Handarbeit".
- `einlesen` (nur lesend, Server-Sitzung 45, Auftrag 39 Punkt 2): Stand des Einlesens fuer die Fortschrittszeile des
  Web-Clients. Jedes Einlesen zaehlt (Start, Beobachter, Zeitplan, Scan), nicht nur Scan-Auftraege, die vorher die einzige
  Spur ausserhalb von Log und `/metrics` waren. Waehrend eines Laufs `laeuft_seit`, `schritt` (`dateien`, `technik`,
  `abschluss`), bei `technik` `technik_fertig` von `technik_gesamt` und `bremse` (`stream`, `last`, `stream_und_last`;
  fehlt = ungebremst, aus `Lesebremse.lage()`); danach `zuletzt`, `zuletzt_sekunden`, `zuletzt_technik`. Zahlen nur hier
  (Recht `verwalten`), `/server` bleibt ohne. Quelle `Katalog.einlesestand`, Test
  `LesebremseTests.einlesenStandWaehrendUndNachDemLauf`.
- `sicherung_ordner` und `sicherung_behalten` (Server-Sitzung 59, Owner 13.11.: Sicherung auf das RAID, 14 Staende,
  Einrichtung im Browser bietet den Ordner an): der Ordner und die Zahl der Staende, die jetzt gelten (API vor
  konfiguration.json `sicherungOrdner`/`sicherungBehalten`). Aendern: Pfad absolut ohne `.`/`..`, nur auf einem Laufwerk
  unter /srv, /mnt, /media, /run/media (macOS /Volumes), im Datenverzeichnis oder der Ordner aus konfiguration.json,
  auch nach `realpath` des Elternordners (`Sicherung.ordnerTauglich`); Elternordner muss da sein, der letzte Teil
  entsteht mit 0700, eine Probedatei (`Posix.schreibprobe`) zeigt EROFS (systemd) oder EACCES vor dem ersten Lauf.
  Staende 3 bis 90 (`Einstellungen.sicherungBehaltenBereich`). `null` = wieder konfiguration.json (nicht "aus").
  `Sicherung.taeglichStarten` liest beides vor jeder Sicherung (`Einstellungsablage.sicherungZiel`), die Platzwache
  folgt dem Ordner (`Platzwache.umlenken`). Entscheidung (15) aus Server-Sitzung 22 ("Ordner und Staende nur in konfiguration.json") ist
  damit abgeloest; der Rahmen der erlaubten Orte haelt ihren Grund fest. Tests: `SicherungOrdnerTests`.
- `untertitel_automatisch` (Standard `true`) und `untertitel_je_tag` (Standard 30, bis Server-Sitzung 64 10, Owner
  16.11.2026; `null` = ohne Grenze; Server-Sitzung 59): Untertitel nachts von selbst erkennen, siehe "Untertitel nachts von selbst" unten. `null` ist fuer
  `untertitel_automatisch` ungueltig.
- `tmdb_schluessel` (Server-Sitzung 65, Owner 16.11.2026): eigener TMDB-Schluessel des Kunden, nur schreibbar; `GET` nennt
  nur `tmdb_schluessel_gesetzt` und `herkunft.tmdb_schluessel`, Log und Audit nur "gesetzt". `null` schaltet TMDB aus,
  auch einen Schluessel aus konfiguration.json. Gilt ohne Neustart ab dem naechsten Abgleich (nach dem naechsten
  Einlesen; `Einstellungsablage.beiTmdb` -> `Abgleich.tmdbSetzen`), der Stand des Abgleichs nennt TMDB, also gleicht der
  Server jeden Titel einmal neu ab. Siehe "TMDB als optionale Einstellung" unten. Tests: `TmdbEinstellungTests`.
- Fehlende Felder bleiben, `null` schaltet aus (kein Fenster, keine Grenze), `zuruecksetzen: true`
  verwirft alle Werte aus der API. Ungueltige Werte geben `400` und aendern nichts.
- Die Werte gelten bei der naechsten Vergabe und bleiben ueber einen Neustart: der Server schreibt sie
  nach `einstellungen.json` im Datenverzeichnis, sie gehen `konfiguration.json` vor (die liegt beim
  Systemdienst unter `/etc` und ist dort nur lesbar). `herkunft` nennt je Feld `standard`,
  `konfiguration` oder `api`; beim Start steht im Log, welche Werte aus `einstellungen.json` kommen.
  Jede Aenderung steht im Log und im Audit (`einstellungen`).
- Wartende `video_umwandeln` nennen den Grund: `wartet_auf_nachtfenster`, `wartet_auf_gleichzeitig`,
  `wartet_auf_tagesgrenze`.

**Uebersicht der Warteschlange.** `GET /auftraege/uebersicht` (Recht `lesen`) fuer eine Anzeige in der
App: `anzahl` je Status (alle Arten) und `video` (nur `video_umwandeln`), `naechster_start` und
`wartet_auf` (`nachtfenster`, `gleichzeitig`, `tagesgrenze`), `heute_begonnen`, `film_sekunden` der
offenen Auftraege, `geschwindigkeit` (Sekunden Film je Sekunde Rechenzeit, Median der letzten 10
fertigen, von `begonnen` bis `beendet` mit Selbstpruefung; am Pi rund 2,7), `restzeit` (reine
Rechenzeit; laufende mit ihrer gemeldeten Restzeit), `fertig_etwa` (nachgespielt mit Nachtfenster,
Tagesgrenze und Plaetzen: `umwandlung_gleichzeitig`, sonst so viele, wie gerade laufen, mindestens
einer; laufende rechnen ueber das Fenster hinaus), `belegt` und `belegt_video` (Bytes der Ergebnisse),
`platz_geschaetzt` (Bytes je Sekunde der bisherigen Ergebnisse mal `film_sekunden`) und `frei` je
Quelle der offenen Originale. Ohne fertige Umwandlung fehlen Geschwindigkeit, Restzeit und Ende.
Laeuft eine Umwandlung (Server-Sitzung 22): `laeuft_seit` (Beginn der am laengsten laufenden) und
`naechster_fertig` (jetzt plus die kleinste gemeldete `restzeit`, sonst aus der Geschwindigkeit); die
Restzeit misst der Umwandler an den fertigen Abschnitten dieses Auftrags (docs/umwandler.md 9).
`umwandler` (Server-Sitzung 33): je Token, das in den letzten 15 Minuten abgeholt hat, `name`, `umwandler`
(Name und Version), `zuletzt`, `arten` und `fehlt`.

**Umwandler ohne ffmpeg** (Server-Sitzung 33, Liste 32 Punkt 11). Findet der Umwandler kein ffmpeg, endet er
nicht, sondern wartet und sucht alle 5 Minuten neu (Server-Sitzung 31). Seither meldet er sich dabei jedes Mal
mit `POST /auftraege/abholen` und `{"kann": {"arten": [], "video": [], "audio": []}, "fehlt": ["ffmpeg"]}`.
Der Server antwortet ohne Arten sofort `204` (kein Long Polling), merkt sich die Meldung je Token im Speicher
(15 Minuten, nach einem Neustart bis zur naechsten Meldung leer), schreibt beim Wechsel eine Warnung ins Log
("Umwandler ... meldet: ffmpeg fehlt") und nennt den Umwandler in der Uebersicht (`umwandler[].fehlt`) und in
`GET /gesundheit` den Grund `umwandler_ohne_werkzeug`. Holt er wieder mit Arten ab, ist der Grund weg (Log
"... hat wieder alle Werkzeuge"). Der Umwandler ist kein Geraet (er meldet sich mit einem Token, nicht ueber
die Kopplung); darum steht er nicht in `GET /geraete`, sondern in der Uebersicht der Warteschlange, die der
Web-Client auf der Seite "Auftraege" zeigt.
Seit Server-Sitzung 34 steht der Grund nur, wenn der Umwandler wegen des fehlenden Werkzeugs gar nichts kann
(`fehlt` und leere `arten`). Meldet er `fehlt` mit Arten (nur tesseract fehlt, Entwurf `untertitel_erkennen`,
docs/umwandler.md 11), zeigt die Uebersicht `fehlt`, `/gesundheit` bleibt `ok`, und das Log hat eine Info-Zeile
("... meldet: tesseract fehlt, er nimmt nur ..."). tesseract bleibt wie ffmpeg ein Werkzeug des Umwandlers, nie
des Servers.

**Untertitel nachts von selbst** (Server-Sitzung 59, Owner 13.11.2026; `Katalog+Untertitelplan.swift`). Bildspuren
(PGS, VobSub) erkennt der Umwandler mit tesseract zu Textspuren (`untertitel_erkennen`, docs/umwandler.md 11); die
Auftraege legt der Server seither selbst an, ohne Zutun des Nutzers:

- *Wann*: alle 5 Minuten im Fenster `umwandlung_nachtfenster`, ohne eines 01:00 bis 06:00 (Ortszeit), und nur, wenn sich
  in den letzten 15 Minuten ein Umwandler mit `untertitel_erkennen` in `kann.arten` gemeldet hat. Diese Auftraege tragen
  `parameter.automatisch: true` und werden nur im Fenster vergeben (ausserhalb `wartet_auf_nachtfenster`); von Hand
  angelegte gehen wie bisher jederzeit.
- *Wie viele*: hoechstens `untertitel_je_tag` je Nacht (Standard 30, ab Beginn des Fensters gezaehlt, `null` = ohne
  Grenze, dann hoechstens 50 je Schritt). Ein- und ausschalten mit `untertitel_automatisch` (Standard an); beides in
  `GET/PATCH /einstellungen`, MCP `einstellungen_setzen`, im Web-Client unter Einstellungen und in `konfiguration.json`
  (`untertitelAutomatisch`, `untertitelJeTag`).
- *Welche Spuren*: Fassungen, die selbst eine Datei sind (nicht in einem Abbild), je Sprache aus `untertitelSprachen`
  (nur `konfiguration.json`, Standard `["ger", "eng"]`) die erste Bildspur, die weder erzwungen noch fuer Hoergeschaedigte
  ist. Keine, wenn es in der Sprache schon eine Textspur gibt (eingebettet oder als Datei daneben, auch eine erkannte),
  und nie zweimal: gibt es fuer Fassung und Spur schon einen Auftrag, gleich mit welchem Ausgang (auch abgebrochen oder
  gescheitert), legt der Server keinen neuen an.
- *Zwangsuntertitel* (Server-Sitzung 71, Owner 26.11.2026; `Katalog+Untertitelerkennung.swift`): hat die abgelegte
  Datei bei bekannter Laufzeit (`technik.dauer`) weniger als 4 Eintraege je zwei Minuten (`Katalog.erzwungenSchwelle`),
  sind es nur Einblendungen (Schilder, fremdsprachige Stellen): der Server legt sie als `<film>.<sprache>.forced.ocr.vtt`
  ab (die Spur heisst dann "erzwungen", im HLS `FORCED=YES`), vermerkt `ergebnis: {erzwungen: true, eintraege: n}` am
  Auftrag (sonst `erzwungen: false`; ohne Laufzeit nie erzwungen) und schreibt ins Log "Untertitel erkannt fuer auf-.. ...
  nach ... (erzwungen: 7 Eintraege in 97 min)". Erzwungene Textspuren (eingebettet oder daneben) versorgen eine Sprache
  nicht; ist die erste Bildspur als erzwungen abgelegt, ist die zweite Bildspur der Sprache dran (weder erzwungen noch
  SDH), hoechstens diese eine weitere je Sprache und Fassung. Am Pi lag die Luecke zwischen 1,43 und 9,14 Eintraegen je
  zwei Minuten (259 Spuren, docs/offen.md). Vorhandene Dateien benennt `cinevia-server untertitel nachziehen [--ausfuehren]` um
  (`Katalog+Untertitelnachzug.swift`, nur fertige Auftraege ohne `ergebnis`, Ausfuehren nur bei gestopptem Server wegen
  der Sperre; docs/betrieb.md "Zwangsuntertitel").
- *Reihenfolge*: zuerst der Sehverlauf (Titel mit Fortschritt in irgendeinem Profil, zuletzt geschaut zuerst; die Folgen
  einer angefangenen Serie in Spielreihenfolge), dann die Merkliste (zuletzt gemerkt zuerst), dann alles (neuere zuerst).
- Log "Untertitel nachts: n Auftraege angelegt (auf-.. dat-.. Spur n ger, ...)" und Audit `untertitel_automatisch`; beim
  Start "Untertitel nachts: an, Sprachen ger, eng, Fenster 01:00-06:00". Tests: `UntertitelplanTests`.

**Vorschaubilder** (Server-Sitzung 22). Auftrag `vorschaubild` (`POST /auftraege` mit `titel_id` eines
DVD-Titels; andere: `400 vorschaubild_nur_dvd`): der Server liest den DVD-Titel wie bei
`video_umwandeln` und nennt in `parameter` `sekunde` (10 % der Laufzeit), den Byte-Bereich des Titelstroms
dort (`von`, `bis`, 4 MiB, im Abschnitt anteilig) und `breite` (600); seit Sitzung 23 dazu `stellen` mit
denselben Angaben fuer 10, 15, 20 und 25 %. Der Umwandler schneidet Balken weg und nimmt die erste Stelle,
die nicht zu dunkel ist (docs/umwandler.md 10); welche, sagt er mit `?sekunde=` beim Abliefern, der Server
legt sie zum Bild ab (Log "Vorschaubild fuer auf-n ...: n Bytes bei 919.5 s"). Vergeben wird er ohne Nachtfenster
und Tagesgrenze, vor den `video_umwandeln` in der Schlange, nur an Umwandler mit `vorschaubild` in
`kann.arten` (ohne `arten` nicht; aeltere Umwandler holen ihn also nicht). Ergebnis: `PUT
/auftraege/{id}/ergebnis` mit `Content-Type: image/jpeg` (bis 2 MiB, Kopf mit SOF, hoechstens 1920 Pixel
je Seite, sonst `400 bild_ungueltig`); der Server legt das Bild in die Tabelle `vorschaubild` des
Katalogs (Sicherung nimmt es mit), schliesst den Auftrag ab und antwortet mit ihm. Danach liefert `GET
/titel/{id}/bilder/poster` das Bild, wenn der Abgleich kein Poster hat oder dessen Quelle keins liefert
(auch bei nicht erreichbarer Quelle statt `503`); `Titel.bilder.poster` und `poster` der Titelliste nennen
den Pfad. Kommt spaeter ein Poster aus Wikidata/TMDB, geht es vor. `POST /auftraege/einreihen` mit
`"vorschaubilder": true` (MCP `dvds_einreihen` ebenso) legt zusaetzlich fuer jeden DVD-Titel ohne Poster,
ohne Vorschaubild und ohne offenen `vorschaubild` einen an, unabhaengig von `grenze`; `vorschaubilder` in
der Antwort zaehlt sie (bei `probe` die moeglichen), Ablehnungen stehen in `abgelehnt`. Der Export
(Format 4) traegt die Bilder nicht; nach einem Import auf einem zweiten Server reiht man sie neu ein.

**Standbilder als Hintergrund** (Server-Sitzung 73, Auftrag 67 Punkt 1; docs/umwandler.md 12). Die neue Oberflaeche der
App lebt von grossen Querformat-Bildern. Hat ein Titel aus dem Abgleich (TMDB-Backdrop, Wikidata P18 quer, auch nicht
ueber seine Serie) keinen Hintergrund, zieht der Umwandler ein Standbild aus der eigenen Fassung (Auftrag
`hintergrundbild`); `GET /titel/{id}/bilder/hintergrund` liefert es (auch, wenn die Quelle des Abgleichs nicht
erreichbar ist), `Titel.bilder.hintergrund_herkunft` und `hintergrund_herkunft` der Titelliste nennen `standbild`,
`hintergrund_nachweis` `quelle: umwandler`. Kommt spaeter ein Hintergrund aus dem Abgleich, geht er vor.

- *Fassung*: mit nur `titel_id` die mit dem besten Bild, 4K (ueber 1100 Zeilen) vor Blu-ray/HD vor DVD, dann die
  breitere (`Katalog.hintergrundRang`). Moeglich sind MKV, M2TS/TS, MPEG-PS, Blu-ray- und DVD-Abbilder; nicht MP4 (der
  Kopf liegt oft am Ende) und nicht Dolby Vision 5 ohne HDR10-Basis (Farben). Sonst `400 hintergrundbild_nicht_moeglich`.
- *Parameter* (der Server dekodiert nichts, ffmpeg bleibt beim Umwandler): `quelle` (`/dateien/{id}/stream`, bei
  Abbildern `/titelstrom`), `format`, `stellen` bei 15, 25, ..., 75 % der Laufzeit mit je `von`/`bis` (4K 16 MiB, HD 10,
  DVD 4). Bei MKV beginnt jeder Bereich an einem Cluster aus den Cues (`Matroska.marken` der Videospur) und `kopf`
  nennt die Datei bis zum ersten Cluster (hoechstens 32 MiB): Kopf und Bereich hintereinander sind eine lesbare MKV.
  Bei Transportstroemen und MPEG-PS anteilig zur Groesse (auf 6144 Byte), bei DVD-Abbildern wie beim Vorschaubild ueber
  die Abschnitte des Titels. Dazu `breite` 1920, `hdr` (`pq` fuer HDR10, HDR10+, DV 7/8; `hlg`), `quelle_breite`,
  `quelle_hoehe`, `dauer`.
- *Ergebnis*: `PUT /auftraege/{id}/ergebnis` mit `image/jpeg`, hoechstens 4 MiB und 1920 breit, quer (sonst `400
  bild_nicht_quer`); Tabelle `hintergrundbild` des Katalogs (Titel, Bild, Masse, Sekunde, Auftrag, Fassung), ein
  neues ersetzt das alte. `Location` zeigt auf `/titel/{id}/bilder/hintergrund`, die Meldung lautet "Standbild 1920x800".
- *Nachts von selbst* (`hintergrundPlanen`, alle 5 Minuten mit dem Planer der Untertitel): im Fenster der Untertitel
  (`umwandlung_nachtfenster`, ohne eines 01:00 bis 06:00), nur wenn sich in 15 Minuten ein Umwandler mit
  `hintergrundbild` gemeldet hat, hoechstens 30 je Nacht und 10 wartende zugleich, in der Reihenfolge der Untertitel
  (Sehverlauf, Merkliste, Rest); nie zweimal fuer denselben Titel (auch ein gescheiterter kommt nicht von selbst
  wieder; von Hand neu anlegen geht). Folgen einer Serie mit Hintergrund nicht. Titel, deren Fassung beim Anlegen nicht
  geht (MKV ohne Cues), merkt sich der Server bis zum Neustart (Log "Standbild fuer tit-.. nicht moeglich: ...").
  Selbst angelegte tragen `parameter.automatisch: true` und werden nur im Fenster vergeben; Log "Standbilder nachts: n
  Auftraege angelegt (...)", Audit `hintergrund_automatisch`.
- Lokal mit drei Blu-ray-MKVs (Blade Runner 2049, Dune, Mad Max, je 1080p 2,39:1) je 8 bis 12 s am Mac: alle drei ohne
  Balken (1920x796/800); dunkle Stellen und ein grau dekodiertes Bild verworfen. Tests: `HintergrundbildTests`
  (Server), `HintergrundbildUmwandlerTests`.

**Freigabe der Standbilder** (Server-Sitzung 73, Auftrag 68 Punkt 2; Owner-Entscheidung 11.12.2026: Standbilder erst
nach Ansicht zeigen, Anlass eine Nacktszene in Blade Runner 2049). Ein Standbild vom Umwandler ist `ungeprueft`
(Spalte `freigabe` der Tabelle `hintergrundbild`); solange zeigen es weder `/titel/{id}/bilder/hintergrund` noch
`Titel.bilder` oder die Titelliste, dort gilt der bisherige Rueckfall (kein Hintergrund). Mit Recht `verwalten`:

- `GET /standbilder` (MCP `standbilder_offen`): die ungeprueften, aelteste zuerst, je Titel `bild`
  (`/api/v1/standbilder/{id}/bild`, das JPEG auch vor der Freigabe), Masse, `sekunde`, `auftrag_id`, `verworfen`;
  `?freigabe=alle` auch die freigegebenen. `freigabe_noetig` nennt die Einstellung.
- `POST /standbilder/{id}/freigeben` (MCP `standbild_freigeben`): ab jetzt sichtbar; idempotent. Audit
  `standbild_freigegeben`, Log "Standbild tit-.. freigegeben".
- `POST /standbilder/{id}/verwerfen` (MCP `standbild_verwerfen`): Bild weg, Stelle in `hintergrund_verworfen`, neuer
  Auftrag `hintergrundbild` von Hand (also sofort vergeben, nicht nur nachts). Er nimmt dichtere Stellen (alle 5 %
  zwischen 15 und 75 %) und laesst alle weg, die naeher als 30 s an einer verworfenen liegen; geht keine mehr, fehlt
  `auftrag` und `grund` sagt warum. Audit `standbild_verworfen`. Der Nacht-Planer legt fuer den Titel nie wieder
  selbst einen an.
- Einstellung `standbild_freigabe` (`PATCH /einstellungen`, MCP `einstellungen_setzen`; Standard an, nur ueber die
  API): aus zeigt der Server alle Standbilder sofort, auch die ungeprueften; wieder an verbirgt sie wieder.
- Web-Client: Seite "Standbilder" (`#/standbilder`) mit einem Raster der offenen und je "Freigeben" und "Verwerfen"
  (Verwerfen mit Rueckfrage).
- Bestand: ein Standbild, das vor dieser Fassung abgelegt wurde, ist ebenfalls `ungeprueft` (am Pi gab es keins, der
  Umwandler dort ist noch alt). Tests: `HintergrundbildTests` (`ueberHTTP`, `meidetVerworfeneStellen`).

**Formate in der Titelliste** (Server-Sitzung 73, Auftrag 68 Punkt 1): `TitelKurz` nennt additiv `formate` (`uhd`,
`bluray`, `dvd`; bestes zuerst), `aufloesung` (`2160p`, `1080p`, `720p`, `576p`, `480p`) und `hdr` (Arten aller
Fassungen ohne `sdr`), damit die App Chips und Abzeichen ohne Einzelabruf zeigt. Gezaehlt werden erreichbare Fassungen
mit Video, nach der Aufloesung, nicht nach der Herkunft: ueber 1100 Zeilen oder ab 3000 breit `uhd`, ueber 600 Zeilen
oder ab 1200 breit `bluray` (eine 1080p-MKV, auch 1920x800 ohne Balken), sonst `dvd` (auch eine umgewandelte DVD). Aus
dem Speicher der Titelliste (Breite, Hoehe und HDR liest dieselbe Abfrage wie die DVD-Merkmale). Filter `GET
/titel?format=uhd` (mehrfach: eines davon) und `?hdr=true|false`, ebenso in MCP `titel_suchen`. Tests:
`FormatlisteTests`.

**Logos** (Server-Sitzung 73, Auftrag 67 Punkt 2). Bildart `logo` unter `/titel/{id}/bilder/logo` und
`/serien/{id}/bilder/logo`: der Titel-Schriftzug von TMDB (`/movie/{id}/images`, bei Folgen und Serien
`/tv/{id}/images`, `include_image_language=de,en,null`), Sprache `de`, dann `en`, dann ohne; darin die beste Bewertung,
dann die groesste Breite (`Abgleich.logoWahl`). TMDB fuehrt Logos als PNG oder SVG, beide freigestellt; ein SVG holt der
Server in der PNG-Stufe `w500`, so liefert er immer PNG. Nur mit TMDB-Schluessel und TMDB-Kennung; ohne `404 kein_bild`
wie bisher. Tabelle `logo` des Katalogs je TMDB-Eintrag (`movie`/`tv`, Adresse oder NULL, Zeitpunkt): gefuellt nach jedem
Abgleich (`logosNachholen`, bis 200 je Lauf, Eintraege ohne Logo nach 30 Tagen neu) und beim ersten Abruf des Bildes;
die Bilder selbst liegen wie die anderen in `bilder/` (180 Tage). `Titel.bilder.logo` mit `logo_nachweis` (TMDB mit
Nennung), `logo` in `TitelKurz` und `Serie`.

**Listen fuer die Startseite** (Server-Sitzung 73, Auftrag 67 Punkt 3): `TitelKurz` nennt additiv `hintergrund`,
`hintergrund_herkunft` und `logo` (fuer Querformat-Karten "Weiterschauen"; gleiche Reihenfolge wie die Detailansicht,
aus dem Speicher der Titelliste, ohne Abfrage je Titel). "Zuletzt hinzugefuegt" gab es schon: `GET
/titel?sortierung=-hinzugefuegt`. Regie und Besetzung stehen wie bisher in `Titel.metadaten` (Wikidata P57, P161);
fehlen sie dort, nimmt der Server sie seit dieser Sitzung aus den TMDB-Credits (`append_to_response=credits` am
deutschen Abruf, Regie aus der Crew, hoechstens 10 Darsteller nach `order`, bei Folgen auch Gaeste); ohne beides fehlt
das Feld.

**Ablauf fuer den Umwandler.** Er braucht ein Token mit `lesen,abspielen,umwandeln`, am Rechner:
`cinevia-server token anlegen --name "Umwandler Mac" --rechte lesen,abspielen,umwandeln`.

1. **Abholen:** `POST /auftraege/abholen` mit
   `{"kann": {"video": ["hevc"], "audio": ["eac3", "flac"], "arten": ["ton_umwandeln"]}, "frist": 600}`.
   - Der Server vergibt den aeltesten wartenden Auftrag, dessen `ziel.video` (bei `glaetten`) bzw.
     `ziel.audio` (bei `ton_umwandeln`) in `kann` steht.
   - `kann.arten` (Erweiterung des Servers, docs/offen.md 25): nur diese Arten. Ohne Angabe alle.
   - Antwort `200` mit dem Auftrag: Status `laeuft`, `bearbeiter` = Token-Name.
   - Nichts da: `204` nach bis zu 30 Sekunden. Dann sofort neu fragen.
   - Schliesst der Umwandler die Verbindung waehrend des Wartens (beendet, neu gestartet), sucht der Server fuer
     sie nicht weiter und schliesst sie auch; ein Auftrag, der in diesem Augenblick doch zugeteilt wurde, ist sofort
     wieder `wartet` ("Umwandler war nicht mehr verbunden, wartet wieder"), statt bis zum Ende der Frist als `laeuft`
     zu haengen. Weil die Verbindung waehrend des Wartens nicht gelesen wird, fragt der Server dafuer den TCP-Zustand
     ab (nur `ESTABLISHED` zaehlt; Server-Sitzung 51, `AbholenTests`).
   - **Empfang bestaetigen** (Server-Sitzung 52): Schliesst der Umwandler in denselben Millisekunden, in denen die
     Antwort rausgeht, sieht das der TCP-Zustand nicht mehr. Dafuer schickt der Umwandler beim Abholen
     `empfang_bestaetigen: true` und meldet sich sofort nach dem Empfang mit `PUT /auftraege/{id}/fortschritt`
     (`status: laeuft, fortschritt: 0, meldung: "Angenommen"`). Kommt die erste Meldung nicht binnen 5 s (gezaehlt ab
     der Vergabe; ein Zeitgeber auf der Event-Loop der Verbindung, die Bestaetigung zaehlt beim Eintreffen der
     Anfrage, nicht erst im Pool), steht der Auftrag sofort wieder auf `wartet` ("Umwandler hat den Empfang nicht
     bestaetigt, wartet wieder") und geht an den naechsten Abholer. Logzeilen: "Auftrag X an NAME (tok-N) vergeben,
     Frist 600 s, Empfangsbestaetigung binnen 5 s" und "Auftrag X: NAME (tok-N) hat den Empfang nicht in 5 s
     bestaetigt, wartet wieder und wird neu vergeben". Meldet sich der alte Umwandler doch noch (Meldung, Ergebnis,
     Verweis), bekommt er `409 auftrag_neu_vergeben` und arbeitet nicht weiter: keine doppelte Arbeit, kein zweites
     Ergebnis. Ein Auftrag mit angenommenem Ergebnis wird nie zurueckgestellt. Metrik
     `filmhort_auftraege_neu_vergeben_total{grund="nicht_bestaetigt"|"verbindung_zu"}` (zaehlt auch den Fall oben).
     Ohne das Feld (aeltere Umwandler, fremde Umwandler) bleibt alles wie bisher: der Auftrag gehoert dem Umwandler bis
     zum Ende der Frist. Nur im Speicher: nach einem Neustart des Servers gilt fuer eine ausstehende Bestaetigung die
     Frist; geht ein Zeitgeber verloren, stellt die Nachlese beim naechsten Abholen oder Auflisten den Auftrag
     zurueck. Tests `AbholenTests`, Pruefpunkt S78 (lokal, `--vergabe`).
   - `kann.arten: []` mit `fehlt` (Umwandler ohne Werkzeug): sofort `204`, oben "Umwandler ohne ffmpeg".
2. **Original holen:** `GET /dateien/{datei_id}` (Technik, Spuren) und
   `GET /dateien/{datei_id}/stream` (Range, also fortsetzbar).
3. **Fortschritt melden:** `PUT /auftraege/{id}/fortschritt` mit
   `{"status": "laeuft", "fortschritt": 0.42, "meldung": "HEVC, 61 fps"}`.
   - Spaetestens vor Ablauf von `frist` (Standard 300 s) melden; jede Meldung verlaengert sie.
   - Bleibt die Meldung aus, wird der Auftrag wieder `wartet`, und ein anderer Umwandler kann ihn
     holen. Meldungen des alten ergeben dann `409 auftrag_nicht_zugeteilt` (nach ausgebliebener
     Empfangsbestaetigung `409 auftrag_neu_vergeben`, Schritt 1).
   - Ist sein Ergebnis schon angenommen (Schritt 4) und nur `fertig` bleibt aus, wird er nach Ablauf
     der Frist `fertig` ("Ergebnis angenommen, Umwandler hat sich danach nicht mehr gemeldet"), ebenso
     bei `status: wartet` vom Umwandler. Er wird nicht noch einmal vergeben, es entsteht keine zweite
     Ergebnisdatei (Server-Sitzung 41).
   - Ueber einen Neustart des Servers behaelt ein laufender Auftrag Bearbeiter und Frist. Vor dem
     Umbenennen von `.teil` vermerkt der Server das Ziel im Auftrag; faellt er zwischen Umbenennen und
     Eintragen aus, traegt er das Ergebnis beim Start vor dem ersten Einlesen nach (Fassung, Sidecar,
     kein zweiter Titel). Lag es noch als `.teil`, bleibt es fuer den Umwandler liegen. Tests
     `NeustartTests`, Ende zu Ende `scripts/pruefe-neustart-umwandler.sh`.
4. **Ergebnis hochladen:** `PUT /auftraege/{id}/ergebnis` mit der fertigen Datei als Koerper
   (`curl -T datei.mkv`).
   - `Content-Length` ist Pflicht; `Expect: 100-continue` wird beantwortet.
   - Der Server schreibt als Strom nach `<Quelle des Originals>/.umwandlungen/<Name> [60 fps].mkv`
     bzw. `[Ton E-AC-3]`, liest den Kopf und prueft ihn: bei `glaetten` die Bildrate (±0,1), bei
     `ton_umwandeln` eine Spur im Ziel-Codec.
   - Passt es: `201` mit der neuen `Datei` (`rolle: umwandlung`, `abgeleitet_von` = Original,
     `bezeichnung` "60 fps" bzw. "Ton E-AC-3", Technik aus dem Ergebnis). Dazu die Sidecar daneben
     und das Ereignis `titel.geaendert`.
   - Passt es nicht: `400` mit Grund. Die Datei ist geloescht, der Auftrag laeuft weiter; erneut
     hochladen oder einen Fehler melden.

   **Oder als Verweis**, wenn der Umwandler die Quelle eingehaengt hat (Erweiterung des Servers,
   docs/offen.md 25): Er schreibt die Datei selbst als `<pfad>.teil` in die Quelle und schickt
   `PUT /auftraege/{id}/ergebnis` mit `Content-Type: application/json` und
   `{"pfad": "Filme/Dune (2021).eac3.mkv"}`.
   - `pfad` ist relativ zur Quelle des Originals, ohne `.` und `..`, im Ordner des Originals oder in
     `.umwandlungen/`, mit der Endung von `ziel.container`, und die Datei gibt es noch nicht.
   - Der Server prueft den Kopf von `<pfad>.teil` wie beim Hochladen, benennt um und antwortet `201`
     mit der neuen `Datei`. Passt es nicht, ist `<pfad>.teil` danach geloescht (`400`).
   - Der Scanner liest `*.teil` und Sidecars nie als Dateien.
5. **Abschliessen:** `PUT /auftraege/{id}/fortschritt` mit
   `{"status": "fertig", "ergebnis_datei_id": "dat-12"}`.
   - Oder in einem Schritt mit `{"status": "fertig", "ergebnis_pfad": "Filme/Dune (2021).eac3.mkv"}`
     (Kann-Weg aus protokoll-3): der Server nimmt `<pfad>.teil` an wie beim Verweis und schliesst
     den Auftrag ab. Fehler nennen das Feld `ergebnis_pfad`; mit einem anderen Status `400`.
   - Ohne angenommenes Ergebnis: `400`.
   - Bei einem Fehler statt dessen `{"status": "fehler", "meldung": "..."}`.

Jede Aenderung eines Auftrags ergibt `auftrag.geaendert` mit `{auftrag_id, status, fortschritt}`.
`DELETE /auftraege/{id}` (Recht `pflegen`) bricht wartende und laufende Auftraege ab.

Ergebnisse tragen `herkunft: umwandler` (Originale `original`). Ihre Sidecar nennt dazu
`datei.herkunft` und `datei.umwandlung`, wie in protokoll-3: `art`, `quelle` (Pfad des Originals in der
Quelle), `ziel`, `parameter`, `umwandler` (Name des Tokens) und `erzeugt_am`. Die Sidecar eines
Originals laesst `herkunft` weg.

Clients sehen das Ergebnis als zweite Fassung unter `GET /titel/{id}/fassungen` und waehlen selbst;
das Aushandeln kommt mit `/wiedergabe/aushandeln`.

### Begleitton (Auftrag Server 70, Erweiterung `begleitton`)

Discs (und Dateien), die in einer Sprache nur DTS, DTS-HD oder TrueHD tragen, bekommen einmal eine **Tondatei**: je
betroffene Spur E-AC-3 (640 kbit/s, 48 kHz; 5.1 bleibt 5.1, 6.1/7.1 werden 5.1, Mono und Stereo bleiben) in einer
Matroska-Datei neben dem Original. Das Bild wird nie kopiert. Owner-Entscheid 13.12.2026: alle Sprachen der Fassung,
danach automatisch fuer alle betroffenen Titel (Einstellung `begleitton_automatisch`, Vorgabe aus).

**Name:** bei Abbildern `<Abbild ohne Endung>.p<Playlist>.eac3.mka` (The Odyssey: `The Odyssey (2026).p800.eac3.mka`),
bei Dateien `<Name ohne Endung>.eac3.mka`; daneben `<Tondatei>.pruefung.json` mit der Selbstpruefung (Zahlen je Stelle
und Spur). Gibt es den Namen schon (alte, ungueltige Tondatei), kommt die Auftragskennung dazu (`….eac3.auf-12.mka`).

**Im Katalog** ist die Tondatei eine `Datei` mit `rolle: begleitton`, `herkunft: umwandler`, `abgeleitet_von` = Fassung
(`dat-…`), `art: mka`, `technik.container: mka`. Sie ist keine Fassung: der Server fuehrt sie in einer eigenen Tabelle,
ihre Kennung liegt in einem eigenen Bereich (ab `dat-1000000001`; Clients behandeln Kennungen weiter als undurchsichtig),
`GET /dateien/{id}` und `GET /dateien/{id}/stream` kennen sie. Sie erscheint **nie** in `/titel/{id}/fassungen`, in
Listen, Doppeln oder als eigener Titel. Die
Fassung fuehrt ihre Spuren in `technik.audio[]` hinter den eigenen, so:

```json
{"spur": 20001, "codec": "eac3", "kanaele": 6, "sprache": "eng", "bezeichnung": "DTS-HD MA 5.1 (Begleitton E-AC-3)",
 "datei_id": "dat-2301", "abgeleitet_von": 1}
```

- `spur`: ab **20001**, die k-te Tonspur der Tondatei ist `20000 + k` (wie `a20001` im HLS). Reihenfolge, Sprache und
  Titel der Spuren wie in der Quelle (STN bzw. Container).
- `datei_id`: die Tondatei; `GET /dateien/{datei_id}/stream` liefert sie per Range (`audio/x-matroska`).
- `abgeleitet_von`: Spurnummer der Quellspur in derselben Fassung.
- Nur **gueltige** Tondateien erscheinen: Groesse und Aenderungszeit des Originals und die Playlist sind dieselben wie
  beim Rechnen. Sonst fehlen die Spuren, der Server rechnet neu (mit `begleitton_automatisch`), die alte Datei bleibt
  liegen und gilt als verwaist (wie eine Sidecar).

**Zeitachse:** Zeit 0 der Tondatei = Zeit 0 der Fassung. Bei Abbildern ist das die Zeitachse der Playlist: je PlayItem
von IN bis OUT hintereinander, Clip-Wechsel ohne Luecke, dieselbe wie `/titelstrom` (Zeit = Summe der Laengen davor +
PTS − IN), `/kapitel` und `hls_abbild`. Bei Dateien die Zeit des Containers (MKV: 0). Die Tondatei hat **keine
Encoder-Verzoegerung**: kein `CodecDelay`, der erste Block hat Zeitstempel 0 und beginnt mit dem ersten Sample (der
Umwandler legt 1280 stille Abtastwerte vor, rechnet und laesst den ersten E-AC-3-Rahmen weg). Jeder Block ist ein
E-AC-3-Rahmen von 1536 Abtastwerten (32 ms); Laufzeit = Laufzeit der Playlist, aufgerundet auf einen Rahmen. Ein
Decoder, der mitten in der Datei beginnt (Spulen), braucht nichts weiter: E-AC-3-Rahmen sind einzeln dekodierbar.

**Aushandeln:**
- Ein Client mit `audio_eingeschraenkt` (z. B. `[dts, dtshd]`: eigener DTS-Kern-Decoder) bekommt je Sprache, fuer die es
  Begleitton gibt, die Begleitton-Spur statt der DTS-Spur: `audio[]` mit `spur: 20001`, `codec: eac3`, `datei_id` und
  `url` (`/api/v1/dateien/<tondatei>/stream?zugang=…`). Bild, Untertitel und die uebrigen Spuren kommen weiter aus dem
  Angebot selbst (Original, `abbild_inhalt`/Titelstrom). DTS-Spuren ohne Begleitton bleiben im Angebot mit der
  Einschraenkung `ton_eingeschraenkt` (`code: audio_codec`).
- Ein Client, der die Spuren des Originals voll kann (DTS-HD im Receiver, kein `audio_eingeschraenkt`), bekommt das
  Original wie bisher; die Begleitton-Spuren stehen nur dort im Angebot, wo die Sprache sonst fehlen wuerde.
- Ein Client ohne DTS bekommt die Begleitton-Spuren statt `ton_nicht_abspielbar`; damit ist eine Fassung, die nur am
  Ton scheiterte, wieder ein volles Angebot.
- HLS (`hls_remux`, `hls_abbild`): die Begleitton-Spuren sind Renditions `a20001.m3u8` usw. in derselben Gruppe wie die
  Spuren des Originals, mit Sprache und Name; die Segmente schneidet der Server aus der Tondatei an den Grenzen der
  Video-Segmente (ganze E-AC-3-Rahmen). Damit hat The Odyssey UHD ein HLS-Angebot mit Ton.

**Auftrag:** `ton_umwandeln` mit `parameter.begleitton: true`. Das ist die Vorgabe, wenn `ziel.audio` fehlt oder
`eac3` ist; `parameter.kopie: true` (oder ein anderes Ziel, etwa `flac`) verlangt die alte ganze Kopie `.eac3.mkv`.
Ohne `parameter.spuren` nimmt der Server alle DTS-, DTS-HD- und TrueHD-Spuren, deren Sprache keine gleichwertige Spur
hat (AC-3, E-AC-3, AAC, FLAC, PCM … derselben Sprache mit mindestens so vielen Kanaelen, hoechstens 6 verlangt, kein
Kommentar). Gibt es schon eine gueltige Tondatei: `400 begleitton_schon_da`. Nur Blu-ray-Playlists und Dateien, keine
DVD. Der Server fuellt beim Anlegen:
`spuren` (Nummern), `spurinfo` (je Spur Codec, Kanaele, Sprache, Bezeichnung, bei Abbildern PID), `dauer`, `quelle`
(Groesse, Aenderungszeit, Playlist zur Gueltigkeit) und bei Abbildern `teile` (je PlayItem Byte-Bereich im
`/titelstrom`, IN und OUT in 90 kHz, Beginn in der Playlist). Der Umwandler liest den Titelstrom bzw. die Datei einmal,
dekodiert voll (ffmpeg: DTS-HD MA mit XLL, DTS als Kern) und schreibt die Tondatei. Vor dem Abliefern prueft er sie:
Stellen am Anfang, bei 25/50/75 % und am Ende (je 20 s) und an jedem Clip-Wechsel (je 10 s davor und danach), je Spur
Versatz per Kreuzkorrelation (hoechstens 48 Abtastwerte), Fehlerabstand unter 2 kHz (mindestens 25 dB), Pegel
(± 0,5 dB), keine Uebersteuerung, Dauer (Playlist ± 1 Rahmen). Faellt etwas durch, gilt die Datei nicht (`fehler`,
`meldung_code: begleitton_pruefung`, hoechstens zwei Versuche); die Zusammenfassung steht in `Auftrag.ergebnis.pruefung`.
Lose Dateien nur als MKV (ihre Zeit beginnt bei 0 wie die der Tondatei; eine lose M2TS beginnt bei ihrer ersten PTS).

**Schlange** (`begleitton_automatisch`, `PATCH /einstellungen`, Vorgabe aus): jede Minute legt der Server hoechstens
einen Auftrag an (`parameter.automatisch: true`), und nur, wenn kein Begleitton-Auftrag wartet oder laeuft:

- welche: Original-Fassungen (Blu-ray-Playlist im Abbild oder MKV) mit betroffener Spur und ohne gueltige Tondatei,
  hoechstens zwei gescheiterte Versuche je Fassung (von Hand geht es weiter);
- Reihenfolge: zuletzt gesehen oder angefangen zuerst (Wiedergabestand irgendeines Profils), dann Filme, dann Folgen;
- Platz: auf der Quelle mindestens 200 GB frei, sonst steht die Schlange (`angehalten: platz`);
- Wiedergabe: laeuft ein Stream, legt der Server keinen an und vergibt keinen selbst angelegten (`angehalten:
  wiedergabe`); ein schon laufender rechnet mit `nice` und `ionice -c 3` weiter.

`GET /auftraege/uebersicht` (und MCP `auftraege_uebersicht`) fuehrt `begleitton`: `mit` von `betroffen` Fassungen
haben einen gueltigen Begleitton, `ungueltig`, Auftraege je Status, `automatisch` und `angehalten` (`aus`, `platz`,
`wiedergabe`). Der Web-Client zeigt "n von m Fassungen haben Begleitton" und den Schalter in den Einstellungen.

**Verwaist:** eine Tondatei, deren Original sich geaendert hat, deren Fassung weg ist oder die durch eine neuere
ersetzt wurde, bleibt liegen. `GET /quellen/{id}/befunde` fuehrt sie mit `grund: begleitton_verwaist`, `pfad` = die
Tondatei, `vorschlag: behalten` (`befund_begleitton_verwaist`, Werte `datei_id` und `grund`: `original_geaendert`,
`fassung_weg`, `ersetzt`); loeschen nur von Hand.

## Geraete und Steuerung

Ein Geraet entsteht beim Koppeln (`geraet_id` im `PairingErgebnis`, Faehigkeiten aus der
`PairingAnfrage`). Die App meldet geaenderte Faehigkeiten mit `PATCH /geraete/{id}`.

- **Verbunden** ist ein Geraet, solange es `GET /ereignisse` mit seinem Geraete-Token offen haelt.
  Der erste offene Strom ergibt `geraet.verbunden`, der letzte geschlossene `geraet.getrennt`;
  beides setzt `zuletzt_verbunden`.
- **Befehle** (`POST /geraete/{id}/wiedergabe`, `/befehle`, Recht `steuern`) gehen als
  `geraet.befehl` mit `{befehl_id, geraet_id, befehl}` nur an die Stroeme dieses Geraets, auch bei
  der Nachlieferung mit `Last-Event-ID`. Beim Start ist `befehl.befehl` `starten`, dazu die Felder
  aus `WiedergabeStart`; fehlt `position`, setzt der Server den gespeicherten Fortschritt ein
  (sonst 0). Ohne offenen Strom antwortet der Server sofort `409 geraet_nicht_erreichbar`.
  `202` heisst nur "zugestellt".
- **Zustand** (`PUT /geraete/{id}/zustand`) nur mit dem Token des Geraets (sonst
  `403 recht_fehlt`); ergibt `wiedergabe.zustand` mit `{geraet_id, zustand}` und steht in
  `GET /geraete/{id}`. Der Zustand lebt nur im Speicher.
- **Entkoppeln** (`DELETE /geraete/{id}`, eigenes Geraet oder `verwalten`) loescht das Geraet und
  widerruft seine Tokens; offene Stroeme des Geraets enden, die naechste Anmeldung bekommt `401`.
  Auch `DELETE /tokens/{id}` schliesst die Stroeme des Tokens.
- **Status** (R6, docs/offen.md 34): `gekoppelt`, solange das Geraet ein gueltiges Token hat, sonst
  `entkoppelt` (letztes Token widerrufen, per Befehl `token widerrufen` oder abgelaufen). Ein
  entkoppeltes Geraet bleibt in `GET /geraete` stehen, mit `steuerbar: false`, bis `DELETE
  /geraete/{id}` es entfernt. Der Status wird bei jeder Abfrage aus den Tokens gerechnet, es gibt
  keine eigene Spalte.

### Fortschritt

`PUT /fortschritt/{titel_id}` mit `{"position": 2712.4, "dauer": 6721, "datei_id": "dat-1",
"geaendert_am": "..."}` (Recht `abspielen`). Der Stand haengt am Titel; `geaendert_am` ist die Uhr des
Geraets. Ist der gespeicherte Stand juenger, `409 fortschritt_veraltet` mit dem gueltigen in
`aktuell`. Ab 92 % der Dauer `gesehen: true`, wenn der Client nichts sagt. Jede Aenderung ergibt
`fortschritt.geaendert`. `GET /fortschritt` listet zuletzt geaenderte zuerst.

**Gebuendelt geschrieben** (Server-Sitzung 42): ein Zuschauer meldet alle zehn Sekunden. Der Stand gilt sofort
(`GET /fortschritt/{titel_id}`, Ereignis, `409 fortschritt_veraltet`), in die Datenbank kommt er gesammelt:
spaetestens `fortschrittSichernSekunden` (Vorgabe 60, `0` = jeden sofort) nach dem aeltesten ausstehenden
(der Server sieht alle 15 s nach), sofort, wenn `gesehen` wechselt, vor jedem anderen Zugriff auf die Tabelle
(Liste "Weiterschauen", Serien, Export, Zusammenlegen, Aufraeumen: `Datenbank.vorarbeit`), vor der Sicherung
und beim Beenden (`SIGTERM`). Nur die Reihenfolge wartender Umwandlungen ("weiterschauen") liest ohne die
ausstehenden; ihr reicht ein Stand von vor einer Minute. Ein Stromausfall kostet hoechstens die letzten
75 Sekunden Wiedergabestand, nie ein "gesehen". `filmhort_schreib_fortschritt_*` in `GET /metrics` zeigt
Meldungen, Schreiblaeufe und Ausstehende.

### Merkliste

`PUT /listen/merkliste/{titel_id}` (Recht `abspielen`) merkt einen Titel vor: `201` beim ersten Mal,
danach `200` mit unveraendertem `hinzugefuegt_am`. `DELETE` antwortet immer `204`, auch wenn der Titel
nicht auf der Liste stand. `GET /listen/merkliste` listet die neuesten zuerst, jeder Eintrag mit
`titel` (Kurzform), `GET /listen/merkliste/{titel_id}` antwortet `404 nicht_auf_liste`, wenn der
Titel nicht gemerkt ist. Andere Listennamen ergeben `404 liste_unbekannt`.

Die Liste gehoert dem **Profil** (siehe Profile): dem aktiven Profil des Geraets, bei Tokens ohne
Geraet dem des Tokens. `GET /titel` und `GET /listen/merkliste` tragen je Titel `gemerkt` (fuer das
aktive Profil); in der Detailansicht unterscheidet der ETag die Profile.

Eintraege ziehen beim Zusammenlegen von Titeln mit (der aeltere Zeitpunkt gilt). Sie fallen weg mit
dem Titel und mit dem Profil (`DELETE /profile/{id}`); beim Start raeumt der Server Listen von
Profilen weg, die es nicht mehr gibt. Jede Aenderung ergibt `liste.geaendert` mit `liste`,
`titel_id`, `enthalten` und `konto` (die Profil-ID). Der Export enthaelt die Listen je Titel und
Profil. MCP: `merkliste_lesen` und `merkliste_setzen`.

### Profile

Profile gehoeren dem Server, nicht dem Geraet: wer im Wohnzimmer auf dem TV und spaeter am Handy
dasselbe Profil waehlt, sieht denselben Fortschritt, dieselbe Merkliste und denselben Versatz. Es
gibt immer ein **Standardprofil** (beim ersten Start „Familie“); Geraete und Tokens ohne Wahl nutzen
es, und die Daten von vor den Profilen (Fortschritt, Versatz, Merklisten aller Geraete) liegen nach
dem Update dort.

- `GET /profile`, `GET /profile/{id}` (Recht `lesen`): Name, Farbe (`#RRGGBB`), Symbol (Name, den der
  Client kennt), `fsk`, `ohne_fsk_zeigen`, `pin_gesetzt`, `standard`. Die PIN selbst verlaesst den
  Server nie; er speichert sie gesalzen und 20.000-mal gehasht.
- `POST /profile`, `PATCH /profile/{id}`, `DELETE /profile/{id}` (Recht `pflegen`). `null` im PATCH
  loescht Farbe, Symbol, Freigabe oder PIN; `standard: true` gibt einem Profil den Standard. Das
  Standardprofil laesst sich nicht loeschen (`409 profil_standard`). Loeschen nimmt Fortschritt,
  Merkliste und Versatz des Profils mit; wer es gewaehlt hatte, ist wieder beim Standardprofil.
- Wechseln: `PATCH /ich` mit `{"profil_id": "pro-2", "pin": "1234"}` oder `PATCH /geraete/{id}` mit
  `profil_id` (jeweils Recht `steuern`). Die Wahl gilt fuer das Geraet (alle seine Tokens, auch nach
  `POST /ich/erneuern`), bei Tokens vom Rechner fuer das Token. Falsche PIN: `403 pin_falsch`; nach
  5 Fehlversuchen ist das Profil 15 Minuten gesperrt (`429` mit `Retry-After`, Meldung
  `pin_gesperrt`), auch fuer die richtige PIN. Fehlversuche stehen im Audit-Log
  (`profil_pin_falsch`), ebenso Anlegen, Aendern von PIN und Freigabe und Loeschen.
- `GET /ich` und `GET /geraete/{id}` nennen `profil_id`; `Fortschritt` und `Versatz` ebenfalls.
- **Altersfreigabe:** Mit `fsk` sieht ein Profil nur Titel bis zu dieser Stufe; Titel ohne Angabe nur
  mit `ohne_fsk_zeigen` (vorsichtig voreingestellt: verborgen). Gesperrte Titel fehlen in `/titel`,
  `/serien` (und deren Folgen), `/pruefen`, `GET /fortschritt` (Weiterschauen) und der Merkliste; Detailansicht,
  Fassungen, Bilder und Aushandeln antworten `403 altersfreigabe`, ebenso `/serien/{id}/bilder/*` und
  `/serien/{id}/folgen`, wenn das Profil keine Folge der Serie sieht, ebenso alle Medienpfade einer
  Datei (Stream, HLS, Inhalt, Titelstrom, Untertitel, Kapitel), auch ueber `?zugang=`. Eine Datei
  ist gesperrt, wenn jeder Titel, zu dem sie gehoert, gesperrt ist. Die Altersfreigabe ist eine
  Familienfunktion, keine Zugriffskontrolle gegen Angreifer: wer `pflegen` hat, hebt sie auf.
  Kosten: je Medienanfrage (bei HLS je Segment) eine Abfrage des Profils und, mit Altersfreigabe, ein
  Nachsehen der FSK im Index der Titelliste (Lasttest mit 10.004 Titeln, Debug-Build: 3 us ohne,
  14 us mit FSK; docs/offen.md 60).
- Ereignis `profil.geaendert` (`angelegt`, `geaendert`, `entfernt`) mit dem Profil.
- MCP: `profile_auflisten` zeigt die Profile und das aktive der Verbindung; Merkliste, Versatz und
  Suche folgen dem Profil des MCP-Tokens. Wechseln geht ueber MCP nicht (PIN ist Sache des Menschen).
- Export ab Version 2 mit Profilen (samt PIN-Hash), Fortschritt, Versatz und Listen je Profil und
  der Wahl je Geraet und Token. Eine Datei der Version 1 landet beim Import im Standardprofil.

### Aushandeln

`POST /wiedergabe/aushandeln` (Recht `abspielen`) bewertet jede Fassung des Titels:

- abgelehnt bei fehlender Erreichbarkeit, Container, Video-Codec, Aufloesung, HDR, Bitrate,
  Bildrate ueber `bildrate_max` (Grund `bildrate`) oder wenn keine Tonspur abspielbar ist;
- eingeschraenkt bei HDR-Rueckfall (z. B. DV 7 als HDR10), Ton nur ueber den Kern, nicht
  abspielbaren weiteren Tonspuren, fehlender Wunschsprache, nicht darstellbaren Untertiteln.

**Reihenfolge:** bei `bildrate_glaettung: vorab` zuerst die geglaettete Fassung, deren Bildrate dem
Wunsch (`bildrate`, sonst `bildrate_max`) am naechsten kommt, ohne ihn zu ueberschreiten. Dann voll
vor eingeschraenkt, Wunschsprache vor anderen, Original vor innerer Datei vor Remux vor Umwandlung. Als geglaettet gilt
eine Umwandlung mit hoeherer Bildrate als ihr Original. Traegt das Original Dolby Vision, das der
Client kann, ist die geglaettete Fassung eingeschraenkt ("Dolby Vision nur im Original").

**Innere Datei** (`abbild_inhalt`): eine Fassung in `.iso`/`.img` geht an einen Client, der kein
`iso`/`img` meldet, per Range ohne Umpacken. Dazu liest der Server beim Aushandeln die Playlists
bzw. IFOs des Abbilds, nur fuer solche Clients.
- Blu-ray, Client mit M2TS, Playlist aus genau einem PlayItem, das den ganzen Clip
  spielt (IN/OUT gegen die CLPI auf eine Sekunde): `/dateien/{id}/inhalt/BDMV/STREAM/<clip>.m2ts`.
- Blu-ray sonst (mehrere Clips, Seamless Branching, Rollen, Teil eines Clips): `/dateien/{id}/titelstrom`
  mit `container: m2ts`. Der Titelstrom legt die Clips von IN bis OUT hintereinander (ab dem
  Einstieg vor IN bis vor den ersten Einstieg ab OUT; beginnt ein PlayItem am ersten Einstieg, ab
  Byte 0 mit PAT und PMT). Die Zeitstempel springen an den Clipgrenzen wie auf der Disc.
- **Daneben das Remux** (`hls_abbild`, Server-Sitzung 75, Auftrag 69): meldet der Client auch `hls`, bietet das
  Aushandeln fuer dieselbe Blu-ray- oder UHD-Fassung ein zweites Angebot `art: remux` (`/hls/master.m3u8`, Abschnitt HLS)
  hinter der inneren Datei bzw. dem Titelstrom (Rang wie bisher: innere Datei vor Remux; ist das Remux voll und die
  innere Datei eingeschraenkt, steht es vorn). Abgelehnt ist die Fassung nur, wenn keins von beiden geht. Ein Client,
  dessen Engine UHD aus dem Abbild nicht schafft, waehlt das Remux selbst oder per Regel, etwa
  `{"wenn": {"container": ["m2ts"], "ab_aufloesung": {"breite": 3840, "hoehe": 2160}}, "nur": {"video": []}}`: dann
  bleibt fuer UHD nur das Remux, Blu-ray (1080p) behaelt den Titelstrom. Clients ohne `m2ts` bekamen das Remux schon
  vorher als einziges Angebot. Die App waehlt auf alten Geraeten nicht von selbst die Blu-ray-Fassung (Owner 11.12.2026).
- DVD, Client mit `mpeg_ps` (und MPEG-2): `/dateien/{id}/titelstrom` mit `container: mpeg_ps`, die
  Zellen der ersten Programmkette des Titels aus den VOBs des Titelsatzes.
- Winkel (Server-Sitzung 28, Wahl seit 29): ohne Angabe der erste. Blu-ray: der Clip des PlayItems
  (Winkel 2 ff. sind eigene Clips mit denselben Zeiten, ihre Namen stehen im PlayItem nach der Zahl
  der Winkel). DVD: von einem Winkelblock die erste Zelle; ihre Bytes liegen
  verschachtelt (ILVU) zwischen denen der anderen Winkel. Der Server liest dafuer je ILVU das
  NAV-Paket an ihrem Anfang (DSI, SML_PBI: Ende der ILVU und Beginn der naechsten desselben Winkels,
  notfalls aus der letzten VOBU der ILVU) und legt die ILVUs hintereinander; ebenso verschachtelte
  Zellen ohne Winkel (nahtlose Verzweigung). Fehlt die Kette (kein NAV-Paket, keine ILVU-Angaben),
  bleibt es bei `501 titelstrom_verschachtelt`. Kapitel, Untertitel aus dem Strom und Umwandlung
  zaehlen die Zeit der ersten Zelle des Blocks, die anderen Winkel mit 0.
- Wahl des Winkels (Server-Sitzung 29): `?winkel=n` (ab 1) an `/titelstrom`, `/kapitel`,
  `/untertitel/{spur}` (samt Bildern; die Bild-URLs im Zeitplan tragen ihn weiter) und `/hls`.
  Blu-ray: je PlayItem der Clip des Winkels, PlayItems mit weniger Winkeln spielen ihren eigenen;
  DVD: aus jedem Winkelblock die n-te Zelle. Kapitel sind fuer alle Winkel gleich, dort wird der
  Wert nur geprueft. Wieviele es gibt, steht in `technik.playlist.winkel` (fehlt bei einem; die
  Abbilder liest der Server dafuer einmal neu, Meta-Schluessel `winkel_anzahl`); ein Winkel ausserhalb
  davon, keine Zahl oder ein anderer als 1 bei Dateien ohne Winkel ist `400 feld_ungueltig` mit
  `feld: winkel` und dem Bereich. Titelstrom, HLS-Index und Untertitel-Ablage merken sich jeden Winkel
  fuer sich (eigenes `ETag`). `titel_pruefen` (MCP) nennt Fassungen mit Winkeln. Die Umwandlung
  (`video_umwandeln`) nimmt weiter den ersten. Tests: `WinkelTests` mit `dvd-pal-winkel` (Pruefsumme
  des zweiten Winkels aus `pruefen/werkzeuge/dvd_winkel.py`) und `bdmv-winkel` (Clip 00002).

**Vorschlaege:** fehlt nur der Ton und gibt es keine volle Fassung, `ton_umwandeln`; scheitert eine
DVD nur am MPEG-2 und kann der Client H.264, `video_umwandeln` (Meldung `vorschlag_video_umwandeln`;
mit der Fassung `umgewandelt` gibt es statt dessen ein Angebot); ist nichts
erreichbar, `quelle_pruefen`. Bei `vorab` ohne passende geglaettete Fassung ein Auftrag `glaetten`
mit `parameter.bildrate`, auch wenn es Angebote gibt.

**Regeln** (`faehigkeiten.regeln`, wie in protokoll-3):
- Je Angebot prueft der Server `wenn` gegen Container (bei `remux` `hls`), Video-Codec und
  `ab_aufloesung` (Breite oder Hoehe mindestens so gross).
- Die Listen aus `nur` schneidet er mit den gemeldeten; `audio` gilt auch fuer `audio_durchreichen`,
  `max_bitrate` wird das Minimum. Mehrere Regeln wirken nacheinander.
- Ein Grund, der erst durch eine Regel entsteht, traegt `regel` (Index ab 0). Der `hinweis` steht in
  Klammern hinter `text`.
- Nicht lesbare Regeln: `400` mit Feld `faehigkeiten.regeln`.

**Zugang:** `url` traegt `?zugang=z1_…` (bei HLS dazu `&sprachen=…`), damit Player ohne eigene Kopfzeilen abspielen koennen.
- Der Zugang ist an die Datei gebunden und gilt 6 Stunden, nur fuer `/dateien/{id}/stream`,
  `/hls/…`, `/inhalt/…`, `/kapitel` und `/untertitel`.
- Er gilt nur, solange das ausstellende Token gilt und `abspielen` hat. Widerrufen heisst sofort
  `401`.
- Form: `z1_<datei>.<token>.<bis>.<HMAC-SHA256>`. Der Schluessel liegt in `zugang.sqlite` (meta
  `medien_schluessel`) und ueberlebt einen Neustart.
- Eine `Authorization`-Kopfzeile geht vor.

Was fehlt, steht in docs/offen.md 28.

## Browser-Client

`GET /web/` liefert den Referenz-Client (`clients/referenz-web`) als statische Dateien; `/web` leitet
mit `301` auf `/web/`, ein Pfad mit `/` am Ende gibt `index.html`. `Content-Type` nach Endung,
`Cache-Control: no-cache` mit ETag (der Browser fragt jedes Mal nach, meist `304`), dazu
`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`. Ohne
Anmeldung; die Seite selbst holt sich ein Token ueber die Kopplung. Versteckte Dateien, `..` und Links
liefert der Server nicht aus.

- **Ordner** (`webOrdner`): ohne Angabe der erste vorhandene von `<daten>/web`, `web` neben dem
  Programm und `clients/referenz-web` im Arbeitsverzeichnis. `baue-linux.sh` legt den Client nach
  `dist/web` (ohne `test/` und `werkzeuge/`); auf dem Pi also `dist/web` nach `<daten>/web` oder
  neben das Programm kopieren. Das Log nennt beim Start den Ordner.
- **Gleicher Ursprung:** Seite und API kommen von derselben Adresse, der Client braucht kein CORS.
- **CORS** fuer Seiten von anderswo: `corsUrspruenge` in `konfiguration.json`, etwa
  `["https://client.local:8000"]`, `"*"` fuer alle. Die eigene Adresse (Origin gleich Schema und
  `Host` der Anfrage) gilt immer. An erlaubte Urspruenge: `Access-Control-Allow-Origin` mit dem
  Ursprung selbst, `Vary: Origin`, `Access-Control-Expose-Headers: ETag, Location, Retry-After,
  Content-Range, Accept-Ranges, Content-Length, WWW-Authenticate`. Preflight (`OPTIONS` mit
  `Access-Control-Request-Method`): `204`, `Access-Control-Allow-Methods` nach Pfad,
  `Access-Control-Allow-Headers: Authorization, Content-Type, If-Match, If-None-Match, If-Range,
  Range, Last-Event-ID`, `Access-Control-Max-Age: 600`. Ohne Cookies, also ohne `Allow-Credentials`.

**Zertifikat im Browser** (R2): Das Zertifikat ist selbst signiert; der Browser warnt beim ersten
Aufruf von `https://<rechner>:48443/web/`, und der Nutzer bestaetigt einmal:

- Safari (macOS, iOS): "Diese Verbindung ist nicht privat" -> "Details einblenden" -> "diese Website
  besuchen", dann das Passwort des Macs fuer den Schluesselbund.
- Chrome, Edge: "Dies ist keine sichere Verbindung" (`NET::ERR_CERT_AUTHORITY_INVALID`) -> "Erweitert"
  -> "Weiter zu <rechner> (unsicher)". Die Adressleiste zeigt danach "Nicht sicher".
- Firefox: "Warnung: Moegliches Sicherheitsrisiko erkannt" -> "Erweitert..." -> "Risiko akzeptieren
  und fortfahren".

Vor dem Bestaetigen den SHA-256-Fingerabdruck in der Zertifikatsansicht des Browsers mit
`fingerabdruck` aus der Startausgabe oder Bonjour vergleichen (hex mit Doppelpunkten). Ein Browser
kann den Schluessel nicht pinnen (konformitaet.md K3); die Ausnahme gilt fuer das Zertifikat. Erneuert
der Server es (30 Tage vor Ablauf, gleicher Schluessel), fragt der Browser erneut.

## MCP

`/mcp` ist ein MCP-Server (Streamable HTTP) gegen den Katalog, Name `mediathek`. Beschreibung der
Werkzeuge in `protokoll/mcp.md`, Test mit Claude Code in docs/mcp-server-test.md.

- Revisionen: 2026-07-28 (zustandslos, `server/discover`) und die alten mit `initialize` und
  `Mcp-Session-Id` (2025-11-25, 2025-06-18, 2025-03-26).
- Anmeldung wie bei REST: `Authorization: Bearer mh1_...`, Recht `lesen`; fremder `Origin`: `403`.
- Werkzeuge: `titel_suchen` (mit Filtern wie `GET /titel`), `titel_pruefen` (mit Metadaten und
  Fortschritt), `offene_zuordnungen` (mit `gleiche_filme`), `pruefbericht_lesen`, `genres_auflisten`,
  `serien_auflisten`, `serie_folgen`, `versatz_lesen` (lesen); `versatz_setzen` (abspielen);
  `zuordnung_setzen`, `zuordnung_bestaetigen`, `quelle_scannen`, `auftrag_anlegen`,
  `gleiche_filme_entscheiden` (pflegen; ohne das Recht kommt das Ergebnis mit `isError` und einem
  Satz, welches Recht fehlt). `quelle_scannen` meldet Fortschritt ueber `notifications/progress`.
  `tools/list` steht als Golden-Datei in `Tests/FilmhortServerTests/Golden/mcp-tools-list.json`.
- Ressourcen: `mediathek://katalog`, `mediathek://pruefliste`, `mediathek://quellen`,
  `mediathek://auftraege` und `mediathek://titel/{titel_id}`; Aenderungen im Katalog gehen als
  `notifications/resources/updated` hinaus.
- Es fehlen noch die Wiedergabe-Werkzeuge und `mediathek://geraete` (docs/mcp-server-test.md, Offen).

Sicherung und Umzug: `cinevia-server exportieren` / `importieren` und `GET /export` (Recht
`verwalten`), docs/betrieb.md Abschnitt 10.

Claude Code: `claude mcp add --transport http mediathek https://<rechner>:8443/mcp --header
"Authorization: Bearer mh1_..."`. Mit dem selbst signierten Zertifikat braucht Node
`NODE_EXTRA_CA_CERTS=<daten>/tls/zertifikat.pem`.

## Bonjour

Der Server kuendigt sich als `<Name>._cinevia._tcp.local` an, mit eigenem kleinen mDNS-Responder
(RFC 6762/6763, ohne Fremdpaket, macOS und Linux). Seit der Umbenennung (Server-Sitzung 77) dieselbe Instanz mit
demselben Rechner und denselben TXT zusaetzlich unter `_filmhort._tcp`, damit Apps von vorher den Server finden
(`Produkt.bonjourDiensteAlt`; Probe und Konflikt gelten fuer beide Namen):

    _cinevia._tcp.local         PTR  Wohnzimmer-Pi._cinevia._tcp.local
    Wohnzimmer-Pi._filmhort...   SRV  0 0 8443 raspberrypi-cinevia.local
    Wohnzimmer-Pi._filmhort...   TXT  server_id=srv-57df1d4af049 schluessel_fingerabdruck=<SPKI> protokoll_version=1.0.0-rc.1 name=Wohnzimmer-Pi fingerprint=<SPKI>
    raspberrypi-cinevia.local   A    192.168.1.20

- `name` ist der Anzeigename (`--name`, sonst der Rechnername). `fingerprint` hat denselben Wert wie
  `schluessel_fingerabdruck`; die App liest heute `fingerprint` (docs/offen.md 9). Ohne TLS fehlen
  beide. `server_id` wie in `GET /server` (seit Server-Sitzung 27): die App erkennt daran einen
  gekoppelten Server mit neuer Adresse schon in der Suche.
- Der Hostname bekommt `-cinevia`, damit mDNSResponder bzw. Avahi, die `<Rechner>.local`
  beantworten, keinen Konflikt sehen. Clients pinnen den Schluessel; der Name im Zertifikat zaehlt nicht.
- UDP 5353 mit `SO_REUSEADDR`/`SO_REUSEPORT` neben dem Responder des Systems; Gruppe 224.0.0.251 auf
  jeder IPv4-Schnittstelle mit Multicast (ohne Loopback, link-lokal, Docker-Bruecken). Antworten
  gehen je Schnittstelle an die Gruppe, mit deren Adresse; nur einfache Resolver (Quellport nicht 5353)
  bekommen Unicast. Schnittstellen werden jede Minute neu gelesen.
- Vor der Ankuendigung drei Proben; ist der Name belegt, heisst der Server `Name (2)` und
  `<rechner>-filmhort-2.local`. Ein laufender Server verteidigt seinen Namen.
- Nur IPv4; auf AAAA antwortet ein NSEC (`No Such Record` statt Warten).

Pruefen auf macOS: `dns-sd -B _cinevia._tcp`, `dns-sd -L "<Name>" _cinevia._tcp`,
`dns-sd -G v4v6 <rechner>-cinevia.local`; auf Linux `avahi-browse -rt _cinevia._tcp`.
Ohne Multicast (anderes Netz, VPN, VM hinter NAT) als einfacher Resolver:
`dig @<adresse> -p 5353 _cinevia._tcp.local PTR`.

**Geprueft auf dem Pi (08.11.2026, Linux-Bau 2423af7, Port 48443).**
- Startlog: `Bonjour: cinevia-pi._cinevia._tcp.local. auf eth0 192.168.178.148`. Die 14 Docker-Bruecken
  fallen heraus.
- `/proc/net/igmp`: 224.0.0.251 (`FB0000E0`) auf eth0 mit 2 Mitgliedern (Avahi und Cinevia).
- Eine Frage von Port 5353 an die Gruppe beantwortet er auf eth0 nach 39 ms an 224.0.0.251:5353
  (tcpdump: `1/0/3 PTR cinevia-pi._cinevia._tcp.local.`, 390 Bytes mit SRV, TXT und A).
- Unicast-Frage aus einem anderen Netz (`dig`): PTR mit TTL 10.
- Die Firewall des Pi (nftables, `policy drop`) laesst 192.168.0.0/16 herein.
- Ein `dns-sd -B` in einer VM, die per NAT in 192.168.64.0/24 haengt, sieht nichts: Multicast geht
  nicht durch das NAT. Der alte Server auf Port 48080 (`/tmp/cinevia-server`) stammt von vor
  Bonjour und kuendigt nichts an.

## Ereignisse

`GET /ereignisse` (Recht `lesen`) ist ein SSE-Strom (`text/event-stream`). Je Ereignis kommen `id`,
`event` und `data` mit dem Schema `Ereignis`.

- `typen=auftrag.,titel.` filtert nach Praefix (mit Punkt).
- Alle 20 Sekunden kommt `: lebt`.
- Der Server haelt die Ereignisse der letzten 10 Minuten. Mit `Last-Event-ID` liefert er die
  verpassten nach.
- Ist die ID aelter, oder stammt sie aus einem frueheren Lauf (die IDs beginnen bei der Startzeit in
  Millisekunden), kommt zuerst `strom.luecke`; der Client laedt dann neu.

### Neustart mit Ansage

Ein Neustart mitten im Film ist das Aergerlichste, was ein Server tun kann. Darum (Server-Sitzung 42,
Erweiterung `neustart_ankuendigung`):

- **Einspielen wartet auf Zuschauer.** Fuehrt der Weg zu einem Neustart (`automatisch`, `selbst` unter
  systemd) und laeuft ein Stream (Medienanfrage in den letzten 20 s, `last.stream_laeuft`), laedt und prueft
  der Server sofort und wartet dann: `schritt: warten`, `wartet_bis`. Alle 2 s sieht er nach; 20 s nach dem
  letzten Segment geht es weiter. Nach **10 Minuten** gibt er auf: `zustand: fehlgeschlagen`,
  `grund: stream_laeuft`, das geladene Archiv ist weg, die Fassung bleibt `verfuegbar`, Audit
  `aktualisierung_fehlgeschlagen`. Ein weiterer Versuch, waehrend noch ein Stream laeuft, bekommt sofort
  `409 stream_laeuft` (nicht noch einmal zehn Minuten); ohne Stream laeuft er normal.
- **`trotz_stream: true`** (Koerper von `POST /aktualisierung/einspielen`, MCP `aktualisierung_einspielen`)
  wartet nicht. Das ist die ausdrueckliche Entscheidung des Verwalters, nie die Vorgabe.
- **Ansage vor jedem Neustart:** `server.neustart_angekuendigt` mit `{sekunden, um, grund, version}` geht an
  jeden Ereignisstrom, gleich mit welchem Recht (der Filter `typen` gilt; wer filtert, nimmt `server.` dazu).
  10 Sekunden, mit laufendem Stream 30. Wer seinen Strom waehrend der Ansage oeffnet, bekommt sie am Anfang
  mit der Restzeit. `GET /aktualisierung` zeigt `schritt: ankuendigung` und `neustart_um`. Beim Weg `selbst`
  ist dann schon getauscht (das stoert niemanden), der Neustart folgt der Ansage; beim Weg `automatisch`
  schreibt der Server den Auftrag fuer den Helfer erst nach der Ansage (der tauscht und startet neu, sobald
  der Auftrag liegt). `sekunden` ist darum "fruehestens".
- **Absage:** scheitert das Einspielen nach der Ansage (der Helfer meldet einen Fehler), folgt
  `server.neustart_abgesagt` mit `{grund}`.
- Ohne Neustart (`selbst` ohne systemd: `neustart_noetig`; `von_hand`) wartet der Server nicht und sagt
  nichts an. Endet er waehrend `warten` oder `ankuendigung` (Strom weg), ist nichts eingespielt; beim
  naechsten Start steht die Fassung wieder als `verfuegbar` da.

Clients zeigen "Server startet in n s neu", halten die Position und verbinden sich danach wieder (der
Browser-Client tut das: Hinweis ueber jeder Ansicht, auch ueber dem Video). Ein `SIGTERM` von aussen
(`systemctl restart`, Abschalten) kuendigt nichts an: der Server erfaehrt davon erst, wenn er enden soll.

## IDs

| Praefix | Was |
|---|---|
| `tit-<n>` | Titel |
| `dat-<n>` | Fassung (im Protokoll `Datei`) |
| `ort-<n>` | Speicherort |
| `auf-<n>` | Auftrag |
| `qu-<name>` | Quelle |

Fassungen und Speicherorte bleiben stabil, solange Quelle und Pfad gleich bleiben (docs/offen.md 6).
Clients behandeln IDs als undurchsichtig. Seit den Titeln meint `dat-<n>` die Fassung, nicht mehr
die Datei auf der Platte; alte IDs aus `GET /dateien` gelten nicht mehr.

## Pruefsummen

Der Server berechnet SHA-256 nur auf Anforderung, nie beim gewoehnlichen Einlesen (auf dem Pi
77 MiB/s, docs/offen.md 3): `POST /quellen/{id}/scannen` mit `pruefsummen: true` (Server-Sitzung 27,
Web "mit Pruefsummen", MCP `quelle_scannen`).

- Nach dem Einlesen liest der Scan jede Video- und Abbilddatei ganz, die noch keine Summe hat (neu,
  geaendert oder nie gerechnet), ohne Doppel (Hardlinks, Links), ohne fehlende und `.teil`; mit `pfad`
  nur in diesem Ordner. In 1-MiB-Stuecken; `fortschritt` nach Bytes, Meldung `scan_pruefsummen`.
- Gedrosselt wie der Umwandler: ist `umwandlung_nachtfenster` gesetzt und zu, wartet er
  (`scan_pruefsummen_wartet`, schaut alle 5 s nach); waehrend eines Streams folgt jedem Stueck eine
  Pause so lang wie das Lesen. Das Einlesen anderer Quellen wartet nicht darauf.
- `DELETE /auftraege/{id}` bricht ab (`abgebrochen`); was schon gerechnet ist, bleibt. Ein Neustart
  beendet den Scan wie sonst (`scan_neustart`), der naechste macht beim Rest weiter.
- Ergebnis in `datei.sha256` des Katalogs: `Datei.sha256`, `Speicherort.sha256`,
  `Quelleneintrag.sha256` (nur, solange die Datei auf der Platte noch Groesse und Aenderungszeit
  von damals hat), die Sidecar (`datei.sha256`) und der Export (`fassungen[].sha256`, beim Import
  uebernommen wie die Kopfsumme). Aendert sich die Datei, faellt die Summe weg.
- Die Kopfsumme (Groesse, erstes und letztes MiB) fuer den Umzug bleibt davon unberuehrt; sie rechnet
  der Server bei jedem Einlesen.
- Am Ende `scan_fertig_mit_pruefsummen` mit `pruefsummen` (gerechnet) und `uebersprungen` (waehrend
  des Lesens geaendert, verschwunden oder nicht lesbar). MCP `quelle_scannen` kehrt mit
  `pruefsummen` nach dem Einlesen zurueck; die Summen laufen weiter.
