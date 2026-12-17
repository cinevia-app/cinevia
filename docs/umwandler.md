# Umwandler: Bewegungsglaettung auf 60 Bilder/s als zweite Fassung

Stand 08.11.2026, Zweig `umwandler`; seit dem Merge in main mit Dienst (`dienen`, Abschnitt 7). Spike fuer den optionalen Umwandler (docs/analyse.md 3 und 4,
docs/plattformen-analyse.md 5.6): Bewegungsglaettung, die das Abspielgeraet live nicht schafft, wird
vorab auf einem Mac im Netz gerechnet und als zweite Fassung desselben Titels abgelegt. Der Live-Weg in
der App ist ein anderer Strang; dieser Text beschreibt nur den Umwandler-Teil, die Messwerte auf dem
Mac Studio (M5 Max) und den Entwurf fuer die Einbindung in den Server.

## 1. Was gebaut ist

Neues ausfuehrbares Ziel `cinevia-umwandler` in `Package.swift` (nur `swift-argument-parser` als
Abhaengigkeit; weder Server noch Kern wurden angefasst). Plattformneutral sind Befehle, Matroska-Leser,
HDR-Metadaten und MP4-Nachbesserung; alles mit VideoToolbox und AVFoundation steht hinter `#if os(macOS)`
und baut auf Linux zu einem Programm, das nur `zeigen` kann.

    swift build -c release --product cinevia-umwandler
    .build/release/cinevia-umwandler glaetten <eingabe.mkv> <ausgabe.mp4> [--bildrate 59.94] [--modus hoheQualitaet|niedrigeLatenz]
                                               [--codec hevc] [--qualitaet 1-100 | --bitrate-mbit n] [--sekunden n] [--ueberschreiben]
    .build/release/cinevia-umwandler zeigen <datei.mkv>            Spuren, Bildrate, Farbangaben (Colour-Element)
    .build/release/cinevia-umwandler pruefen <datei.mp4> [--zaehlen]  was AVFoundation in der Ausgabe sieht

Kette in `Sources/filmhort-umwandler/Glaettung.swift`:

| Schritt | Baustein | Anmerkung |
|---|---|---|
| Lesen | eigener Matroska-Leser (`Matroska.swift`) oder `AVAssetReader` (`Quelle.swift`) | AVFoundation oeffnet keine MKV (-11828 "Cannot Open"), auch nicht die Testdateien; deshalb ein kleiner, nur lesender EBML-Leser: Spuren, CodecPrivate, Colour/MasteringMetadata, SimpleBlock/BlockGroup, alle drei Lacing-Arten, speicherabgebildet. Er ist eine Uebergangsloesung bis der gemeinsame Demuxer aus dem Kern kommt (docs/analyse.md 6.2, Baustein "EBML/Matroska-Demuxer"); er kennt keine Cues, Kapitel, Anhaenge und springt nicht. MP4/MOV gehen ueber `AVAssetReader` (gleiche Kette dahinter). |
| Formatbeschreibung | `CMVideoFormatDescriptionCreate` mit `hvcC`/`avcC` aus CodecPrivate plus Farb-Erweiterungen (Primaries, Transfer, Matrix, Mastering Display, Content Light Level) aus dem Colour-Element | HEVC-Pakete in Matroska sind laengenpraefixiert, genau was VideoToolbox will |
| Dekodieren | `VTDecompressionSession`, Ausgabe `x420` (10 Bit) bzw. `420v` (8 Bit), Flags Asynchronous + TemporalProcessing | Ausgabe in Anzeigereihenfolge; begrenzte Warteschlange (12 Bilder) als Gegendruck |
| Zwischenbilder | `VTFrameProcessor` mit `VTFrameRateConversionConfiguration` (macOS 15.4, Modus `hoheQualitaet`) oder `VTLowLatencyFrameInterpolationConfiguration` (macOS 26, Modus `niedrigeLatenz`) | Die Bildratenwandlung arbeitet ausschliesslich in `64RGBAHalf` (16-Bit-Gleitkomma-RGB), die Niedriglatenz-Variante nur in `420v` (8 Bit). Hin- und Rueckwandlung ueber `VTPixelTransferSession`; Quellbilder gehen unveraendert aus dem Decoder in den Encoder, nur berechnete Bilder machen den RGB-Umweg. |
| Kodieren | `VTCompressionSession` HEVC Main10 (Main bei 8-Bit-Quellen), Hardware, B-Bilder, Keyframe alle 2 s | Farb-Eigenschaften, `MasteringDisplayColorVolume`, `ContentLightLevelInfo`, `HDRMetadataInsertionMode = Auto`: die SEI landen im Bitstrom, `colr`/`mdcv`/`clli` im MP4. Fehlen Mastering-Angaben im Container, werden sie vom ersten dekodierten Bild (Anhaenge des Decoders aus den SEI) uebernommen. Bitrate: `--qualitaet` (nur wenn der Encoder `kVTCompressionPropertyKey_Quality` kennt) oder `--bitrate-mbit`, sonst 1,6 x Gesamtbitrate der Quelle. |
| Schreiben | `AVAssetWriter` MP4, Video und Ton durchgereicht, Abholung ueber `requestMediaDataWhenReady` | Ton kopiert: AC-3, E-AC-3, AAC (AAC mit ES_Descriptor als Cookie, sonst schreibt der Writer eine kaputte `esds`). TrueHD, DTS, DTS-HD, FLAC, PCM, Opus werden nicht kopiert, mit Hinweis (Auftrag `ton_umwandeln`, Abschnitt 5). Sprachkennung wandert mit. Untertitel und Kapitel kommen nicht mit (die App liest sie aus dem Original). |
| Nachbesserung | `MP4Nachbesserung.swift` | AVAssetWriter schreibt beim Durchreichen keine `dac3`/`dec3`-Boxen (ETSI TS 102 366 Annex F); ohne `dec3` uebersieht AVFoundation die E-AC-3-Spur ganz. Die Boxen werden aus dem ersten Rahmen abgeleitet (`Tonkopf.swift`) und ins `moov` nachgetragen. Dafuer liegt `moov` am Dateiende (`shouldOptimizeForNetworkUse = false`); Range-Auslieferung kostet damit einen Sprung ans Ende, was AVPlayer und Infuse beherrschen. |

Zeitraster: Ziel-PTS sind Brueche (59,94 = 1001/60000), Quellzeiten aus Matroska (auf 1 ms gerundet)
werden auf das Raster der `DefaultDuration` gezogen, wenn sie nah dran liegen. Je Quellbildpaar werden
alle Zielzeitpunkte im Intervall gebildet; Phase 0 nimmt das Quellbild unveraendert, alles andere
rechnet der Prozessor (bei 23,976 -> 59,94 abwechselnd Phasen 0/0,4/0,8 und 0,2/0,6; 1438 von 1799
Bildern der 30-s-Datei sind berechnet). `niedrigeLatenz` kann nur ganzzahlig vervielfachen
(23,976 -> 47,952 oder 71,928, nicht 59,94) und bricht sonst mit einer klaren Meldung ab.

## 2. Messung auf diesem Mac

Mac Studio M5 Max, 128 GiB, macOS 27.2, Xcode 27.1, Release-Build, kein ffmpeg. CPU-Zeit ueber
`getrusage` fuer den eigenen Prozess; Grafik- und Neural-Engine-Last sind darin nicht enthalten
(im Prozess laufen ANEServices-Threads: die Bildratenwandlung nutzt die Neural Engine).
Testdateien aus `filmhort-app-host/Testdaten` (synthetisch, 23,976 fps, HDR10 PQ BT.2020 mit Mastering
Display 1000/0,0001 cd/m2, MaxCLL 1000, MaxFALL 400).

| Lauf | Quelle | Ziel | Wand | Quellbilder/s | Zielbilder/s | s je Filmminute | x Echtzeit | CPU (Kerne) | Groesse |
|---|---|---|---|---|---|---|---|---|---|
| 1080p HDR10, hoheQualitaet | 720 Bilder 23,976 fps, 30,0 s, 24,9 MiB (6,6 MBit/s) | 1799 Bilder 59,94 fps, 1438 berechnet, HEVC Main10 11,1 MBit/s | 15,1-15,6 s | 46-48 | 116-120 | 30-31 | 1,93-1,99 | 0,96-0,97 | 43,1 MiB, 1,73 x |
| 2160p HDR10, hoheQualitaet | 240 Bilder 23,976 fps, 10,0 s, 21,1 MiB (17,2 MBit/s) | 599 Bilder 59,94 fps, 478 berechnet, Main10 28,3 MBit/s | 14,8 s | 16,2 | 40,5 | 88,7 | 0,68 | 0,78 | 34,6 MiB, 1,64 x |
| 2160p HDR10, hoheQualitaet, `--qualitaet 60` | wie oben | Main10 mit Quality 0,6: 55,4 MBit/s | 14,4 s | 16,6 | 41,5 | 86,4 | 0,69 | 0,74 | 66,5 MiB, 3,15 x |
| 720p H.264 SDR 25 -> 50, hoheQualitaet | 750 Bilder, 30,0 s, 10,9 MiB | 1499 Bilder, 749 berechnet, HEVC Main 4,9 MBit/s | 16,5 s | 45,5 | 91,0 | 32,9 | 1,82 | 0,84 | 18,0 MiB, 1,66 x |
| 720p H.264 SDR 25 -> 50, niedrigeLatenz | wie oben | wie oben | 3,9 s | 191 | 381 | 7,9 | 7,63 | 0,31 | 18,0 MiB |
| 1080p HDR10 23,976 -> 47,952, niedrigeLatenz | wie Zeile 1 | 1439 Bilder, 719 berechnet, Main10 11,1 MBit/s | 8,4 s | 86 | 172 | 16,7 | 3,59 | 0,25 | 43,1 MiB |
| MP4-Eingabe (eigene 60p-Ausgabe) 59,94 -> 119,88, AVAssetReader-Pfad, 3,5 s | 210 Bilder 1080p | 419 Bilder 119,88 fps | 4,8 s | 44 | 88 | 82 | 0,73 | 0,86 | 19,3 MBit/s |

Lesart:

- `hoheQualitaet` (optischer Fluss) schafft bei 1080p rund 46 Quellbilder/s unabhaengig vom Codec der
  Quelle (HEVC 10 Bit und H.264 8 Bit gleich schnell); der Prozessor ist der Engpass, nicht Decoder oder
  Encoder. 2160p kostet das 2,9-fache (16 Quellbilder/s), also etwa linear zur Pixelzahl (4 x) mit etwas
  Gewinn durch feste Kosten.
- Die CPU-Last liegt bei knapp einem Kern (Decoder-Thread, Pixelkopien, Writer); die eigentliche Arbeit
  leisten Grafik und Neural Engine, die `getrusage` nicht sieht. Der Mac bleibt dabei bedienbar.
- `niedrigeLatenz` ist 4-8 x schneller, rechnet aber in 8 Bit 4:2:0 und nur ganzzahlige Vielfache;
  fuer 23,976 -> 59,94 ungeeignet, fuer 25 -> 50 und 29,97 -> 59,94 moeglich (SDR ohne Einschraenkung).
- Zweiter 1080p-Lauf (Streuung) lag 3 % neben dem ersten.
- `--qualitaet 60` greift beim Hardware-HEVC (Encoder kennt `kVTCompressionPropertyKey_Quality`), liefert
  bei 2160p aber 55 MBit/s, das Doppelte der Bitraten-Vorgabe; die Qualitaetsstufe ist deshalb eher fuer
  Sichtpruefungen, die Bitrate fuer den Regelbetrieb.
- Bei der 2160p-Testdatei fehlen die Mastering-Angaben im Container; der Decoder liefert sie aus den SEI
  des Bitstroms (Anhaenge am ersten Bild), die Ausgabe traegt sie wieder (dort steht 1000/0,0005 cd/m2,
  so wie es im Bitstrom der Testdatei steht).
- Im Prozess laufen waehrend der Berechnung mehrere ANEServices-Threads, die Bildratenwandlung nutzt also
  die Neural Engine; auf einem Intel-Mac oder in einer VM ohne ANE ist mit deutlich weniger zu rechnen
  (nicht gemessen).

Pruefung der Ausgabe mit `pruefen --zaehlen` (AVFoundation liest die Formatbeschreibung):
`hvc1`, HEVC Profil 2 (Main10), 10 Bit, 59,940 fps nominell und aus den Zeitstempeln, Primaries
BT.2020, Transfer PQ, Matrix BT.2020, Mastering Display und Content Light Level identisch zur
Eingabe, alle Tonspuren mit Kanalzahl und Sprache. Fuer die 2160p-Datei ohne Mastering-Angaben im
Container siehe die Zeile in der Tabelle.

## 3. Schaetzung fuer einen 2-Stunden-Film

Aus "Sekunden je Filmminute" (hoheQualitaet, 23,976 -> 59,94) fuer 120 Minuten Film auf diesem Mac:

| | 1080p | 2160p |
|---|---|---|
| Rechenzeit `hoheQualitaet` | 60-62 min (1,9-2,0 x Echtzeit) | 173-178 min, knapp 3 h (0,68 x Echtzeit) |
| Rechenzeit `niedrigeLatenz` (nur ganzzahlig, 8 Bit) | 33 min bei 47,952 | nicht gemessen, geschaetzt 95-100 min |
| Bilder | 172.627 Quell- -> 431.568 Zielbilder | gleich |
| Videodaten bei Vorgabe (16 bzw. 40 MBit/s gedeckelt) | 14,4 GB | 36 GB |
| Videodaten bei 1,6 x Quelle ohne Deckel (Blu-ray 25 MBit/s, UHD 60 MBit/s) | 36 GB (40 MBit/s) | 86 GB (96 MBit/s), ueber Level 5.1 Main tier |
| Ton (kopiert, AC-3 5.1 + E-AC-3) | 0,7 GB | 0,7 GB |

