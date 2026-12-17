# Referenz-Client im Browser

Beweis, dass ein fremder Client nur mit `protokoll/openapi.yaml` und `protokoll/konformitaet.md`
auskommt: reines HTML, CSS und JavaScript, ohne Build-Schritt und ohne Fremdpakete. Erste Empfehlung
aus docs/plattformen-analyse.md (Abschnitte 4 und 5.3).

Ablauf: Server-Adresse eingeben, mit PIN koppeln, Titelliste mit Suche und Cursor durchsehen (die Suche ordnet
der Server; Treffer ausserhalb des Titels nennt die Liste mit "gefunden in: Besetzung" usw. aus `treffer_grund`), einen
Titel mit Fassungen und Technik öffnen, Wiedergabe aushandeln, im nativen `<video>` über das
HLS-Remux-Angebot abspielen, Fortschritt melden und beim nächsten Mal fortsetzen. Tonspur und
Untertitel lassen sich wählen, soweit HLS sie trägt; Bilduntertitel (PGS, VobSub), die HLS nicht trägt, holt
der Client als Bilder vom Server (Erweiterung `untertitel_bilder`, unten). Kapitel kommen aus `GET /dateien/{id}/kapitel`.
Ein gespeicherter Ton- und Untertitel-Versatz der Fassung (`GET /dateien/{id}/versatz`) steht unter
dem Video; anwenden kann ihn der Browser nicht (das macht die App).

## Aufbau