Die Bitraten-Vorgabe `1,6 x Quelle` ist deshalb nach Aufloesung gedeckelt (2160p 40, 1080p 16, darunter
8 MBit/s); echte Blu-rays und UHDs haben hoehere Quellbitraten als die Testdateien, und HEVC bei 60p
braucht fuer Zwischenbilder (B-Bilder, bewegungskompensiert gut vorhersagbar) weniger als das
Verhaeltnis der Bildzahlen. Ob 40 MBit/s fuer eine UHD-Umwandlung sichtbar reichen, ist eine
Sichtpruefung auf dem Fernseher (offen).

Fuer eine Sammlung: 100 Filme 1080p ergeben 1,4 TB Rechenzeit 100 h; 50 UHDs 1,8 TB und 150 h. Der
Umwandler laeuft als Hintergrundauftrag ueber Nacht; ein Mac mini M4 duerfte bei gleicher Neural Engine
aehnlich schnell sein wie der M5 Max, weil die Grafikkerne hier kaum zaehlen (zu pruefen).

Grenzen:

- **Dolby Vision geht verloren.** Der Decoder liefert nur das Basisbild (HDR10); RPU und Enhancement Layer
  werden weder gelesen noch neu erzeugt. Die zweite Fassung ist immer HDR10 (`hdr: [hdr10]`), auch wenn
  das Original `dv7`/`dv8` traegt. HDR10+ (dynamische Metadaten) ebenso.
- **Qualitaetsverlust durch Neukodierung.** Jedes Quellbild wird neu kodiert (Hardware-HEVC mit
  B-Bildern, kein zweiter Durchgang); berechnete Bilder machen zusaetzlich den Umweg ueber 16-Bit-RGB.
  Mit 1,6 x Quellbitrate ist der Verlust gering, aber vorhanden; Bitrate und `--qualitaet` sind
  Stellschrauben. Der Modus `niedrigeLatenz` rechnet in 8 Bit und ist fuer HDR nicht zu empfehlen (Banding).
- **Artefakte der Zwischenbildrechnung** an Schnitten, bei schnellen Bewegungen, Untertiteln im Bild und
  Abspann; der Prozessor bekommt Schnitte nicht gemeldet (`submissionMode` ist immer `sequential`),
  eine Schnitt-Erkennung ueber Bilddifferenz fehlt noch.
- **Ton:** nur AC-3, E-AC-3, AAC kommen mit. TrueHD/DTS-HD brauchen `ton_umwandeln` (Abschnitt 5) oder
  die App spielt den Ton aus dem Original (gleiche Zeitbasis, Ausgabe-PTS 0 = erstes Quellbild).
- **Untertitel, Kapitel, Mehrfach-Playlists** kommen nicht mit; die App nimmt sie aus dem Original
  (gleiche Zeitbasis). Abbilder (`.iso`, `.img`, BDMV) sind noch keine Eingabe: das kommt mit dem
  Demuxer aus dem Kern.
- **Nur macOS 15.4+** fuer `hoheQualitaet`, macOS 26 fuer `niedrigeLatenz`; auf x86-Linux gaebe es
  keine vergleichbare Bildratenwandlung ohne ffmpeg (`minterpolate` ist um Groessenordnungen langsamer).
- **Aufloesung:** die Konfiguration nimmt bis 8192x4320; 2160p ist geprueft, 1080p-Quellen werden nicht
  hochskaliert.

## 4. Einbindung in den Server (Entwurf)

Grundsatz aus docs/analyse.md 3: der Server dekodiert und transkodiert nie. Der Umwandler ist ein eigenes
Programm auf einem starken Rechner, holt sich Auftraege und legt Ergebnisse als Datei neben das Original;
der Server nimmt sie als weitere Fassung in den Katalog.

### 4.1 Auftragsart `glaetten`

`AuftragArt` in `protokoll/openapi.yaml` bekommt `glaetten` (und `ton_umwandeln`, Abschnitt 5). Anlage
ueber `POST /auftraege` (Recht `pflegen`), gebunden an eine Datei (`datei_id`), damit bei mehreren
Fassungen klar ist, welche gerechnet wird:

    POST /api/v1/auftraege
    { "art": "glaetten", "titel_id": "tit-0004", "datei_id": "dat-0005",
      "ziel": { "container": "mp4", "video": "hevc", "bildrate": 59.94 },
      "parameter": { "modus": "hoheQualitaet", "qualitaet": 60 } }

`ziel` wird um `bildrate` (Zahl) erweitert; `parameter.modus` und `parameter.qualitaet` bzw.
`parameter.bitrate` sind artspezifisch. Der Server prueft beim Anlegen: Datei ist `mkv` oder `mp4`
(spaeter auch Abbilder), Video `hevc` oder `h264`, Bildrate der Quelle kleiner als `ziel.bildrate`,
und es gibt noch keine Fassung mit `technik.video.bildrate >= ziel.bildrate` und `herkunft: umwandler`
(sonst `409` mit Verweis auf die vorhandene Fassung). Die App bietet den Auftrag dort an, wo sie heute
die Live-Glaettung einschaltet: "Geraet schafft die Berechnung nicht live, vorab berechnen lassen?"

### 4.2 Abholen, Fortschritt, Ergebnis

Der Umwandler laeuft als Daemon (`cinevia-umwandler dienen --server https://pi:8443 --token ...`,
gebaut, Abschnitt 7) mit Recht `umwandeln` und fragt per Long Polling:

    POST /api/v1/auftraege/abholen
    { "kann": { "video": ["hevc"], "audio": ["ac3", "eac3", "aac"], "arten": ["glaetten"],
                "bildrate_max": 120, "aufloesung_max": { "breite": 8192, "hoehe": 4320 } },
      "frist": 600 }

`AuftragAbholung.kann` bekommt dafuer `arten` (Liste von `AuftragArt`), `bildrate_max` und
`aufloesung_max`; so holt ein Mac mit macOS 15.4 nur, was er rechnen kann, und ein spaeterer Linux-
Umwandler mit ffmpeg nur `ton_umwandeln`. Die Antwort ist der `Auftrag` mit `bearbeiter` = Name des
Umwandlers. Zusaetzlich braucht der Umwandler den Speicherort der Quelle und ein Ziel zum Schreiben:

- Lesen ueber `GET /dateien/{id}/stream` (Range, Token mit `umwandeln` darf das) oder, wenn der Mac die
  Quelle gemountet hat (NFS/SMB, `Speicherort.pfad` relativ zur Quelle plus ein lokaler Mount-Pfad in der
  Umwandler-Konfiguration), direkt vom Dateisystem. Der Matroska-Leser arbeitet speicherabgebildet, also
  lokal oder ueber einen Mount; fuer HTTP-Range braeuchte er eine Lesequelle mit Sprungfunktion (kommt mit
  dem Kern-Demuxer). Empfehlung fuer den Anfang: Mount, wie heute beim Einlesen.
- Schreiben neben das Original ueber denselben Mount (Abschnitt 4.3). Ohne Mount: `PUT /auftraege/{id}/ergebnis`
  als Upload in den Quellordner, den der Server entgegennimmt und ablegt (neuer Endpunkt, Recht `umwandeln`;
  bei 20-40 GB je Film besser erst in einer zweiten Stufe).

Fortschritt alle 2-5 s ueber `PUT /auftraege/{id}/fortschritt` mit `fortschritt` (Anteil der Filmzeit)
und `meldung` (z. B. "Bild 41200 -> 103000, 46 Quellbilder/s, 1,9 x Echtzeit"), was die Frist
verlaengert; der Server reicht das als Ereignis `auftrag.geaendert` weiter. Die erste Meldung kommt sofort nach
dem Abholen und bestaetigt den Empfang (`empfang_bestaetigen`, Server-Sitzung 52, siehe "Empfang bestaetigen" unten). Am Ende `status: fertig`
mit `ergebnis_datei_id`, sobald der Server die neue Datei eingelesen hat (siehe 4.3), oder
`status: fehler` mit `meldung` (z. B. "Ton truehd nicht kopierbar" als Hinweis, kein Fehler;
"VTFrameRateConversionConfiguration nicht verfuegbar" als Fehler). Bricht der Umwandler ab oder
verstreicht die Frist, faellt der Auftrag auf `wartet` zurueck; eine halb geschriebene Ausgabe
(`<Datei>.60p.mp4.teil`) wird beim naechsten Versuch ueberschrieben.

### 4.3 Speicherort, Namensschema, Katalog

Ergebnis liegt im selben Ordner wie das Original, Name `<Datei ohne Endung>.60p.mp4` (bei 50 fps
`.50p.mp4`, bei 120 `.120p.mp4`; die Zahl ist die gerundete Zielbildrate). Geschrieben wird nach
`<Name>.teil`, am Ende umbenannt, damit der Scanner nie eine halbe Datei sieht. MP4 statt MKV, weil
AVAssetWriter MP4 schreibt und AVPlayer/Fremd-Clients MP4 ohne Remux spielen; MKV als Ausgabe kommt
mit einem eigenen Muxer im Kern, dann auch mit TrueHD/DTS-Kopie und Untertiteln.

Der Scanner erkennt `*.<n>p.mp4` neben einer vorhandenen Datei als Fassung desselben Titels
(nicht als neuen Titel, auch nicht als Fehlzuordnung), legt sie als `Datei` mit `rolle: umwandlung`,
`abgeleitet_von: <Original-ID>`, `bezeichnung: "60p geglaettet"` an und setzt in `technik.video`
die gemessene `bildrate` (59.94). Neu im Schema `Datei`: `herkunft` mit `original | umwandler | import`
(Standard `original`), damit Clients und Aufbewahrung Umwandlungen sicher erkennen, auch ohne
Namensschema. `technik.video.bildrate` gibt es schon; `hdr` ist `[hdr10]`, nie `dv*`.

Sidecar `<Titel>.filmhort.json` (docs/analyse.md 4.1) vermerkt die Fassung ebenfalls, mit Auftragsparametern
(Modus, Qualitaet, Umwandler-Version), damit ein spaeteres Neurechnen nach besserem Algorithmus
(`VTFrameRateConversionConfiguration.Revision`) weiss, was da liegt.

### 4.4 Auswahl beim Abspielen

`POST /wiedergabe/aushandeln` bekommt in den Client-Faehigkeiten `bildrate_glaettung: live | vorab | keine`
und `bildrate_max` (was das Geraet ausgeben kann, Apple TV 4K: 60). Antwortet der Client `vorab`, rangiert
der Server die Fassung mit `herkunft: umwandler` und passender `bildrate` vor dem Original
(`art: umwandlung` im `Angebot`, `einschraenkungen: [{code: hdr_rueckfall, text: "Dolby Vision nur im
Original"}]`, wenn das Original DV traegt). Der Ton kommt aus der Fassung, wenn sie die gewuenschte Spur
traegt, sonst spielt die App das Video der Fassung und den Ton aus dem Original (gleiche Zeitbasis).

### 4.5 Aufbewahrung

Umwandlungen sind abgeleitete Daten und jederzeit neu rechenbar. Regeln (Konfiguration des Servers,
`umwandlungen.aufbewahrung`):

- Standard: behalten, solange das Original da ist. Verschwindet das Original (Scanner: `erreichbar: false`
  laenger als 30 Tage oder vom Nutzer geloescht), wird die Umwandlung als verwaist gemeldet und nach
  weiteren 30 Tagen geloescht.
- Optional Platzgrenze je Quelle (z. B. 500 GB fuer Umwandlungen); darueber loescht der Server die am
  laengsten nicht gespielte Umwandlung (`fortschritt.zuletzt`), nie Originale.
- Neurechnen nach Algorithmus-Revision nur auf Anforderung (Auftrag mit `parameter.erneuern: true`).
- Groessenordnung: Abschnitt 3; bei 1,6 x Quellbitrate kostet jede geglaettete UHD rund 1,6 x das Original.

## 5. Zweiter Auftragstyp `ton_umwandeln` (nur beschrieben)

TrueHD und DTS-HD MA kann MP4 nicht tragen und Browser, Tizen, webOS koennen sie nicht dekodieren
(docs/plattformen-analyse.md 5.6). Ein Auftrag `ton_umwandeln` erzeugt aus einer Datei eine zusaetzliche
Tonspur `E-AC-3` (bis 7.1, 48 kHz, 768 kBit/s) oder `AAC`:

    { "art": "ton_umwandeln", "datei_id": "dat-0005", "ziel": { "audio": "eac3", "spuren": [1] } }

Der Umwandler laeuft dafuer auf dem Pi oder jedem Linux-Rechner und ruft ffmpeg als externes Programm
auf (`ffmpeg -i <quelle> -map 0:a:0 -c:a eac3 -b:a 768k <datei>.de.eac3.mka`); ffmpeg wird nur
aufgerufen, nicht gelinkt, der Apache-Server bleibt frei von GPL-Code. Audio-Transkodierung schafft der
Pi 5 in Software deutlich schneller als Echtzeit (TrueHD 7.1 -> E-AC-3 grob 10-20 x). Ergebnis ist eine
reine Tondatei neben dem Original (`<Datei>.<sprache>.eac3.mka` oder `.mp4`), im Katalog eine
`AudioSpur` mit `herkunft: umwandler` an derselben `Datei`, die der Server beim Aushandeln als
zusaetzliche Spur anbietet; die App spielt Video aus dem Original und Ton aus der Nebendatei. Fuer die
geglaettete Fassung heisst das: `glaetten` kopiert, was MP4 traegt, und `ton_umwandeln` liefert den
Rest als Nebendatei; alternativ kann `glaetten` eine vorhandene E-AC-3-Nebendatei gleich mit einmuxen
(Parameter `ton_aus: [dat-...]`). Auf dem Mac koennte `ton_umwandeln` auch ueber AudioToolbox laufen
(AAC ja, E-AC-3-Encoder gibt es dort nicht), deshalb ffmpeg auf dem Pi als erster Weg.