| Pfad | Inhalt |
|---|---|
| `kern/` | Protokoll ohne DOM: `verbindung.js` (URL, Token, Fehler nach `code`, G1/G3/G4), `katalog.js` (Kopplung, Titel, Kapitel, Fortschritt), `faehigkeiten.js` (W1), `aushandeln.js` (W2/W5/W8), `fortschritt.js` (Melder, G8), `speicher.js` (localStorage), `profile.js` (Profile laden und wechseln; die Auswahl steht oben im Kopf, PIN per Abfrage), `meldungen.js` (Meldungscodes auf Englisch, G3a). Jede Regel trägt ihre Nummer aus konformitaet.md im Kommentar. |
| `kern/katalog.js`: Poster (Server-Sitzung 61) | `posterAnzeige` liest `bilder.poster`, `poster_herkunft` und `poster_nachweis`: `kandidat` und `vorschaubild` werden eingepasst gezeigt (16:9-Fläche, `object-fit: contain`), nie hochkant beschnitten; Plakate, unbekannte Herkunft und ältere Server wie bisher hochkant. `bildNachweis` macht aus dem Nachweis die Zeile unter dem Bild: Urheber, Lizenz (Link auf den Lizenztext), Quelle (Link auf die Seite des Bildes); nur `https`-Adressen werden Links. `window.referenzWeb.zustand().poster` nennt Herkunft, Einpassung, Teile des Nachweises, Maß des Bildes und der Fläche. |
| `kern/textspuren.js` | Untertitel-Gruppe im HLS (Server-Sitzung 40): Textspuren der MKV und Untertiteldateien als TextTracks des `<video>` erkennen (erzwungen, SDH, Datei), Vorgabe aus der gemerkten Wahl (Sprache und SDH oder „aus“, `localStorage` über `speicher.js`), sonst erzwungene Untertitel in der Tonsprache automatisch; sie folgen dem Ton, bis der Nutzer selbst wählt. |
| `kern/untertitel.js` | Bilduntertitel (W6, Server-Sitzung 29): Bildspuren der Fassung (bei einer Umwandlung ohne eigene die des Originals, `abgeleitet_von`), Zeitplan `format=bilder` mit `503 untertitel_wird_gelesen` (Fortschritt, `Retry-After`), erzwungene Spur der Tonsprache, Inhaltsrechteck und Lage (Achsen getrennt, anamorphe DVD), `BildLader` mit höchstens zwei Anfragen im Flug und Vorladen. |
| `kern/verwaltung.js` | Verwaltung (Server-Sitzung 25): Auftraege mit Uebersicht, Einreihen (Vorschau, dann anlegen), Wiederholen, Abbrechen; Einstellungen (Formular, Pruefung, nur geaenderte Felder); Quellen mit verwaisten Sidecars und Aufraeumen; Server-Stand aus `/server` und `/gesundheit`; `fortschrittZeile` (Server-Sitzung 45): Einlesen, Technik, Sicherung und ihre Pruefung in einer Zeile mit Stand und naechstem Schritt, aus `einlesen` und `sicherung_*` in `/einstellungen`. `untertitel_erkennen` (Server-Sitzung 47): Spur und Sprache in der Zeile, Ergebnis als Spur ab 10001 (`erkannteSpur`), `naechsterSchritt` aus `fehlt` der Umwandler in der Uebersicht, Anlegen aus der Titelseite (`untertitelErkennen`, Formular nur mit `verwalten` aus `GET /ich`). Seiten `#/auftraege`, `#/einstellungen`, `#/quellen`, `#/server`; Bedienung in docs/betrieb.md. |
| `kern/einrichtung.js` | Einrichtung eines frischen Servers (Server-Sitzung 31): `einrichtung: offen` in `/server` fuehrt statt zum Koppeln zur Seite `#/einrichtung`: erster Zugang (`POST /einrichtung`, nur aus dem eigenen Netz), Platten mit vorgeschlagenen Ordnern (`GET /einrichtung/laufwerke`, Ordner in einem gewaehlten fallen weg), Quellen anlegen (`POST /quellen`), Vorgaben des Umwandlers, wartende Kopplungen mit Code (`GET /pairing`, alle 3 s). Spaeter ueber „Einrichtung“ in der Navigation. |
| `kern/ereignisse.js` | Ereignisstrom (Server-Sitzung 42): SSE ueber `fetch` (EventSource kann kein Token mitschicken), Leser fuer Bloecke in Stuecken, Wiederverbinden mit `Last-Event-ID`; `NeustartStand` macht aus `server.neustart_angekuendigt` und `server.neustart_abgesagt` den Hinweis "Server startet in n s neu" ueber jeder Ansicht. Nur mit der Erweiterung `neustart_ankuendigung`, Filter `typen=server.` |
| `kern/tastatur.js` | Bedienung ohne Maus und mit Vorlesen (Server-Sitzung 43): was Escape schliesst, Fokus beim Wechsel der Ansicht, `Ansager` (gleicher Text nicht doppelt, fortlaufende Staende hoechstens alle 15 s), Ansage des Neustarts, neue Kopplungen, Knopfnamen mit Zusammenhang. Bedienung in docs/betrieb.md "Bedienung ohne Maus"; `window.referenzWeb.zugaenglichkeit()` zum Nachsehen. |
| `index.html`, `stil.css`, `app.js` | Oberfläche. `app.js` baut das DOM nur über `textContent`, nie über `innerHTML`. |
| `kern/sprache.js`, `kern/texte.js` | Sprache der Oberfläche (Server-Sitzung 55): alle Texte, die der Client selbst setzt, stehen in `texte.js`, Deutsch als Basis, Englisch vollständig. `t(schluessel, werte)` setzt `{name}` ein; in `index.html` tragen Elemente den Schlüssel als `data-t` (Text) oder `data-t-placeholder`, `data-t-aria-label`, `data-t-title`. Gewählt wird im Kopf („Sprache“: wie der Browser, Deutsch, English; gemerkt in `localStorage`), sonst die erste Sprache des Browsers, die es gibt, sonst Deutsch. `<html lang>` folgt der Wahl, damit Screenreader die Live-Regionen in der richtigen Sprache vorlesen; Meldungen des Servers übersetzt `meldungen.js` nach ihrem Code in dieselbe Sprache. Das Protokoll bleibt unverändert. |
| `werkzeuge/entwicklung.py` | Entwicklungsserver (nur Standardbibliothek): liefert den Ordner aus und reicht `/api/` an einen Server weiter, mit SPKI-Pin. |
| `test/kern.test.mjs`, `test/verwaltung.test.mjs`, `test/einrichtung.test.mjs`, `test/tastatur.test.mjs`, `test/openapi.test.mjs` (jeder Pfad aus `kern/` steht in openapi, jede Auftragsart im Filter) | Tests für den Kern mit fetch-Attrappe: `node --test test/*.test.mjs` (ab Node 20; einen Ordner als Argument liest Node 24 als Modul und bricht ab, Node 26 nimmt ihn wieder). |
| `test/sprache.test.mjs` (Server-Sitzung 55) | Beide Sprachen mit denselben Schlüsseln, Platzhaltern und Markern, keine deutschen Reste im Englischen, jeder benutzte Schlüssel vorhanden, Wahl nach Browser und Umschalter, Kern-Texte auf Englisch. Die übrigen Kern-Tests laufen auf Deutsch (`setzeSprache("de")`, Node meldet sonst `en-US`); `einrichtung.test.mjs` geht die Einrichtung Ende zu Ende auf Deutsch und Englisch durch, `barrierefrei.test.mjs` prüft die Ansichten zusätzlich mit `en-GB` und den Umschalter. |
| `test/barrierefrei.test.mjs` (Server-Sitzung 50) | Im echten Browser gegen einen Wegwerf-Server: richtet ihn über `/web/` ein und prüft jede Ansicht (Einrichtung, Koppeln, Titelliste, Titel, Prüfen, Aufträge mit Einreihen, Einstellungen mit Sicherung, Server, Quellen mit geöffneter Quelle) mit axe-core (WCAG 2.2 A/AA und best-practice, hell und dunkel) und einem reinen Tastatur-Durchgang (Tab bis hinaus, Umschalt-Tab zurück, Rolle und Name aus dem Zugänglichkeitsbaum, sichtbarer Fokus, nichts Verborgenes erreichbar, Enter und Escape). Braucht `cd test && npm ci` (playwright-core und axe-core, nur Test-Abhängigkeiten, nicht in `dist/web`), Chromium (`npx playwright-core install chromium-headless-shell`) und einen Bau von `cinevia-server` (`CINEVIA_SERVER` oder `.build/debug`); fehlt etwas, wird er übersprungen, in der CI (`BARRIEREFREI_PFLICHT=1`) nicht. `BARRIEREFREI_ZEIGEN=1` gibt Tab-Folgen und axe-Ergebnisse je Ansicht aus. |
| `test/safari.html`, `test/safari.js` | Ablauftest im echten Browser, ohne WebDriver (siehe unten). |