## 6. Offen

1. Schnitt-Erkennung vor dem Prozessor (Bilddifferenz, dann `submissionMode: random` und keine Zwischenbilder
   ueber den Schnitt), sonst Geisterbilder an harten Schnitten.
2. Bitraten-Vorgabe: 1,6 x Quelle ist eine Setzung; Sichtpruefung auf dem Fernseher steht aus, ebenso
   ob `--qualitaet` beim Hardware-HEVC greift (Messreihe).
3. MKV-Ausgabe und TrueHD/DTS-Kopie brauchen den Muxer aus dem Kern; bis dahin MP4 plus `ton_umwandeln`.
4. Abbilder als Eingabe (Playlist aus MPLS/CLPI, M2TS-Demuxer) erst mit dem Kern-Demuxer.
5. ~~Daemon-Betrieb (`dienen`)~~: gebaut (Abschnitt 7). Offen: `bildrate_max`/`aufloesung_max` in
   `kann`, Schnitt-Erkennung, Neurechnen nach Revision.
6. Protokoll-Aenderungen fuer die Protokoll-Sitzung: `AuftragArt` + `glaetten`, `ton_umwandeln`;
   `AuftragAnlage.ziel.bildrate`; `AuftragAbholung.kann.arten|bildrate_max|aufloesung_max`;
   `Datei.herkunft`; `Faehigkeiten.bildrate_glaettung|bildrate_max`; Grund-Code `hdr_rueckfall` gibt es schon.
7. `VTFrameRateConversionConfiguration` ist auf macOS 15.4 und iOS 26 verfuegbar, nicht auf tvOS: der
   Live-Weg in der App laeuft auf dem Apple TV also nicht ueber dieses API (Hinweis fuer den anderen Strang).

## 7. Dienst: `cinevia-umwandler dienen`

    cinevia-umwandler dienen --server https://pi.local:8443 --token-datei ~/.umwandler-token \
        --schluessel <schluessel_fingerabdruck> [--quelle-mount /Volumes/Filme | qu-filme=/Volumes/Filme ...] \
        [--arbeitsordner <ordner>] [--ffmpeg <pfad>] [--frist 600] [--einmal] \
        [--platz-mindestens 20] [--log <datei> [--log-groesse 10]] [--parallel N]

- **Token** mit `lesen,abspielen,umwandeln` (`cinevia-server token anlegen --name "Umwandler Studio"
  --rechte lesen,abspielen,umwandeln`). `--token-datei` haelt es aus der Prozessliste; an curl geht es
  ueber stdin (`-K -`).
- **HTTP ueber curl** als externes Programm, mit `--pinnedpubkey` auf `schluessel_fingerabdruck`
  (aus `GET /api/v1/server` oder der Startausgabe des Servers). Ohne `--schluessel` prueft curl das
  Zertifikat wie das System. Kein FoundationNetworking; der Umwandler baut auch statisch fuer Linux
  (`scripts/baue-linux.sh`, 56 MB wegen `Process` und der vollen Foundation).
- **Was er abholt** (`kann.arten`, Erweiterung des Servers): `glaetten` nur auf macOS ab 15.4
  (`kann.video: [hevc]`), `ton_umwandeln`, wenn ffmpeg da ist (`kann.audio: [eac3, ac3, aac, flac, pcm]`).
  `video_umwandeln`, wenn ffmpeg libx264 hat (`ffmpeg -encoders`; `kann.video: [h264]`, Abschnitt 9);
  `vorschaubild`, wenn ffmpeg da ist (Abschnitt 10).
  Ein Linux-Rechner oder der Pi mit ffmpeg holt also Ton- und DVD-Auftraege, kein Glaetten.
- **`glaetten`** startet den eigenen Befehl `glaetten` als Unterprozess (`--bildrate` aus dem Auftrag,
  `modus`, `qualitaet`, `bitrate_mbit` falls gesetzt) und liest dessen Fortschritt von stderr. Als
  Unterprozess, damit ein Abbruch VideoToolbox sicher beendet. Braucht die Datei: ohne Mount laedt er
  das Original erst ins Arbeitsverzeichnis (`-C -`, fortsetzbar) und loescht es danach.
- **`ton_umwandeln`** ruft ffmpeg auf: `-map 0 -c copy`, fuer jede Spur aus `parameter.spuren`
  `-c:a:<k> eac3 -b:a:<k> 640k -ar:a:<k> 48000` und bei mehr als 6 Kanaelen `-ac:a:<k> 6` (ffmpegs
  E-AC-3 und AC-3 tragen hoechstens 5.1; `parameter.kanaele` geht vor). `<k>` ist die Stelle der Spur in
  `technik.audio`. Video, alle anderen Ton- und Untertitelspuren, Kapitel und Anhaenge bleiben, wie sie
  sind. Ohne Mount liest ffmpeg das Original als Strom vom Server (`curl | ffmpeg -i pipe:0`), ohne
  Zwischenkopie. Fortschritt aus `-progress pipe:1` gegen `technik.dauer`.
- **Ergebnis mit `--quelle-mount`:** neben das Original, `<Name>.eac3.mkv` (bzw. `.flac.mkv`, ...) oder
  `<Name>.60p.mp4`; gibt es den Namen schon, mit der Auftragskennung (`<Name>.60p.auf-7.mp4`).
  Geschrieben wird `<Name>.teil`, dann `PUT /auftraege/{id}/ergebnis` mit `{"pfad": ...}`; der Server
  prueft, benennt um und traegt die Fassung ein (docs/server.md, Auftraege). Ohne Mount: Ergebnis im
  Arbeitsverzeichnis, dann Hochladen (`curl -T`); der Server legt es in `.umwandlungen/`.
- **Fortschritt** alle 5 s (`PUT /fortschritt`, verlaengert die Frist). `409` oder `404` darauf heisst:
  der Auftrag ist abgebrochen oder vergeben; der Umwandler beendet ffmpeg bzw. `glaetten` und loescht
  die halbe Ausgabe. Fehler gehen als `status: fehler` mit der letzten Zeile von ffmpeg bzw. `glaetten`.
- **Empfang bestaetigen** (Server-Sitzung 52): der Umwandler schickt beim Abholen `empfang_bestaetigen: true` und
  meldet sofort nach dem Empfang, noch vor jeder Arbeit, `status: laeuft, fortschritt: 0, meldung: "Angenommen"`.
  Antwortet der Server darauf `404` oder `409` (die Bestaetigung kam erst nach 5 s, der Auftrag ist schon wieder
  `wartet` oder bei einem anderen: `409 auftrag_neu_vergeben`), faengt er nicht an ("am Server nicht mehr
  zugeteilt, nicht begonnen") und holt neu ab. Ist der Server in dem Moment nicht erreichbar, beginnt er trotzdem;
  die naechste Meldung nach 5 s zeigt, ob der Auftrag noch seiner ist (sonst Abbruch wie unten). Damit haengt ein
  Auftrag nach dem Ende eines Umwandlers, das genau in die Antwort faellt, hoechstens 5 s statt bis zur Frist (600 s).
  Ein Server ohne die Erweiterung uebergeht das Feld; die erste Meldung schadet dort nicht. Test `DienstTests`
  (`bestaetigungZuSpaet`, erste Meldung in `tonUeberMount`).
- **SIGINT/SIGTERM:** laufende Arbeit abbrechen, aufraeumen, den Auftrag am Server freigeben
  (`status: wartet`, "Umwandler getrennt, wartet auf Wiederaufnahme"), Ende. Er ist sofort wieder
  vergebbar; fertige Abschnitte von `video_umwandeln` bleiben im Arbeitsordner fuer die Fortsetzung.
- **Absturz oder Stromausfall mitten im Auftrag** (Server-Sitzung 41): solange er an einem Auftrag
  arbeitet, steht der in `<arbeitsordner>/laufend.json` (Kennung und, mit Mount, das eigene
  `<Name>.teil` in der Quelle). Beim naechsten Start, sobald der Server antwortet, und dann stuendlich
  klaert er, was dort steht:
  - `laeuft` und das Ergebnis ist schon angenommen (nur `fertig` kam nicht mehr an): `fertig` melden;
  - `laeuft` und noch ihm zugeteilt: eigenes `.teil` loeschen, Auftrag freigeben (`wartet`), dann wie
    jeder andere wieder abholen. So beginnt er sofort neu statt nach Ablauf der Frist; `video_umwandeln`
    setzt bei den fertigen Abschnitten fort;
  - `fertig`, `fehler`, `abgebrochen` oder unbekannt: eigenes `.teil` loeschen, Eintrag weg;
  - einem anderen Umwandler zugeteilt oder `wartet`: nichts anfassen (wer ihn holt, schreibt dasselbe
    `.teil` neu).
  Ein Ergebnis entsteht so hoechstens einmal: der Server vergibt einen Auftrag mit angenommenem Ergebnis
  nicht wieder (Frist abgelaufen oder `wartet` gemeldet: `fertig`), und faellt er selbst zwischen
  Umbenennen von `.teil` und Eintragen aus, traegt er das Ergebnis beim Start nach (docs/server.md,
  Auftraege). Ende zu Ende geprueft mit `scripts/pruefe-neustart-umwandler.sh` (lokal, braucht
  `pruefen/testmedien`): kill -9 von Umwandler und Server mitten im Auftrag, dann eine Umwandler-Attrappe
  ueber curl, die nach dem Hochladen abstuerzt.
- **Original in Bewegung** (Server-Sitzung 41): verschiebt oder loescht jemand das Original, waehrend
  der Umwandler es laedt, antwortet der Server `503 datei_in_bewegung` mit `Retry-After`; curl wartet
  das ab (`--retry`) und laedt weiter, nach dem Einlesen unter derselben Kennung. Ist es endgueltig weg
  (`404`), endet der Auftrag als `fehler` mit `meldung_code: datei_fehlt`, der Arbeitsordner wird
  geleert. Solange das Original fehlt oder sich bewegt, vergibt der Server den Auftrag nicht
  (`meldung_code: wartet_auf_datei`).
- **Verbindungsfehler** beim Abholen: neuer Versuch nach 10 s, die Pause verdoppelt sich bis 300 s;
  antwortet der Server wieder, steht "Server wieder erreichbar" im Log und die Pause ist wieder 10 s.
  Falsches Token oder fehlende Rechte: Ende mit Meldung.
- **Server weg waehrend der Arbeit** (Neustart, Netz, Antwort 5xx oder 429): der Umwandler rechnet
  weiter ("Server nicht erreichbar (...), rechne weiter") und meldet, sobald der Server wieder antwortet
  ("Server wieder erreichbar nach ..., melde weiter"). Der Server haelt laufende Auftraege mit ihrer Frist
  ueber einen Neustart; erst nach Ablauf der Frist gibt er den Auftrag frei (dann `409`, der Umwandler
  bricht ab). Ergebnis hochladen bzw. melden, `fertig` und `fehler` wiederholt er mit derselben
  wachsenden Pause, bis die Frist (`--frist`) um ist. Seit Server-Sitzung 47 auch das Herunterladen des
  Originals (fortgesetzt mit `-C -`), die Bereiche des Titelstroms (`video_umwandeln`, `vorschaubild`) und
  `GET /dateien/{id}` vor der Arbeit ("Herunterladen ...: ...; neuer Versuch in n s"); vorher endete ein
  Auftrag als `fehler`, wenn der Server genau beim Herunterladen neu startete (Pipeline 29991). Nicht
  wiederholbar ist der Strom nach ffmpeg (`ton_umwandeln` ohne Mount): bricht er ab, endet der Auftrag mit
  `fehler` und laesst sich wiederholen.
- **Platz:** unter `--platz-mindestens` GB frei (Standard 20) im Arbeitsordner oder auf einem Mount
  holt er nichts ab, schreibt einmal `platz_knapp` ins Log ("Platz knapp in ...: 12,3 GB frei, mindestens
  20 GB") und schaut alle 5 Minuten wieder nach; ein laufender Auftrag rechnet zu Ende. Mit `--einmal`
  endet er stattdessen mit Fehler. `--platz-mindestens 0` schaltet die Pruefung ab.
- **Aufraeumen:** beim Start und dann stuendlich sieht er sich im Arbeitsordner die Reste an
  (`auf-<n>.*`: halbe Downloads, Abschnitte von `video_umwandeln`) und fragt den Server nach dem
  Auftrag. Ist er `fertig`, `fehler`, `abgebrochen` oder unbekannt (404), loescht er die Reste und
  schreibt die Groesse ins Log. Reste eines Auftrags, der noch `wartet` oder `laeuft`, bleiben (dort setzt
  ein Umwandler wieder an).
- **Log:** ohne `--log` auf stdout, mit Zeitstempel (ISO 8601), unter systemd ohne (das Journal hat
  eigene). Mit `--log <datei>` in die Datei, ab `--log-groesse` MB (Standard 10) nach `<datei>.1`
  gedreht; mehr als eine alte Datei bleibt nicht.
- **Fehlgeschlagene Auftraege** stehen am Server mit `meldung` und `meldung_code`
  (`GET /auftraege?status=fehler`); `POST /auftraege/{id}/wiederholen` (Recht `pflegen`) legt den
  gleichen Auftrag neu an (docs/betrieb.md 4).

Gemessen in der VM (Apple Virtual Machine, macOS 27, ffmpeg 8 aus Homebrew), Server lokal mit TLS:

| Auftrag | Eingabe | Ergebnis | Zeit |
|---|---|---|---|
| `ton_umwandeln` eac3, Mount | Dune (2021), 35,9 GB, 2:35:26, TrueHD 7.1 eng und deu | beide Spuren E-AC-3 5.1 640k, 48 kHz; AC-3 und 3 PGS kopiert; 29,6 GB | 208 s (45 x Echtzeit), 80 MB Speicher |
| `ton_umwandeln` eac3, Mount | 2 s Testfilm, DTS 5.1 | `Kleiner Film (2024).eac3.mkv` neben dem Original, Fassung `Ton E-AC-3` | unter 1 s |
| `ton_umwandeln` flac, ohne Mount | wie oben | Strom vom Server, Hochladen nach `.umwandlungen/` | unter 1 s |
| `glaetten`, ohne Mount | wie oben | Fehler an den Server: `VTFrameProcessor.startSession ... error -19730` (die VM hat keinen Zugriff auf die Bildratenwandlung) | |
| falscher `--schluessel` | | curl: `public key does not match pinned public key`, Ende | |

Echtes Glaetten mit `dienen` steht aus: es braucht einen physischen Mac (docs/offen.md 26).

Tests: `Tests/FilmhortUmwandlerTests` gegen einen Schein-Server (SocketHTTP aus FilmhortMCP) mit echtem
ffmpeg: Ton ueber Mount und ueber HTTP, Fehler von ffmpeg, Glaetten mit Schein-Ausfuehrer ohne Mount,
Abbruch durch den Server (409), falsches Token, leerer Poll, Abbruch eines Unterprozesses;
`VideoumwandlungTests` fuer Abschnitt 9; `DauerbetriebTests`: Server startet waehrend der Arbeit neu
(Umwandler rechnet weiter und meldet fertig), Server beim Start nicht da (Abholen mit wachsender Pause),
`platz_knapp`, Aufraeumen des Arbeitsordners, Drehen des Logs, `neustartNachAbsturz` (laufend.json).

## 8. Ablauf auf dem Pi: Ton von Mad Max umwandeln

Server auf dem Pi: `/tmp/cinevia-server-neu`, Port 48443, Daten `/tmp/filmhort-daten-neu`, Quelle
`/mnt/raid/film-sicherung/mediathek`. Umwandler: `/tmp/cinevia-umwandler`, ffmpeg 7.1.5 aus dem
System. Auf Linux holt der Umwandler nur `ton_umwandeln` (kein `glaetten`).

**1. Zwei Tokens anlegen** (am Pi, der Server darf dabei laufen):

    /tmp/cinevia-server-neu token anlegen --daten /tmp/filmhort-daten-neu \
        --name "Umwandler Pi" --rechte lesen,abspielen,umwandeln
    /tmp/cinevia-server-neu token anlegen --daten /tmp/filmhort-daten-neu \
        --name "Pflege" --rechte lesen,pflegen

- Das Umwandler-Token braucht genau `lesen,abspielen,umwandeln`: `abspielen` fuer den Strom ohne
  Mount, `umwandeln` fuer Abholen, Fortschritt und Ergebnis.
- Den Auftrag legt ein Token mit `pflegen` an; das Umwandler-Token darf das nicht (`403 recht_fehlt`).
- Das Umwandler-Token in eine Datei, damit es nicht in der Prozessliste steht:
  `umask 077; echo 'mh1_…' > ~/.umwandler-token`.

**2. Schluessel-Kennung holen.** Der Server hat ein selbst signiertes Zertifikat; ohne
`--schluessel` lehnt curl es ab (`curl: (60) SSL certificate problem`) und der Umwandler endet.

    curl -sk https://127.0.0.1:48443/api/v1/server | grep -o '"schluessel_fingerabdruck":"[^"]*"'

Steht auch in der Startausgabe des Servers als `Schluessel-Kennung (SPKI SHA-256): …`.

**3. Umwandler starten:**

    /tmp/cinevia-umwandler dienen --server https://127.0.0.1:48443 \
        --token-datei ~/.umwandler-token --schluessel '<schluessel_fingerabdruck>' \
        --quelle-mount /mnt/raid/film-sicherung/mediathek

- `--quelle-mount` ist der Pfad, unter dem der Umwandler die Quelle sieht. Auf dem Pi ist es derselbe
  wie beim Server. Der Benutzer des Umwandlers braucht **Schreibrecht** im Ordner des Films, denn
  das Ergebnis landet neben dem Original.
- Bei mehreren Quellen: `--quelle-mount qu-1=/mnt/…` je Quelle (Kennung aus `GET /quellen`).
- Startzeile: `Umwandler an https://127.0.0.1:48443: ton_umwandeln, Mount /mnt/raid/…`. Danach
  wartet er per Long Polling. `--einmal` holt genau einen Auftrag und endet danach.

**4. Titel suchen und Auftrag anlegen** (mit dem Pflege-Token):

    T='mh1_…'   # Pflege
    curl -sk -H "Authorization: Bearer $T" 'https://127.0.0.1:48443/api/v1/titel?suche=Mad%20Max'
    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"art": "ton_umwandeln", "titel_id": "tit-…", "ziel": {"audio": "eac3"}}' \
        https://127.0.0.1:48443/api/v1/auftraege

- Ohne `parameter.spuren` wandelt der Umwandler alle DTS-, DTS-HD- und TrueHD-Spuren um. Bei Mad Max
  sind das beide TrueHD-Spuren (eng, deu). Die Antwort `201` nennt sie als `parameter.spuren`.
- Nur eine Spur: `"parameter": {"spuren": [1]}`. Andere Kanalzahl: `"parameter": {"kanaele": 2}`.
- Ein gleicher offener Auftrag wird nicht doppelt angelegt (`200` mit dem vorhandenen).
- Verlauf: `GET /auftraege/{id}` oder das Ereignis `auftrag.geaendert` auf `/ereignisse`.

**5. Wo die Fassung landet:** neben dem Original, mit gleichem Namen und `.eac3.mkv`:

    /mnt/raid/film-sicherung/mediathek/Filme/Mad Max Fury Road (2015).mkv          Original
    /mnt/raid/film-sicherung/mediathek/Filme/Mad Max Fury Road (2015).eac3.mkv     neu
    … (2015).eac3.mkv.mediathek.json                                               Sidecar

Waehrend der Arbeit heisst die Datei `… .eac3.mkv.teil`; der Scanner uebergeht sie. Bei einem Abbruch
(Strg-C, `DELETE /auftraege/{id}`, Fehler von ffmpeg) loescht der Umwandler sie.

**6. Wie sie im Katalog erscheint:** `GET /titel/{id}/fassungen` zeigt eine zweite Datei mit
`rolle: umwandlung`, `abgeleitet_von` = Original, `bezeichnung: "Ton E-AC-3"`, Technik aus dem
Ergebnis. Der Auftrag hat `status: fertig` und `ergebnis_datei_id`. Dazu kommt das Ereignis
`titel.geaendert`. `POST /wiedergabe/aushandeln` bietet die Fassung als `art: umwandlung` an, wenn
der Client E-AC-3 kann und TrueHD nicht.

**Gegenprobe auf dem Mac (VM, 08.11.2026)** mit derselben Datei und demselben Ablauf: lokaler
Server mit TLS, Homebrew-ffmpeg 8, `--einmal`.

| Eingabe | Ergebnis | Zeit |
|---|---|---|
| Mad Max Fury Road (2015).mkv, 32,8 GB, 2:00:23, h264, TrueHD 7.1 Atmos eng und deu, 3 PGS | dat-2 `Filme/Mad Max Fury Road (2015).eac3.mkv`, 23,7 GB; beide Spuren E-AC-3 5.1 640k, Video und PGS kopiert | 158 s, 85 MB Speicher |

**Auf dem Pi (08.11.2026, Owner):** derselbe Auftrag mit `--einmal` und `--arbeitsordner`, ffmpeg 7.1.5.
Umwandler-Log: `auf-1: gerechnet in 13:40`, dann `auf-1: fertig, dat-269 Mad Max Fury Road (2015).eac3.mkv`.
Das ist gut fuenfmal so lang wie in der VM, bei 2:00:23 Spielzeit knapp neunmal Echtzeit.

Server-Log dazu: `Auftrag auf-1 an Umwandler Probe (tok-2) vergeben`, dann `Ergebnis dat-2 fuer auf-1
… in der Quelle angenommen`, dann `Auftrag auf-1: fertig`. Auf dem Pi dauert es ein Vielfaches: der Ton
wird neu kodiert, und die 32 GB gehen zweimal ueber das RAID.

## 9. DVDs nach H.264: `video_umwandeln`

Fuer Clients ohne MPEG-2 (Apple TV ohne eigenen Decoder, Browser, viele Fernseher) wird der Titel einer
DVD einmal nach H.264 gerechnet und als Fassung `umgewandelt` neben das Abbild gelegt. Das Abbild
bleibt, wie es ist. Den Auftrag legt man an (docs/server.md, Auftraege) oder das Aushandeln schlaegt
ihn vor:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"art": "video_umwandeln", "titel_id": "tit-…"}' https://127.0.0.1:48443/api/v1/auftraege

Der Umwandler braucht ffmpeg mit libx264 (Homebrew, Debian `ffmpeg`). Den DVD-Leser von ffmpeg
braucht er nicht: Der Server liest die IFO und liefert den Titel als Programmstrom
(`GET /dateien/{id}/titelstrom`), der Umwandler holt ihn in Byte-Bereichen.

**Ablauf je Abschnitt** (etwa 5 Minuten, `parameter.abschnitte`, Grenzen an VOBU-Grenzen):

1. Bereich laden: `curl -r von-bis` nach `<arbeitsordner>/<auftrag>.video/teil-k.vob` (rund 170 MB).
2. Untertitel selbst herauslesen: jedes 2048-Byte-Pack mit private stream 1 und Unterstrom `0x20+n`
   geht unveraendert nach `teil-k/sub-<strom>.sub`, die PTS am Beginn eines Bildes in `teil-k.json`.
   ffmpeg sieht Untertitel, die erst spaet im Film beginnen, beim Abtasten nicht und kopiert DVD-Untertitel
   ohne Farbtabelle.
3. Rechnen: `ffmpeg -i teil-k.vob -map 0:v:0 -map 0:i:0x80 … -c:v libx264 -profile:v high -preset <p>
   -crf <c> -pix_fmt yuv420p -aspect 16:9 -vf setfield=prog -c:a copy -sn -f matroska teil-k.mkv`.
   - Ton: AC-3, DTS und MPEG kopiert, LPCM als FLAC; Spuren ueber die Kennung im Programmstrom
     (`0:i:0x80`), damit Reihenfolge und Sprache zur IFO passen.
   - Bild: `weicher_pulldown` (NTSC-Film) mit `fps=24000/1001`. Bei `zeilensprung` entscheidet `idet`
     ueber 1500 Bilder des ersten Abschnitts:
     - haben mindestens 20 % der Bilder ein wiederholtes Halbbild ("Repeated Fields" Top + Bottom),
       ist es **harte Telecine** (NTSC-Film mit eingebranntem 3:2-Pulldown, 2 von 5 Bildern = 40 %):
       `fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate` setzt die Halbbilder
       wieder zu Filmbildern zusammen (`bwdif` nur fuer Bilder, die danach noch kaemmen) und wirft das
       doppelte fuenfte Bild weg: 23,976 Bilder/s statt 29,97 mit Ruckeln. Log und Fortschritt:
       "harte Telecine (idet: n von m Bildern mit wiederholtem Halbbild), fieldmatch,decimate";
     - sonst: ueberwiegen Halbbilder, `bwdif` (nur Bilder mit Zeilensprung-Kennzeichen), sonst nichts.
       Viele PAL-DVDs tragen das Kennzeichen und sind progressiv (Gattaca: 1445 von 1500 Vollbilder).
     Echter Zeilensprung und progressive Bilder wiederholen keine Halbbilder (gemessen: 0 von 61 bzw.
     121 Bildern), Standbilder ausgenommen.
   - Preset: `medium` auf macOS, sonst `veryfast` (Pi); `parameter.preset` geht vor.
4. Fertig: `teil-k.mkv` und `teil-k.json` bleiben liegen, `teil-k.vob` wird geloescht.

**Am Ende** die Abschnitte mit dem concat-Leser aneinander (ohne neu zu rechnen), je Untertitelstrom die
`.sub` aneinander und eine `.idx` mit Groesse, Farbtabelle, Sprache und `index: n` (der vobsub-Leser
von ffmpeg nimmt nur Packs dieses Unterstroms) und den Zeiten mit dem Versatz des Abschnitts, dazu
Kapitel (`ffmetadata`) und Sprachen. Vorgabe ist die erste Tonspur. Untertitel haben keine Vorgabe,
erzwungene sind `forced`. Untertitelstroeme ohne einen Untertitel im gerechneten Bereich fallen weg.
Das Ergebnis heisst `<Name>.titel-N.h264.mkv` und liegt neben dem Abbild (mit Mount) bzw. wird
hochgeladen.