Die Seite stellt `window.referenzWeb.zustand()` bereit. Das liefert nur Zahlen und Zustände (Ansicht,
Liste, Angebot, `readyState`, `currentTime`, Tonspuren, Fortschritt), nie Token oder Zugangs-URLs.

## Starten

Der Server sendet keine CORS-Kopfzeilen (siehe Befunde). Seite und API brauchen deshalb denselben
Ursprung. Später liefert der Server den Ordner selbst unter `/web` aus (das baut die Server-Sitzung).
Bis dahin übernimmt der Entwicklungsserver das:

```bash
cd clients/referenz-web
python3 werkzeuge/entwicklung.py --server https://pi.local:48443 \
    --pin rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ=
open http://127.0.0.1:8000/
```

Das Adressfeld bleibt leer, dann gilt derselbe Ursprung. `--pin` ist der `schluessel_fingerabdruck`
aus `GET /server`. Ohne `--pin` prüft der Entwicklungsserver den Schlüssel nicht und warnt.
Zugangs-URLs und Tokens maskiert er im Log (K6).

`python3 -m http.server` reicht nur, wenn der Server CORS erlaubt und der Browser dem Zertifikat
vertraut. Beides ist heute nicht der Fall.

Statt zu koppeln kann man unter „Token von Hand eintragen“ ein Token einsetzen, zum Beispiel eines aus
`cinevia-server token anlegen --name Web --rechte lesen,abspielen`.

### Ablauftest

```bash
python3 werkzeuge/entwicklung.py --server ... --pin ... \
    --pairing-log /pfad/zum/server.log --testbericht bericht.jsonl
open -a Safari "http://127.0.0.1:8000/test/safari.html?titel=tit-235&direkt=https://192.168.178.148:48443"
```

`test/safari.html` lädt die App im iframe (gleicher Ursprung) und bedient sie über das DOM: koppeln,
weiterblättern, suchen, Titel öffnen, aushandeln, abspielen, Tonspur wechseln, springen, pausieren,
neu laden und fortsetzen; vorher eine Tastaturrunde (jede Ansicht der Verwaltung: Fokus auf der
Ueberschrift, kein Element ohne Namen, kein positiver tabindex; Quelle oeffnen und mit Escape schliessen, Schritte
`tastatur`, `tastatur-escape`, `tastatur-escape-leer`). Danach löscht er den Fortschritt und entkoppelt sich, auch nach einem
Abbruch. Jeden Schritt meldet er als JSON-Zeile an `POST /_test/bericht`. Den Kopplungscode holt er über
`GET /_test/code` aus dem gespiegelten Server-Log (`ssh ... tail -F log > server.log`). Beide
Testendpunkte gibt es nur mit den beiden Schaltern.

Ein WebDriver-Lauf mit `safaridriver` würde `sudo safaridriver --enable` brauchen. Das ist auf dieser
VM nicht eingeschaltet, deshalb der Ablauftest ohne WebDriver.

### Untertitel im HLS