**Abschnitte parallel** (Server-Sitzung 22): `--parallel N` rechnet bis zu N Abschnitte eines Auftrags
zugleich (Standard: Haelfte der Kerne, mindestens 1; am Pi 5 also 2, auf einem Mac mit 8 Kernen 4). Der
Zeilensprung (`idet`) wird vorher am ersten offenen Abschnitt entschieden, dann gehen die Abschnitte
in ihrer Reihenfolge an die freien Plaetze; jeder schreibt `teil-k.mkv` und `teil-k.json` wie bisher, das
Zusammenfuegen nimmt sie in der Reihenfolge der Nummern. Wiederaufnahme und Selbstpruefung sind
unveraendert: nach einem Abbruch rechnen nur die Abschnitte ohne fertiges `teil-k.json` (bei 2 parallel
koennen das zwei angefangene sein). Das Log nennt "21 Abschnitte, 2 gleichzeitig", der Fortschritt
"Abschnitte 3, 4 von 21, ...". Bei einem Fehler in einem Abschnitt bricht der andere ab.

**Fortschritt und Restzeit:** je Abschnitt aus `-progress`, gemeldet als `fortschritt` (Filmsekunden aller
fertigen und laufenden Abschnitte, auch aus einem frueheren Lauf) und `restzeit`. Die Restzeit kommt aus den
gemessenen Abschnittszeiten dieses Auftrags (Laden bis fertig, Rechenzeit je Filmsekunde), geteilt durch
die Abschnitte, die noch zugleich rechnen koennen, plus 4 % fuer Zusammenfuegen und Selbstpruefung.
Solange kein Abschnitt fertig ist: nacheinander aus dem Durchsatz seit Beginn, parallel keine Angabe (die
ersten Abschnitte teilen sich die Kerne, die Schaetzung lag in der Messung bei 291 s statt 140 s).
`GET /auftraege` zeigt beides, `GET /auftraege/uebersicht` dazu `laeuft_seit` und `naechster_fertig`.

**Gemessen parallel** (Server-Sitzung 22, Mac mit 8 Kernen in der VM, Debug-Build, Homebrew ffmpeg 9,
lokaler Server ohne TLS, Gattaca ganz: 1:42:10, 21 Abschnitte, `preset: veryfast`, CRF 18, ohne Mount):

| `--parallel` | Zeit | CPU (user) | Speicher | Selbstpruefung |
|---|---|---|---|---|
| 1 | 2:44 (165 s, 37 x Echtzeit) | 751 s | 770 MB | 153250 Bilder, 6130,000 s, 20 Fugen ohne Befund |
| 2 | 2:30 (151 s, 41 x) | 745 s | 1,07 GB | gleich |
| 4 | 2:30 (151 s) | 763 s | 2,0 GB | gleich |

Auf dem Mac nutzt libx264 schon mit einem Abschnitt rund 4,5 von 8 Kernen; zwei bringen 9 %, vier nichts
mehr (Laden und Zusammenfuegen bleiben). Restzeit mit 2 parallel: ab dem ersten fertigen Abschnitt (21 s)
127 s gemeldet bei 130 s tatsaechlich, danach bis auf 10 s genau; am Ende 4 bis 8 s zu frueh, daher der
Zuschlag. Am Pi (4 Kerne, `veryfast`, 720x576 nutzt dort nicht alle) ist der Gewinn noch nicht gemessen:
der neunzehnte Lauf ist nur lesend, und der Pi laeuft mit dem Umwandler aus af6b13b (immer ein Abschnitt).
Speicher je Abschnitt rund 400 bis 500 MB; der Pi 5 mit 8 GB traegt 2.

**Abbruch und Wiederaufnahme:**
- Strg-C oder SIGTERM beenden ffmpeg. Der Ordner `<auftrag>.video` bleibt liegen, der Umwandler gibt
  den Auftrag mit `PUT /auftraege/{id}/fortschritt` und `status: wartet` frei (Meldung "Umwandler
  getrennt, wartet auf Wiederaufnahme"), der Server vergibt ihn sofort wieder. Ist der Server nicht
  erreichbar (oder der Umwandler stuerzt ab), wartet der Auftrag wie bisher bis zum Ablauf der Frist
  (`--frist`, Standard 600 s; am Pi kostete das nach dem Abbruch von `auf-2` gut 10 Minuten). Holt ihn derselbe Umwandler (gleicher Arbeitsordner), steht
  `setze fort` im Log; fertige Abschnitte werden nicht neu geladen und nicht neu gerechnet.
- `DELETE /auftraege/{id}` (409 auf die naechste Meldung) und Fehler loeschen den Ordner.
- Nachtfenster: der Server vergibt `video_umwandeln` nur im `umwandlungNachtfenster`. Ein laufender
  Auftrag rechnet ueber das Fenster hinaus zu Ende; wer das nicht will, beendet den Umwandler morgens
  (systemd-Timer) und er macht in der naechsten Nacht weiter.

**Probe:** `"parameter": {"nur_sekunden": 120}` rechnet nur die ersten 2 Minuten (Kapitel und
Untertitel entsprechend). Fuer Tests und um CRF und Preset zu pruefen.

**Gemessen auf diesem Mac (09.11.2026, M-Prozessor, Homebrew ffmpeg 9, Debug-Build, lokaler Server):**
Gattaca (1997), `~/Testdaten/gattaca.img`, Haupttitel 1:42:10 (3,4 GB, 21 Abschnitte, 28 Kapitel), PAL 16:9, 3 AC-3 (eng 2.0, eng 5.1,
deu 5.1), 14 Untertitel, Preset `medium`, CRF 18.

| Probe | Zeit | CPU | Speicher | Ergebnis |
|---|---|---|---|---|
| `nur_sekunden: 120` | 13,8 s | 54 s | 212 MB | 31,5 MB; H.264 High 720x576 SAR 64:45 (16:9), progressiv, 25 fps; 3 AC-3; 13 Untertitelspuren |
| `nur_sekunden: 600` (2 Abschnitte) | 61 s | 268 s | 211 MB | 173 MB (2,3 Mbit/s mit Ton), 14998 von 15000 Bildern, 14 Untertitelspuren, 3 Kapitel |

Gegenproben: die Untertitel liegen auf den Zeiten der Quelle (24,600 s im Ergebnis, 24,789 s in der
Quelle bei Nullpunkt 0,189 s). Die damals gemessenen 32 ms Versatz je Abschnittsgrenze sind seit
Sitzung 16 behoben (Fugen, unten).

**Fugen** (Server-Sitzung 16, Befund des Owners an `dat-995`: je Fuge 0,24 s Zeitluecke, zusammen
+3,7 s; AC-3 "incomplete frame" und doppelter Zeitstempel, die App blieb an der Fuge stehen). Ursache:
jeder Abschnitt wurde am Byte geschnitten, der Ton endete mit einem Teilrahmen hinter dem letzten
Bild, und concat nahm die Dateilaenge (laengster Strom) als Abstand. Jetzt:
- jeder Abschnitt wird mit 4 MiB davor und danach geladen; die Grenze ist der erste Video-PTS ab
  dem Byte `von` (bei einer VOBU das I-Bild), beide Nachbarn benutzen denselben Wert;
- ffmpeg mit `-copyts` und `-ss`/`-to` am Ausgang: Bild genau bis zum letzten Bild vor der Grenze,
  kopierter Ton an ganzen Rahmen (Pakete), der naechste Abschnitt beginnt genau dort;
- concat bekommt `duration` = Abstand der Grenzen, Untertitel liegen auf derselben Achse;
- Zellen mit eigenem Zeitnullpunkt (Server-Sitzung 17): springt der PTS im geladenen Bereich (Video
  oder Ton mehr als 2,5 s hinter oder 3 s vor dem bisher hoechsten Bild), verschiebt der Umwandler PTS,
  DTS und SCR aller Packs ab dem Sprung, so dass das erste Bild der neuen Zelle (kleinster PTS ihrer
  ersten 30 Bilder) eine Bilddauer nach dem letzten der alten liegt; Meldung und Log "Abschnitt k:
  n Zeitsprung weitergezaehlt". Jeder Abschnitt glaettet seinen Bereich (mit Ueberlappung) fuer sich;
  die Zeitachse muss nur innerhalb eines Abschnitts stimmen, concat setzt die Abschnitte nach ihren
  Laengen aneinander. Bleibt danach ein Widerspruch (Grenzen passen nicht zur IFO), Schnitt am Byte
  wie vorher (Meldung);
- DVD-AC-3 liest ffmpeg alle rund 21 Rahmen mit dem PTS des Nachfolgers (64 ms, dann 0, schon in der
  Quelle); `setts` setzt solche Pakete eine Rahmendauer frueher. Ohne `setts`/`NEXT_PTS` (aelteres
  ffmpeg) rechnet der Umwandler den Abschnitt ohne diese Korrektur.
Gemessen an Gattaca, 620 s in drei Abschnitten: 15502 Bilder ohne Luecke, alle drei Tonspuren ohne
Luecke oder Doppel, `ffmpeg -v warning ... -f null -` ohne Meldung; vorher im Test 189 statt 200
Bilder, Teilrahmen und doppelter Zeitstempel. Pruefen eines Ergebnisses:
`python3 -I pruefen/werkzeuge/fugen.py ERGEBNIS.mkv` (Bild- und Tonabstaende, Dekodiermeldungen). Der ganze Film rechnet hochgerechnet in
etwa 10 Minuten (10 x Echtzeit) und ergibt rund 1,8 GB (Schaetzung aus der 600-s-Probe).

**Pi (09.11.2026, Raspberry Pi 5, `veryfast`, CRF 18, protokoll/abgleich.md vierzehnter Lauf):**
Running Man (1987), 95,6 min, 20 Abschnitte, 3 AC-3, 2 VobSub. Je Abschnitt (rund 287 s Film) 100
bis 110 s, also etwa **2,7-fache Echtzeit**, rund 39 min Rechenzeit; CPU hoechstens 58 °C, nicht
gedrosselt. Ergebnis 3,12 GB (ISO 7,28 GB), 4,35 Mbit/s. `restzeit` lag 56 s (6 %) zu frueh. Nach
einem Abbruch wartet der Auftrag die Frist (600 s) ab, bevor ihn der Server neu vergibt; die
Fortsetzung rechnete nur die fehlenden Abschnitte (32:08). Die Dauer des Ergebnisses ist 3,7 s
laenger als das IFO sagt (Punkt 60, Versatz an Abschnittsgrenzen).

**Selbstpruefung** (Server-Sitzung 18, aus dem Befund `dat-995`): nach dem Zusammenfuegen prueft der
Umwandler sein Ergebnis, bevor er `fertig` meldet (Fortschritt "Ergebnis pruefen"):
- Pakete aller Bild- und Tonstroeme mit `ffmpeg -c copy -f framecrc` (nur ffmpeg, kein ffprobe;
  einmal ueber die Datei lesen, am Pi rund so lange wie das Kopieren der Datei);
- Dauer des Bildes gegen die Quelle (`dauer` aus der IFO bzw. `nur_sekunden`): hoechstens eine
  Bilddauer je Fuge Abweichung und eine fuer die Enden; Bilderzahl gegen Dauer durch Bilddauer mit
  derselben Grenze in Bildern. Weicht die IFO um mehr als 1 % vom Strom ab (Summe der Abschnitte, deren
  Grenzen aus den Zeitstempeln der Quelle; Server-Sitzung 19), gilt der Strom, auch fuer Kapitel und
  Untertitel, und das Log sagt "Dauer der IFO 12.000 s weicht um 16.7 % vom Strom (10.000 s) ab;
  Selbstpruefung gegen den Strom". Die Bilddauer ist der mittlere Abstand der Bildpakete (ohne Luecken,
eingerastet auf 23,976/24/25/29,97/30/50/59,94/60 Bilder/s), nicht der Median: Matroska rundet auf
Millisekunden, bei 23,976 waere der Median 42 statt 41,708 ms und die erwartete Bilderzahl 0,7 % zu klein
(Handprobe Sitzung 19: "240 Bilder statt 238"; beim ganzen NTSC-Film ueber 1000 Bilder). Probe: `python3 -I pruefen/werkzeuge/dvd.py --falsche-ifo-dauer ZIEL`
  (Standard-Test-DVD, PGC und Zellen 20 % zu lang; Tests `falscheIFODauer`, `dvdFalscheIFODauer`);
- Zeitstempel je Strom wie `fugen.py`: doppelte (oder rueckwaertige) ueberall, Luecken und zu dichte
  Pakete (mehr als 2 ms neben dem ueblichen Abstand) in 3 s um jede Fuge. Was ausserhalb der Fugen
  auffaellt, bringt die Quelle mit (Zellgrenzen, die 16 ms der Handprobe unten) und steht nur im Log
  ("Quelle: ...");
- `ffmpeg -v error` dekodiert Bild und alle Tonspuren 4 s um jede Fuge; jede Zeile ist ein Befund.
Ohne Befund steht im Log "Selbstpruefung: n Bilder, d s, k Fugen ohne Befund (Dauer der Pruefung)".
Gemessen (Mac, Debug-Build): Gattaca 620 s in drei Abschnitten 15502 Bilder, 620,080 s, 2 Fugen ohne
Befund; der ganze Film (21 Abschnitte, CRF 30) 153250 Bilder, 6130,000 s gegen 6130 s der IFO, 20
Fugen ohne Befund. Mit Befund: Auftrag
`fehler` mit `meldung_code` `ergebnis_unstimmig` und `meldung_werte.einzelheiten` (welche Fuge, welche
Spur, was, gemessen und erwartet); das Ergebnis bleibt als `.teil` liegen (neben dem Abbild bzw. im
Arbeitsordner), es gibt keine Datei im Katalog und keine Sidecar. Der Arbeitsordner mit den Abschnitten
wird wie bei jedem Fehler geloescht. `fugen.py` bleibt das Werkzeug fuer fertige Dateien.

**Handprobe Zeitsprung** (Server-Sitzung 17, Mac, Debug-Build): `python3 -I pruefen/werkzeuge/dvd.py
--eigener-nullpunkt ZIEL` baut die Standard-Test-DVD (250 Bilder, zwei Zellen) aus zwei Programmstroemen,
Zelle 2 beginnt wieder bei PTS 48600. Abbild mit `hdiutil makehybrid -udf`, Server ohne TLS, Auftrag
mit `crf: 30`, `cinevia-umwandler dienen --einmal`: Log "Abschnitt 1: 1 Zeitsprung weitergezaehlt",
Ergebnis 250 Bilder, 10,00 s; `fugen.py` meldet nur "Ton zu dicht bei 5.979 -> 5.995" (16 ms): Zelle 1
hat 188 AC-3-Rahmen (6,016 s) fuer 6,0 s Bild, das liegt in der Quelle. Ohne Weiterzaehlen hatte der
Umwandler bei einem solchen Sprung am Byte geschnitten (oder die zweite Zelle mit `-copyts` verloren).

**Harte Telecine** (Server-Sitzung 19): `python3 -I pruefen/werkzeuge/dvd.py --hart-telecine ZIEL` baut
eine NTSC-DVD mit 10 s Film (240 Bilder 23,976/s) als 300 Bilder 29,97i mit eingebranntem 3:2 (ffmpeg
`telecine`, MPEG-2 mit Zeilensprung, ohne `repeat_first_field`), zwei Kapitel. Der Server liest 29,97,
Zeilensprung und kein `film_bildrate`, schickt also `bild: zeilensprung`; `idet` findet 120 von 300 Bildern
mit wiederholtem Halbbild. Ergebnis (Test `umwandelnHarteTelecine`, zwei Abschnitte): 240 Bilder, 23,976/s,
10,018 s, keine wiederholten Halbbilder mehr. An der Fuge liegt das Filmbild auf einem Halbbild der
Quelle (ein Filmbild dauert dort 2 oder 3 Halbbilder, erst `decimate` legt es auf das Raster): ein
Bildabstand von 50 statt 42 ms. Die Selbstpruefung laesst bei Abschnitten mit Telecine (`teil-k.json`
`bild: telecine`) im Bild an Fugen bis zu ein Halbbild (16,7 ms) zu und schreibt es ins Log ("Telecine:
Fuge 1 ... bis ein Halbbild erlaubt"); der Ton behaelt seine Zeitstempel, Bild und Ton bleiben synchron.
Handprobe von Ende zu Ende (Mac, Debug-Build): beide Test-DVDs als UDF-Abbild (`hdiutil makehybrid -udf`) in
einer zweiten Quelle, Server ohne TLS, Auftraege mit `crf: 30`, `cinevia-umwandler dienen --einmal` mit
Mount. Telecine: Server schickt `bild: zeilensprung`, `dauer: 10`; Log "harte Telecine (idet: 120 von 300
Bildern …)", "Selbstpruefung: 240 Bilder, 10.009 s"; Ergebnis 240 Bilder, 24000/1001, 10,011 s, `idet`
ohne wiederholtes Halbbild. Falsche IFO: `dauer: 12`, Log "Dauer der IFO 12.000 s weicht um 16.6 % vom
Strom (10.010 s) ab", 250 Bilder, 10,000 s. Stufe C dagegen: 51 bestanden, 0 Abweichungen, 6
uebersprungen (S41 und S53 mit diesen Abbildern).

### 9.1 Folgen-DVDs

Eine DVD mit mehreren Folgen hat je Folge einen DVD-Titel (VMG `TT_SRPT`, je Titel eigene PGC im
VTS). Der Server macht daraus je Folge einen Titel (docs/server.md, Auftraege) und schickt bei
`video_umwandeln` die Parameter genau dieses DVD-Titels; der Umwandler braucht dafuer nichts
Besonderes, er liest `GET /dateien/{id}/titelstrom` wie beim Film; jede Folge hat ihre eigene Fassung,
deren `playlist` den DVD-Titel nennt.
Fuer eine Staffel: `POST /auftraege/stapel` mit `serie_id` und `staffel`; die Warteschlange haelt die
Folgen in Spielreihenfolge beisammen.

**Handprobe** (09.11.2026, Mac, Debug-Build): `python3 -I pruefen/werkzeuge/folgen_dvd.py ZIEL` baut
"Testserie S01E01-E02" mit zwei DVD-Titeln (16 und 17 min, je 3 Kapitel, 1 AC-3, rund 145 MB, etwa
60 s), `hdiutil makehybrid -udf -o testserie.iso ZIEL` macht das Abbild. Der Server teilte es in
`tit-1` und `tit-2` (Serie `ser-n-testserie`, Staffel 1, Folgen 1 und 2); der Stapel mit
`serie_id` legte zwei Auftraege mit je eigenem `dvd_titel`, `dauer`, `kapitel` und `abschnitte` an.
`cinevia-umwandler dienen --einmal` rechnete je 400 s Probe in etwa 15 s; die Fassungen
`umgewandelt` haengen an der richtigen Folge (`abgeleitet_von` `dat-1` und `dat-2`), Kapitel 0,
360, 400 s; `GET /titel?umwandlung=fertig` nennt beide. Folge 2 beginnt im Ergebnis genau beim Bild
960 s des VOB (PSNR 48 dB gegen rund 20 dB fuer die Nachbarbilder).

## 10. Vorschaubilder: `vorschaubild`

Fuer DVD-Titel ohne Poster aus Wikidata/TMDB (am Pi viele Folgen-DVDs und Raritaeten) zieht der
Umwandler ein Bild aus dem Film; der Server liefert es als Poster-Rueckfall (docs/server.md,
"Vorschaubilder"). Anlegen einzeln oder fuer alle DVD-Titel ohne Poster beim Einreihen:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"art": "vorschaubild", "titel_id": "tit-…"}' https://127.0.0.1:48443/api/v1/auftraege
    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"vorschaubilder": true, "grenze": 1, "probe": true}' https://127.0.0.1:48443/api/v1/auftraege/einreihen

**Ablauf:** `parameter` nennt `sekunde` (10 % der Laufzeit), `von`/`bis` (4 MiB des Titelstroms dort,
anteilig im Abschnitt, auf 2048 Byte) und `breite` (600), seit Server-Sitzung 23 dazu `stellen` mit den
gleichen Angaben fuer 10, 15, 20 und 25 %. Je Stelle laedt der Umwandler den Bereich (`curl -r`) und ruft
ffmpeg zweimal auf. Der erste Lauf sucht die schwarzen Balken ueber 100 Bilder:

    ffmpeg -v info -i bereich.vob -map 0:v:0 -an -sn -dn \
        -vf "cropdetect=limit=24:round=2:reset=0:skip=0,metadata=mode=print:file=-" -frames:v 100 -f null -

`reset=0` vereinigt die Bildflaeche ueber alle Bilder, eine dunkle Szene laesst die Balken also nicht
groesser erscheinen; die letzten `lavfi.cropdetect.w/h/x/y` auf stdout sind der Zuschnitt, die Groesse des
Eingangs steht in der Stream-Zeile auf stderr. Genommen wird er nur, wenn er mehr als 8 Pixel wegnimmt und
mindestens die halbe Breite und 30 % der Hoehe stehen laesst (2,76:1 in 16:9 laesst 64 %); ganz schwarze
Bereiche liefern keinen. Der zweite Lauf schneidet, waehlt und misst:

    ffmpeg -i bereich.vob -map 0:v:0 -an -sn -dn \
        -vf "crop=W:H:X:Y,thumbnail=50,signalstats,metadata=mode=print:key=lavfi.signalstats.YAVG:file=-,\
             scale=w=trunc(iw*sar/2)*2:h=ih,scale=w=600:h=-2:out_range=full,setsar=1,format=yuvj420p" \
        -frames:v 1 -c:v mjpeg -q:v 3 bild.jpg

`thumbnail` waehlt aus 50 Bildern (2 s PAL) das typischste und meidet so einzelne Blenden; `iw*sar` rechnet
die anamorphen DVD-Pixel um (16:9 PAL: 720x576 mit SAR 64:45 wird 1024x576, dann 600x338; nach dem
Zuschnitt auf 720x432 600x253). `YAVG` ist die mittlere Helligkeit des gewaehlten Bildes (Y, 16 bis 235).
Liegt sie unter **40** (rund 11 % ueber Schwarz; Schwarzbild 16, Abblenden um 20, Nachtszenen meist
darueber), nimmt der Umwandler die naechste Stelle, Log "auf-n: Vorschaubild bei 10 % zu dunkel
(Helligkeit 16), naechste Stelle". Sind alle vier dunkel, gilt die hellste. Ein ffmpeg ohne Messwert
beendet die Suche nach der ersten Stelle (wie vor Sitzung 23).

Das JPEG geht mit `Content-Type: image/jpeg` an `PUT /auftraege/{id}/ergebnis?sekunde=<genommene Stelle>`;
der Server legt die Sekunde zum Bild ab und schliesst den Auftrag damit ab (kein eigenes `fertig`). Log des
Umwandlers: "auf-n: Stelle 20 %, Balken weg (720x576 -> 720x432), Helligkeit 98", dann "auf-n: fertig,
Vorschaubild 600x253 fuer tit-m". Vergabe ohne Nachtfenster, vor den `video_umwandeln`; nur Umwandler, die
`vorschaubild` in `kann.arten` nennen (ab Server-Sitzung 22). Ein Umwandler aus Sitzung 22 kennt `stellen`
nicht und nimmt `von`/`bis` wie bisher; ein Server aus Sitzung 22 ignoriert `?sekunde=`.

**Gemessen** (Mac, Debug-Build, Server lokal):

| Probe | Stellen | Zuschnitt | Helligkeit | Bild | Dauer |
|---|---|---|---|---|---|
| Gattaca (2,39:1 in 16:9), Sitzung 22 ohne Zuschnitt | 10 % (613 s) | - | - | 600x338 mit Balken | unter 1 s |
| Gattaca, Sitzung 23 | 10 % (613 s) | 720x576 -> 702x428 | 64 | 600x258, ohne Balken | unter 1 s |
| `dvd.py --balken-schwarzvorspann` (40 s, 8,4 s schwarz, 2,39:1) | 10 %, 15 % schwarz (16), 20 % | 720x576 -> 720x432 | 98 | 600x253 | 1,1 s |

Bei Gattaca nimmt der Zuschnitt auch den schwarzen Rand links und rechts mit (zusammen 18 Pixel), den viele DVDs
haben (702 statt 720 Pixel Bildbreite). Am Pi nicht gemessen (nur lesen); ein Bild kostet dort zwei
ffmpeg-Laeufe ueber je 4 MiB statt einen, bei Schwarzvorspann bis zu acht.

Offen: Nachtszenen ueber der Schwelle mit hellen Lichtern bleiben, wie sie sind (kein Rateversuch, ob
das Bild "schoen" ist); eingebrannte Untertitel im Balken verhindern den Zuschnitt dort (DVD-Untertitel
sind eigene Spuren, das trifft nur Raritaeten).

Tests: `VorschaubildTests` (Server: Parameter mit `stellen`, JPEG-Kopf, Anlegen, Abholen nur mit `arten`,
PNG und zu grosses Bild abgelehnt, `?sekunde=` ausserhalb der Laufzeit abgelehnt und sonst abgelegt,
Poster-Rueckfall in Detail und Liste, Einreihen mit `vorschaubilder`), `VideoumwandlungTests.vorschaubild`
(Umwandler gegen den Schein-Server mit echtem ffmpeg: 600x338 aus dem 16:9-Teststrom ohne Balken, kein
Rest im Arbeitsordner), `vorschaubildOhneBalkenUndSchwarzbild` (DVD aus `dvd.py --balken-schwarzvorspann`:
10 und 15 % zu dunkel, 20 % genommen, 720x432, 600x253, `?sekunde=8.000`) und `vorschaubildZuschnitt`
(Plausibilitaet des Zuschnitts, Groesse aus stderr, alte Parameter ohne `stellen`).

## 11. Bilduntertitel als Text erkennen: `untertitel_erkennen`

Entwurf aus Server-Sitzung 34 (Auftrag 28 Punkt 4), **umgesetzt in Server-Sitzung 46** (Auftrag 40 Punkt 3).
Getestet mit einem Schein-tesseract im Umwandler und am Server mit echten Bildspuren, **seit Server-Sitzung 50
auch gegen ein echtes tesseract** (5.5.4 in der Entwicklungs-VM, `brew install tesseract tesseract-lang`; in der
CI nicht installiert, `echterTesseract` laeuft dort nicht; das Repo bekommt keine Abhaengigkeit). Befund unten.
Am Pi ist tesseract seit 13.11.2026 installiert (5.5.0 mit `deu`, `eng`); seit Server-Sitzung 59 legt der Server die
Auftraege nachts selbst an (docs/server.md, "Untertitel nachts von selbst").

**Wozu.** PGS (Blu-ray) und VobSub (DVD) sind Bilder. Apple-Geraete spielen im HLS nur WebVTT und IMSC1 Text
(docs/server.md, "Bilduntertitel im HLS vertagt"), und ein Fremd-Client ohne Bildspuren sieht nur die
PNG-Folge aus `GET /dateien/{id}/untertitel/{spur}?format=bilder`. Eine erkannte Textspur ist fuer beide
abspielbar und durchsuchbar. OCR verliest sich (Kursiv, `l`/`I`, Umlaute bei schwacher Aufloesung); die
Originalspur bleibt unveraendert und bleibt die Referenz, die erkannte heisst im HLS "(erkannt)".