Der Server nennt alle Text-Untertitel (Spuren der MKV und Dateien wie `Film (2001).de.srt` daneben) in der
Gruppe `ut` mit `DEFAULT=NO`; welche beim Start läuft, entscheidet der Client (`kern/textspuren.js`): die
zuletzt gewählte Sprache (mit SDH, wenn es die gab), sonst erzwungene Einblendungen in der Sprache des Tons
(Auswahl zeigt „automatisch“; ein Tonwechsel nimmt die passende erzwungene Spur). „Aus“ merkt sich der Client
auch; erzwungene Einblendungen kommen dann trotzdem. Untertiteldateien tragen „(Datei)“ im Namen.

### Bilduntertitel

Spuren aus `GET /dateien/{id}/untertitel` mit `bilder` in `angeboten` stehen in der Untertitel-Auswahl als
„Bilder vom Server“. Gewählt holt der Client den Zeitplan; liest der Server die Spur noch (Abbilder, M2TS),
zeigt die Zeile darunter den Fortschritt und fragt nach `Retry-After` erneut. Die PNGs liegen als eigene
Ebene (`#bildtitel`) über dem Video, nach `aufloesung` auf das sichtbare Bild skaliert (Balken
berücksichtigt); geladen werden die gerade sichtbaren und die nächsten (bis 30 s), höchstens zwei zugleich,
zuletzt gebrauchte 24 bleiben. Ohne gewählte Untertitel nimmt der Client die erzwungene Bildspur in der
Tonsprache, sonst die einzige erzwungene (wie die App). `zustand().bildtitel` nennt Spur, Stand, Zahl der
Einträge und die sichtbaren Rechtecke in Pixeln.

Geprüft am 10.11.2026 in Safari 27 (Ablauftest `?titel=tit-15&sprung=5&suche=bildtitel`) gegen einen lokalen
Server mit einer MKV aus den Testmedien (H.264, AC-3, zwei VobSub-Spuren aus `dvd-pal-untertitel`, die
englische als erzwungen markiert, eine PGS-Spur aus `bdmv-untertitel`), abgespielt als HLS-Remux: die
erzwungene Spur 4 automatisch gewählt; alle drei Spuren sichtbar, Rechtecke im Inhaltsrechteck 672x378 bei
x=160 nachgerechnet (VobSub `x=100, y=460, 200x40` -> 253, 302, 187x26; PGS `x=100, y=900` -> 195, 315);
„Aus“ leert die Ebene.

## Abweichungen von konformitaet.md

| Nr. | Anforderung | Im Browser |
|---|---|---|
| K3 | Schlüssel pinnen (SPKI) | Geht im Browser nicht: die Seite sieht das Zertifikat nicht. Der Entwicklungsserver pinnt an ihrer Stelle; unter `/web` schützt die Verbindung, der der Nutzer beim ersten Aufruf vertraut hat. Den Fingerabdruck zeigt die Kopplungsansicht zum Vergleich an. |
| K4 | Token sicher ablegen | Es gibt keinen Schlüsselbund, nur `localStorage` (Schlüssel `referenz-web.verbindung`). „Entkoppeln“ widerruft das Token (`DELETE /tokens/{id}`) und löscht den Eintrag. |
| G7 | `User-Agent` mit Client und Version | Der Browser lässt `User-Agent` nicht setzen. Client und Version stehen in `client` der Kopplung (`referenz-web 0.1.0`). |
| – | Ereignisse (SSE) | Nicht eingebaut, der Ablauf braucht sie nicht. `EventSource` kann keinen `Authorization`-Kopf senden; mit `fetch` und einem Stream ginge es. |

## Befunde gegen den Pi (09.11.2026)

Server `https://192.168.178.148:48443`, Binary vom 08.11.2026, `erweiterungen: ["hls_remux"]`, 476 Titel.
Getestet mit Safari 27.0.1 (macOS 27 in der VM) und Chrome 156.

**CORS fehlt.** `OPTIONS` ergibt `405` mit `allow: GET, HEAD`, und keine Antwort trägt
`Access-Control-Allow-Origin`. Ein `fetch` mit `Authorization` von einem anderen Ursprung scheitert
deshalb schon am Preflight. Folge: Ohne Proxy oder `/web` am Server geht nichts.

**Selbst signiertes Zertifikat.** Schon bevor CORS eine Rolle spielt, verweigert der Browser die
Verbindung zum Pi. Safari meldet „TypeError: Load failed“, Chrome „Failed to fetch“. Ein `<img>` auf
dieselbe Adresse schlägt ebenfalls fehl, obwohl Bilder kein CORS brauchen; das weist auf das Zertifikat.
Das HLS-Angebot direkt im `<video>` (mit `zugang`, also ohne Kopf) endet mit `MediaError` 4. Ein Nutzer
müsste erst `https://<server>:48443/` öffnen und dem Zertifikat ausdrücklich vertrauen. Unter `/web`
geschieht das ohnehin beim ersten Aufruf, deshalb ist die Auslieferung durch den Server der richtige Weg.