**Werkzeug.** tesseract (Apache-2.0) als eigenes Programm im `PATH` des Umwandlers, wie ffmpeg: kein Linken,
keine Bibliothek, keine Abhaengigkeit des Servers oder des Repos. Sprachdaten (`tessdata`, ebenfalls
Apache-2.0) bringt die Installation mit (`apt install tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng`,
macOS `brew install tesseract tesseract-lang`). Der Server dekodiert die Bildspur zu PNG und prueft und
speichert Text; OCR rechnet nur der Umwandler.

**Melden.** Der Umwandler sucht tesseract beim Start und alle `werkzeugPause` Sekunden wie ffmpeg und fragt
seine Sprachen ab (`tesseract --list-langs`). Nur mit tesseract und mindestens einer Sprache nennt er
`untertitel_erkennen` in `kann.arten`; sonst meldet er `fehlt: ["tesseract"]` bei der normalen Abholung (mit
seinen anderen Arten). Das ist **kein** Grund `umwandler_ohne_werkzeug` in `/gesundheit` (der steht nur bei
`fehlt` mit leeren `arten`); die Uebersicht zeigt `fehlt`, damit der Betreiber sieht, warum die Art nicht
vergeben wird. Fehlen beide, meldet er `fehlt: ["ffmpeg", "tesseract"]` mit leeren `arten`.
Beim Start schreibt er seit Server-Sitzung 59 eine Zeile ins Log, etwa "tesseract 5.5.0 unter /usr/bin/tesseract,
Sprachen deu, eng: untertitel_erkennen an" (Version aus `tesseract --version`), ohne tesseract "tesseract fehlt:
untertitel_erkennen aus (...)", ohne Sprachdaten "... ohne Sprachdaten: untertitel_erkennen aus". Unter systemd steht
sie mit `journalctl -u cinevia-umwandler`.

**Auftrag.** Angelegt mit Recht `pflegen` (auch ueber MCP `auftrag_anlegen`) fuer eine Bildspur einer Datei:

    POST /auftraege
    {"art": "untertitel_erkennen", "datei_id": "dat-1025", "parameter": {"spur": 5, "sprache": "ger"}}

Der Server prueft beim Anlegen:

| Fall | Antwort |
|---|---|
| `spur` fehlt oder keine Zahl ab 1 | `400` mit `ganzzahl_ab` |
| keine Spur `spur` in `technik.untertitel` und keine Untertiteldatei mit dieser Nummer | `400` mit `spur_unbekannt` |
| Textspur (SRT, ASS, WebVTT), auch eine Untertiteldatei daneben (ab 10001, etwa die `.ocr.vtt`; seit Server-Sitzung 50) | `400` mit `spur_kein_bild` |
| `sprache` kein Sprachcode | `400` mit `sprachcode` |
| Fassung ist ein Abbild (ISO, IMG, Blu-ray-Ordner) | `400` mit `untertitel_erkennen_nur_datei` |

Ohne `parameter.sprache` nimmt er die der Spur, sonst `und`; zwei Buchstaben (`de`) werden zu ISO 639-2/B.
Er ergaenzt `format` (`pgs`, `vobsub`) und `tesseract_sprache` (ISO 639-2/T, wie tesseract seine Sprachdaten
nennt: `ger` -> `deu`, `fre` -> `fra`, `cze` -> `ces`, `dut` -> `nld`, `chi` -> `chi_sim`, `gre` -> `ell` und
die uebrigen B/T-Paare; `und`, `mul`, `zxx` -> `eng`; sonst gleich). Ein zweiter offener Auftrag fuer dieselbe
Spur ist derselbe (`200`). Vergabe ohne Nachtfenster und Tagesgrenze, nur an Umwandler mit
`untertitel_erkennen` in `kann.arten`; ein Umwandler ohne `kann.arten` bekommt die Art nicht. Abgeholt:

    {"id": "auf-88", "art": "untertitel_erkennen", "status": "laeuft", "datei_id": "dat-1025",
     "parameter": {"spur": 5, "sprache": "ger", "format": "vobsub", "tesseract_sprache": "deu"},
     "fortschritt": 0, "frist": 300}

**Ablauf im Umwandler** (`Sources/filmhort-umwandler/Dienst/Texterkennung.swift`). Keine Datei aus der Quelle
noetig, kein Mount, nur HTTP:

1. `GET /dateien/{id}/untertitel/{spur}?format=bilder` (Zeitplan). Bei `503 untertitel_wird_gelesen` (Spur
   aus einem Transportstrom, der Server liest sie noch) erneut, mit wachsendem Abstand bis 30 s, hoechstens
   eine Stunde.
2. Je Eintrag das Bild mit `darstellung=ocr` (`GET .../bilder/{nummer}?darstellung=ocr`, zaehlt nicht zur
   Anfragegrenze): der Server liefert es schon so, wie tesseract es am besten liest, dunkle Schrift auf
   deckendem Weiss in doppelter Groesse. Dann `tesseract bild.png stdout -l <tesseract_sprache> --psm 11 tsv`
   (seit Server-Sitzung 50; vorher `--psm 6` als Text): Woerter mit Zeile und Konfidenz, daraus die Zeilen in
   der Reihenfolge von tesseract; eine Zeile mit mittlerer Wortkonfidenz unter 40 faellt weg (keine Schrift,
   etwa ein Rahmen). Fehlen die Sprachdaten fuer `tesseract_sprache`, nimmt er `eng`.
3. Fortschritt nach Bildern (`PUT /auftraege/{id}/fortschritt`: "Bild 12 von 910"), Abbruch wie bei den
   anderen Arten. Ein Bild, an dem tesseract scheitert, faellt weg (Logzeile mit der Anzahl).
4. WebVTT: je Eintrag mit Text ein Cue mit `start`/`ende` des Zeitplans (Sekunden ab Dateibeginn), Zeilen wie
   erkannt ohne Leerzeilen, `&` und `<` maskiert; Mitte des Bildes im oberen Drittel: `line:10%`. Ein Eintrag
   ohne Ende bekommt zwei Sekunden. Leere Ergebnisse fallen weg; ist gar kein Text erkannt, endet der Auftrag
   mit `fehler` (mit dem letzten Fehler von tesseract, wenn es einen gab).

**Ergebnis.** `PUT /auftraege/{id}/ergebnis` mit `Content-Type: text/vtt` (UTF-8, hoechstens 4 MiB). Der
Server prueft Kopf `WEBVTT`, Zeitmarken (aufsteigend, Ende nach Beginn, hoechstens eine Minute hinter der
Laufzeit) und mindestens einen Cue (`400` mit `untertitel_ungueltig` sonst), legt die Datei als
`<datei>.<sprache>.ocr.vtt` neben die Datei der Fassung (`Film (2001).de.ocr.vtt`; ohne Sprache
`Film (2001).ocr.vtt`; gibt es den Namen schon, `ocr-2` bis `ocr-9`, nie ueber eine vorhandene Datei),
schliesst den Auftrag ab (`Untertitel erkannt: Film (2001).de.ocr.vtt`) und antwortet mit dem `Auftrag`
(`201`, `Location: /dateien/{id}/untertitel`). Text an einen Auftrag einer anderen Art: `400` mit
`untertitel_nur_erkennen`; Datei nicht schreibbar: `400` mit `untertitel_ablegen`.

Danach findet der Server die Datei wie jede Untertiteldatei neben dem Film (Server-Sitzung 41, S72): als Spur
ab 10001 in `GET /dateien/{id}/untertitel` mit `datei`, im Aushandeln und im HLS-Remux als `TYPE=SUBTITLES`
mit dem Namen "Deutsch (erkannt)" (statt "(Datei)"), nie `DEFAULT=YES`. Sie gehoert zur Datei wie eine
SRT-Datei daneben; wer die Datei von Hand verschiebt, nimmt sie mit wie andere Untertiteldateien.

**Abweichungen vom Entwurf** (Server-Sitzung 46, Begruendung in docs/offen.md):

- `parameter.bilder` (Anzahl im Zeitplan) ergaenzt der Server nicht: dafuer muesste er die Spur beim Anlegen
  ganz lesen. Der Fortschritt nennt die Anzahl.
- Keine eigenen Felder `herkunft: ocr`, `abgeleitet_von`, `entwurf` in `technik.untertitel` und kein Eintrag in
  `<datei>.mediathek.json`: die Datei ist eine Untertiteldatei wie jede andere daneben; erkannt ist sie am
  Namen (`ocr`, `ocr-2` …) und am "(erkannt)" im HLS-Namen. Das Schema bleibt dadurch unveraendert. Seit
  Server-Sitzung 64 traegt die Spur in `GET /dateien/{id}/untertitel` und im Aushandeln zusaetzlich `erkannt: true`
  (additiv): nach der ersten Nacht der automatischen Erkennung am Pi sah ein Client den Entwurf nur am Dateinamen.
- Nicht fuer Abbilder: neben einem ISO laege die Datei neben dem Abbild, nicht neben dem Titel darin, und
  `.umwandlungen/` kennt die Suche nach Untertiteldateien nicht. Abbilder bekommen `400`.
- Das Bild fuer die Texterkennung skaliert und invertiert der Server (`darstellung=ocr`, doppelte Groesse),
  nicht der Umwandler: der hat keine Bildbibliothek und soll keine bekommen.
- `erzwungen` geht nicht ins WebVTT (dafuer gibt es dort kein Feld).

**Befund mit echtem tesseract** (Server-Sitzung 50, Auftrag 44 Punkt 3). Die Bildprobe der Testmedien traegt
nur Rechtecke; fuer die Qualitaet erzeugt `pruefen/werkzeuge/textprobe.py` eine MKV mit zwei PGS-Spuren (ger
mit 12, eng mit 5 Cues: Umlaute auch gross am Anfang der zweiten Zeile, ss, „…“, €, Dialogstriche, Kursiv, eine
Zeile oben, I und l, Ziffern) und mit `dvd` dieselben Cues als VobSub in 720x576 (ffmpeg `dvdsub`, vier
Farben); `bewerten` vergleicht das erkannte WebVTT mit dem Soll. Ergebnis gegen einen lokalen Server mit dem
Umwandler (Zeichenfehler nach Levenshtein):

| Probe | `--psm 6` (bis Sitzung 49) | `--psm 11` mit TSV (seit Sitzung 50) |
|---|---|---|
| PGS ger, 1920x1080 | 7 von 12 Cues gleich, 3,0 % | 11 von 12 gleich, 0,7 % (nur `…` als `...`) |
| PGS eng | 5 von 5, 0 % | 5 von 5, 0 % |
| VobSub ger, 720x576 | – | 9 von 12, 1,2 % (`…`, Punkt als Komma bei Kursiv, `Ila` als `lla`) |
| VobSub eng | – | 3 von 5, 2,9 % (kursives `I'll` als `lil`, gerade als typografische Anfuehrungszeichen) |
| Rechteck der Bildprobe (keine Schrift) | Cue "nl" (Konfidenz 10) | kein Cue, Auftrag `fehler` "kein Text erkannt" |

Zeilen, Umbrueche, Zeiten und Lage (`line:10%`) stimmten in allen Spuren mit dem Soll ueberein. `--psm 6`
(ein Block gleichmaessiger Zeilen) schnitt bei engem Zeilenabstand die Punkte grosser Umlaute am Anfang der
zweiten Zeile ab ("Ärzte" -> "Arzte", "Österreich" -> "Osterreich") und setzte "_ " vor Dialog- und Kursivzeilen;
dieselbe Zeile allein las es richtig. `--psm 11` liest jede Zeile fuer sich, leere Zeilen dazwischen fallen in
`bereinigen` ohnehin weg. `--psm 4` las wie 6, `--psm 7` und `13` (eine Zeile) zerlegen zweizeilige Cues. Ohne
`darstellung=ocr` (weisse Schrift mit Rand auf Durchsichtig) lagen die Fehler bei 27 bis 58 %; einfache statt
doppelte Groesse war etwas schlechter, 3- und 4-fache brachten nichts und verlasen Ziffern ("1989" -> "1959").
Echte Untertitel lagen bei mittlerer Wortkonfidenz 83 bis 96 je Zeile, die Fehllesung der Flaeche bei 4 bis 10:
daher die Grenze 40. Was bleibt (`…`, `I`/`l` in serifenloser Schrift, kursiv in DVD-Aufloesung), ist Sache von
tesseract und der Schrift, keine Nachbearbeitung im Umwandler (eine Ersetzung `...` -> `…` oder `l` -> `I` traefe
richtige Stellen ebenso). Geschwindigkeit in der VM (Apple-Silicon): 12 Bilder in 1 bis 2 s samt Laden.

S76 mit echtem Werkzeug: nennt die Uebersicht einen Umwandler mit `untertitel_erkennen`, laesst S76 ihm den
Auftrag (bis 90 s zum Abholen, bis drei Minuten bis zum Ende) und prueft das Ergebnis (`fertig`,
`untertitel_erkannt`, die neue Spur ab 10001 als WebVTT mit Cues, `spur_kein_bild` fuer sie). Dabei fiel auf,
dass `untertitel_erkennen` fuer die erkannte Datei selbst `spur_unbekannt` statt `spur_kein_bild` gab (behoben).
Lokal bestanden fuer PGS und VobSub. Jeder solche Lauf legt eine weitere `.ocr-<n>.vtt` neben die Datei; S76
bleibt deshalb nur fuer lokale Server.