**Safari: HLS geht.** Mit `tit-235` (MKV, H.264, sieben AC-3-Spuren, eine DTS-Spur, 19 Untertitel):

- Fähigkeiten: Container `mp4`, `hls`; Video `h264`, `hevc`, `av1`; HDR nur `sdr` (die VM hat keinen
  HDR-Bildschirm); Ton `aac`, `ac3`, `eac3`, `flac`, `opus`, `alac`; Untertitel `webvtt`.
- Aushandeln ergibt ein Angebot: `remux`/`hls`, eingeschränkt. Die DTS-Spur ist nicht abspielbar, und
  die 19 Untertitelspuren sind nicht im Remux.
- Wiedergabe in 1920×1080, Dauer 9872,9 s, `readyState` 4. Die Master-Playlist hat `EXT-X-VERSION:7`, eine
  AUDIO-Gruppe `ton-ac-3`, `CODECS="avc1.640029,ac-3"` und fMP4-Segmente zu etwa 6 s.
- `video.audioTracks` liefert alle 7 Spuren mit `language` in BCP 47 (`en`, `fr`, `de`, `it`, `es`,
  `th`). Die App aktiviert nach `navigator.languages` die deutsche Spur; der Wechsel auf eine andere
  läuft ohne Unterbrechung weiter.
- Ein Sprung auf 600 s und Pause gehen. Drei `PUT /fortschritt` mit `200` folgen, die Anzeige meldet
  „Fortschritt 10:02 gespeichert“. Nach dem Neuladen bietet die Titelansicht „Fortsetzen bei 10:02“ an.
- `video.textTracks` ist leer, weil der Remux keine Untertitel trägt.

**Chrome 156: kein Angebot für typische Dateien.** `canPlayType("application/vnd.apple.mpegurl")`
ergibt `"maybe"`, und `video/x-matroska` wird gemeldet. AC-3 und E-AC-3 kann Chrome nicht, nur `aac`,
`flac`, `opus`. Für `tit-235` gibt es deshalb kein Angebot („Keine Tonspur abspielbar (ac3, dts)“), mit dem
Vorschlag `ton_umwandeln` nach AAC. Kopplung, Liste und Suche gehen wie in Safari. Am Pi hat keiner der 476 Titel
AAC-Ton: 217 haben nur AC-3, 99 nur DTS, 57 AC-3 und DTS, 46 AC-3 und TrueHD, 18 DTS-HD und 16 keinen Ton. In Chrome spielt
dort also nichts ohne `ton_umwandeln`. Ob Chrome das HLS-Angebot nativ abspielt, bleibt mit einer
AAC-Fassung oder dem Pruefserver (docs/plattformen-analyse.md 5.1) zu prüfen. Firefox ist nicht getestet; es hat kein
natives HLS.

**Endpunkte, die am Pi fehlen.** `GET /dateien/{id}/kapitel` und `/dateien/{id}/untertitel` ergeben `404`
„Unbekannter Pfad“. Die App zeigt dann „Der Server kennt GET /dateien/{id}/kapitel nicht.“ Poster
(`/titel/{id}/bilder/poster`) gibt es auf main inzwischen, auf dem Pi noch nicht; die App zeigt heute
keine Poster.

## Spätere Optionen

- **hls.js** (MIT, ohne Abhängigkeiten) würde HLS in Chrome und Firefox über Media Source Extensions
  abspielen. Es ist absichtlich nicht eingebunden: keine Fremdpakete. Es hilft auch erst, wenn der Ton
  zum Browser passt; Chrome spielt AC-3 auch über MSE nicht (`isTypeSupported` steht im Befund unter
  `faehigkeiten.befund`). Einbinden ginge mit einer Zeile vor `starte()`: `if (!kannHls && Hls.isSupported())`
  `new Hls().loadSource(url)` und `attachMedia(video)`, sonst natives `<video>`.
- **Untertitel als WebVTT** im HLS (`EXT-X-MEDIA TYPE=SUBTITLES`) oder über `/dateien/{id}/untertitel`
  als `<track>`. Bild-Untertitel (PGS, VobSub) zeigt der Client seit Server-Sitzung 29 als eigene Ebene
  (Abschnitt Bilduntertitel).
- **Poster** in Liste und Titelansicht, sobald der Pi den Endpunkt hat.