**Stichprobe mit einer echten Disc** (Server-Sitzung 51, Auftrag 45 Punkt 3). *Der Vergleich gegen eine Textspur
derselben Sprache war nicht moeglich:* keine Probe in `~/Testdaten` oder `pruefen/testmedien` hat beides. Die drei
Blu-ray-Rips (Blade Runner 2049, Dune, Mad Max Fury Road) tragen nur PGS, die DVD-Abbilder (Gattaca, The Loved Ones)
nur VobSub (und Abbilder nimmt `untertitel_erkennen` ohnehin nicht, `_nur_datei`), die Testmedien sind erzeugt. Eine
Textspur aus dem Netz zu holen kam nicht in Frage. Ersatzweise an echten Blu-ray-Untertiteln ohne Soll gemessen:
15 Minuten aus Blade Runner 2049 (`ffmpeg -ss 1200 -t 900 -c copy`, Video und die PGS-Spuren eng und deu) gegen
einen lokalen Server mit dem Umwandler und tesseract 5.5.4. Gezaehlt: Cues gegen die Display Sets der Spur (ffprobe),
Zeiten, Woerter im Woerterbuch (`/usr/share/dict/words`, nur Englisch), Zeilen mit kleinem Anfang, Cues ohne
Satzzeichen am Ende.

- **Befund: Zeichen am Bildrand gingen verloren.** PGS-Objekte von Blu-rays sind auf die Schrift zugeschnitten,
  das Bild mit `darstellung=ocr` hatte also keinen Rand. tesseract verlor dort den ersten Buchstaben ("ank you.",
  "oney, you can go", "here do you wanna go first?", "et down here", deutsch "ankKe", "och näher") und den Punkt am
  Ende. Mit 4 weissen Bildpunkten Rand las es schon richtig, ohne Rand nicht; die erzeugte Textprobe hatte das nie
  gezeigt, weil `textprobe.py` die Schrift mit Abstand ins Objekt setzt.
- **Behoben (additiv):** neuer Parameter `rand` (0 bis 64, nur mit `darstellung=ocr`, openapi.yaml), der Umwandler
  holt die Bilder mit `rand=24` (Wahl unten). Ein Server ohne `rand` uebergeht ihn; die Groesse ohne `rand` bleibt `2 * breite` x
  `2 * hoehe` wie im Protokoll. S76 prueft die Groesse mit `rand=16` und `400` ohne `darstellung=ocr`.

| 15 Minuten Blade Runner 2049 | eng ohne Rand | eng mit `rand=16` | deu ohne Rand | deu mit `rand=16` |
|---|---|---|---|---|
| Display Sets mit Bild / Cues | 132 / 131 | 132 / 131 | 139 / 138 | 139 / 139 |
| Cues mit Zeiten wie die Display Sets | – | 131 | – | 139 |
| Cues ohne Satzzeichen am Ende | 18 | 0 | 22 | 2 |
| Zeilen mit kleinem Anfang (auch echte Fortsetzungen) | 57 | 36 | 64 | 54 |
| Woerter im Woerterbuch | 89,7 % | 90,9 % | – | – |

Bild fuer Bild nachgerechnet (dieselben PNG, tesseract mit und ohne 16 Punkte Rand) aenderte der Rand 39 von 132
englischen und 34 von 139 deutschen Ergebnissen, alle bis auf eines zum Richtigen ("drin" wurde "dfrin"). Was die
Woerterbuchquote unter 100 % haelt, sind meist Namen und Fachwoerter (Sapper, Morton, ossuary, GPH), dazu wenige
Verleser. Der leere Cue der englischen Spur ist ein Bild ohne lesbaren Text. Zeiten und Zahl der Cues stimmen also,
die Fehlerrate gegen ein Soll bleibt fuer eine Probe mit Textspur offen.

*Wahl des Werts.* Dieselben Bilder mit 0 bis 32 Bildpunkten Rand (tesseract `--psm 11`, ohne die Konfidenzgrenze des
Umwandlers) und dazu die 17 Cues der Textprobe (ger und eng) gegen ihr Soll:

| Rand | 0 | 4 | 8 | 12 | 16 | 24 | 32 |
|---|---|---|---|---|---|---|---|
| Blu-ray (271 Bilder): Zeilen mit kleinem Anfang | 121 | 94 | 94 | 89 | 90 | 88 | 88 |
| Blu-ray: Cues ohne Schlusszeichen | 40 | 20 | 3 | 3 | 2 | 2 | 2 |
| Textprobe: Cues gleich dem Soll (`…` als `...`) | 17/17 | – | 17/17 | 17/17 | 16/17 | 17/17 | 17/17 |

Mit 16 las tesseract in der Textprobe einmal "Apfel" statt "Äpfel" (mit 12 und 24 nicht): ein Zufall der Lage, kein
Trend. Der Umwandler nimmt 24; S76 prueft `rand` mit 16 (nur die Groesse). Ueber die ganze Kette (Server, Umwandler,
TSV mit Konfidenzgrenze) liest die Textprobe ger mit `rand=24` wie in Sitzung 50: 11 von 12 Cues fehlerfrei,
Zeichenfehler 0,7 %. Die englische Spur lief in diesem Durchgang nicht durch (der Auftrag hing an einer geschlossenen
Verbindung, Fehler des Servers, behoben in Sitzung 51).

**Nachgemessen in Server-Sitzung 52** (Stand 1352f7c, Debug-Bau, tesseract 5.5.4, ueber die ganze Kette: eigener
Server mit der Textprobe als Quelle, `cinevia-umwandler dienen` ohne Mount, Auftraege per `POST /auftraege`, beide
mit Empfangsbestaetigung vergeben): **eng 5 von 5 Cues gleich dem Soll, 0 von 172 Zeichen falsch (0,0 %)**; ger 11
von 12, 3 von 429 Zeichen (0,7 %), der eine Cue nur `…` als `...` wie bisher. Zeilen, Zeiten und Lage in beiden
Spuren alle richtig. Beide Auftraege zusammen 6 s vom Anlegen bis `fertig` (5 und 12 Bilder). Damit ist die
Textprobe mit `rand=24` in beiden Sprachen gemessen; die Wahl bleibt.

**Was das fuer den Pi hiesse.** tesseract braucht je Bild auf einem Pi 4 grob 0,2 bis 0,5 s; eine DVD-Spur
mit 900 Bildern also 3 bis 8 Minuten, eine Blu-ray-PGS-Spur mit 1500 Bildern 5 bis 12 Minuten (geschaetzt,
nicht gemessen). Das ist klein gegen `video_umwandeln`; eine Grenze je Tag braucht es nicht.

**Offen:** Einreihen fuer alle Bildspuren (`POST /auftraege/einreihen` mit `untertitel: true`?), ob erkannte
Spuren nur auf Wunsch angeboten werden (Einstellung, Owner), eine Stichprobe gegen eine echte Disc mit Text-
und Bildspur derselben Sprache (in Sitzung 51 nicht moeglich, keine solche Probe; ersatzweise echte PGS ohne
Soll, siehe oben) und die Messung am Pi.

## 12. Standbilder als Hintergrund: `hintergrundbild`

Seit Server-Sitzung 73 (Auftrag 67): hat ein Titel aus dem Abgleich keinen Hintergrund, zieht der Umwandler ein
Standbild aus der eigenen Fassung (docs/server.md, "Standbilder als Hintergrund"). Der Server legt die Auftraege nachts
selbst an; von Hand:

    curl -sk -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
        -d '{"art": "hintergrundbild", "titel_id": "tit-…"}' https://127.0.0.1:48443/api/v1/auftraege

**Ablauf** (`Hintergrundbild.swift`):

1. Bei MKV den Kopf (`parameter.kopf`, die Datei bis zum ersten Cluster) einmal laden.
2. Je Stelle (15 bis 75 %) den Bereich laden (`curl -r` auf `parameter.quelle`), bei MKV Kopf und Bereich zu einer Datei
   zusammensetzen. ffmpeg waehlt daraus das typischste von 12 Bildern (`thumbnail`), rechnet auf quadratische Pixel um,
   skaliert auf hoechstens `breite` (1920) und gibt PPM aus: 8 Bit, bei `hdr` 16 Bit mit BT.2020-Matrix, ohne die Kurve
   umzurechnen.
3. Alles Weitere rechnet der Umwandler selbst, damit es nicht vom ffmpeg-Bau abhaengt (zscale fehlt etwa im ffmpeg von
   Homebrew): bei HDR die PQ- bzw. HLG-Kurve nach Nits, BT.2020 nach BT.709, eine Hable-Kurve auf die Helligkeit
   (Belichtung 3, Spitze 1000 Nits; 18 Nits werden Mittelgrau um 110, 100 Nits um 195 von 255), die Farben im
   Verhaeltnis mitgefuehrt und ueber Weiss zur Helligkeit hin entsaettigt (keine ausgewaschenen und keine kippenden
   Farben), dann die sRGB-Kurve.
4. **Letterbox ueber alle Kandidaten gemeinsam:** eine Zeile (Spalte) vom Rand her ist Balken, wenn ihre mittlere
   Helligkeit in jedem Kandidaten unter 20 liegt; dazu 2 Pixel Sicherheit, gerade Masse; nicht, wenn weniger als 30 %
   der Hoehe oder die halbe Breite blieben. Ein Bild, das im Ganzen flach ist (Schaerfe unter 0,75: grau dekodiert,
   Schwarzbild), stimmt nicht mit. So schneidet ein einzelnes dunkles Bild nicht falsch (die Beobachtung des
   Owner-Vertreters vom 10.12. mit `cropdetect`).
5. Je Kandidat im Ausschnitt Helligkeit (Mittel, 0 bis 255) und Schaerfe (mittlerer Betrag des Laplace-Operators, jedes
   zweite Pixel). Verworfen: dunkel (unter 28, wie die Schwelle des Vorschaubilds im Vollbereich), hell (ueber 225),
   unscharf (unter 1,5 oder unter 35 % des schaerfsten). Vom Rest gewinnt der schaerfste; bleibt keiner, endet der
   Auftrag mit "kein brauchbares Standbild (15 % dunkel, ...)".
6. ffmpeg schneidet zu und schreibt das JPEG (`-q:v 2`); es geht als `image/jpeg` mit `?sekunde=` an
   `PUT /auftraege/{id}/ergebnis` und schliesst den Auftrag ab. Log: "auf-6: Stelle 25 %, Balken weg (1920x1080 ->
   1920x796), Helligkeit 41, Schaerfe 4.6, 7 Kandidaten, verworfen: 45 % dunkel, 75 % unscharf".

Seit Auftrag 68 zeigt der Server ein Standbild erst, wenn jemand mit `verwalten` es freigegeben hat (docs/server.md,
"Freigabe der Standbilder"); fuer den Umwandler aendert sich nichts. Nach einem verworfenen Bild kommt ein Auftrag mit
mehr Stellen (bis 13), die verworfenen fehlen darin.

Der Umwandler meldet `hintergrundbild` in `kann.arten`, sobald er ffmpeg hat. Das HDR-Testmedium
(`hevc10-2160p23976-hdr10.mkv`, Farbbalken auf PQ-Hoechstwert) ergibt zu Recht "kein brauchbares Standbild" (alles
ueber 225); die Tonkurve pruefen `HintergrundbildUmwandlerTests` mit eigenen PQ-Werten. Offen: echtes HDR-Material am
Pi ansehen (Owner-Vertreter).

## 13. Begleitton: `ton_umwandeln` mit `parameter.begleitton`

Seit Server-Sitzung 76 (Auftrag 70): DTS-, DTS-HD- und TrueHD-Spuren einmal als E-AC-3-Tondatei (`.mka`) neben dem
Original (docs/server.md, "Begleitton"). Der Server fuellt den Auftrag (Spuren mit PID oder Index, Teile je PlayItem
mit Byte-Bereich, IN/OUT und Einstiegen, Dauer); der Umwandler (`Begleitton.swift`) rechnet:

1. Quelle: bei Abbildern der `/titelstrom` der Playlist per Range (curl), bei Dateien die Datei (Einhaengung oder
   geladen). Kopf einmal proben (Kanalbelegung je PID bzw. Index).
2. Je Spur ein Encoder (`ffmpeg -f f32le … -c:a eac3 -b:a 640k -f eac3`), gespeist ueber eine FIFO; davor 1280 stille
   Abtastwerte. Je Teil ein Decoder mit `-copyts`: `atrim` auf IN bis OUT, `aresample=async` (Luecken mit Stille),
   7.1/6.1 ueber `pan` auf 5.1 (Seiten- und Rueckkanaele je -3 dB), Laenge aus den aufsummierten 90-kHz-Grenzen
   gerundet (keine Drift). Am Ende auf volle Rahmen auffuellen.
3. Muxen: den ersten E-AC-3-Rahmen weglassen (`-skip_initial_bytes`), damit Zeit 0 das erste Sample ist und kein
   `CodecDelay` noetig wird; Sprache, Titel und Reihenfolge aus der Quelle.
4. Selbstpruefung (`Begleittonpruefung.swift`): Anfang, 25/50/75 %, Ende (je 20 s) und jeder Clip-Wechsel (10 s davor
   und danach); stille Stellen rueckt sie bis zu sechsmal um 30 s weiter. Je Stelle und Spur Quelle und Ergebnis
   dekodieren, Versatz per Kreuzkorrelation der Kanalsumme (grob, dann fein), Fehlerabstand je Kanal unter 2 kHz (LFE
   unter 120 Hz), Pegel, Spitze, Rahmenzahl. Bericht `<tondatei>.pruefung.json`; ein Befund: `fehler` mit
   `begleitton_pruefung`, nichts abgeliefert.

ffmpeg (Debian-Paket am Pi) wird nur aufgerufen; E-AC-3-Encoder und DTS-Decoder sind die von libavcodec. Ob die
Auslieferung von E-AC-3-Dateien an Kunden eine eigene Lizenzfrage aufwirft, entscheidet der Owner (offen.md Liste 77).
