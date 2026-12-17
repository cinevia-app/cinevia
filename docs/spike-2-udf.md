# Spike 2: UDF 2.50 und ISO 9660 lesen (Anfang, Stand 08.11.2026)

Frage aus docs/analyse.md Abschnitt 12: Liest der eigene Disc-Kern echte Blu-ray-Abbilder so, dass
Server und App direkt aus dem .img spielen koennen (und die MKV-Doppelhaltung entfallen kann)?
Dieser Stand deckt das lokale Lesen und die Auswertung der Playlists (MPLS/CLPI) ab; Lesen per Range
ueber HTTPS und weitere Abbilder fehlen noch.

## Bausteine (FilmhortKern/Sources/FilmhortKern)

- `Bereichsleser`: Protokoll fuer Range-Lesen. Heute `LokaleDatei` (pread), `Speicherleser`,
  `Ausschnitt`, `Zwischenspeicher` (Bloecke fuer langsame Quellen); HTTP folgt.
- `UDF`: Anchor (Sektor 256, 512, N-256, N-1; Sektorgroesse 2048/4096/512), Volume Descriptor Sequence
  mit Reserve-Sequenz und Volume Descriptor Pointer, Partition- und Logical-Volume-Descriptor,
  Partitionsabbildungen Typ 1, Metadata (mit Spiegel als Rueckfall) und Sparable (ohne Sparing-Tabelle),
  File Set Descriptor, File Entry und Extended File Entry, Indirect Entry, short_ad/long_ad/ext_ad,
  Ketten von Allocation Extent Descriptors, nicht aufgezeichnete Extents (lesen sich als Nullen),
  eingebettete Daten, Verzeichnisse als zusammenhaengender Strom (File Identifier ueber Extent-Grenzen),
  OSTA CS0 (8 und 16 Bit). Pruefsumme und CRC jedes Tags werden immer geprueft, Tag-Lage und
  Partitionsgrenzen im strikten Modus.
- `ISO9660`: Primary und Joliet Volume Descriptor, Verzeichnissaetze (nicht ueber Sektorgrenzen),
  Dateien aus mehreren Extents (Level 3, > 4 GB).
- `Abbild.oeffnen`: UDF zuerst, sonst ISO 9660. `DateiImAbbild` macht jede Datei im Abbild wieder zu
  einem `Bereichsleser`, liefert also Range-Lesen eines M2TS direkt aus dem .img.

- `Bluray/`: MPLS (PlayItems mit IN/OUT, Winkel, STN-Tabelle mit Spuren und Sprachen, PlayListMarks
  als Kapitel) und CLPI (Programm-Spuren, SequenceInfo, EP_map mit Grob- und Feineintraegen),
  `BlurayDisc` (Playlists laden, Hauptfilm waehlen, Clip-Info und Stream eines Clips), `AbbildDateien`
  (die Dateien eines Abbilds als `FileProvider`, damit `BlurayDisc` direkt aus dem .img liest).

Nicht unterstuetzt: Virtual Partition (VAT), Sparing-Tabelle, Streams/Extended Attributes, Rock Ridge.

## MPLS/CLPI aus der App (Stand 08.11.2026)

Uebernommen aus `filmhort-app` (`FilmhortEngine/Bluray/BlurayStructures.swift` und `BlurayDisc.swift`),
im App-Repo nichts geaendert. Ziel: Die App nimmt diese Typen spaeter aus `FilmhortKern` statt aus der
eigenen Kopie, Server und App waehlen denselben Hauptfilm.

- Gleiche oeffentliche Form: `BlurayPlaylist`, `BlurayPlayItem`, `BlurayMark`, `BlurayStream`,
  `BlurayClipInfo`, `BlurayError`, `BlurayDisc`, `FileProvider`, `FileProviderError`, `Chapter`,
  `Nanoseconds`, mit denselben Feldern und Namen (deshalb englisch, anders als der Rest des Kerns).
- Ohne Foundation. Abweichungen, die das erzwingt: `parse` nimmt jede Byte-Sammlung (`Data` wie
  `[UInt8]`, Aufrufe in der App bleiben gleich); `FileProvider.contents(of:)` liefert `[UInt8]?`,
  `source(_:)` und `BlurayDisc.streamSource(_:)` einen `Bereichsleser` statt `ByteSource`. Die
  Anbieter der App (lokal, HTTP) brauchen dafuer eine duenne Anpassung.
  `BlurayStream.samplingRate`/`channelCount` sind oeffentlich, weil der Demuxer der App sie nutzt.
- Nicht uebernommen: `BlurayPlaylistDemuxer` und `MediaOpener` (Wiedergabe, bleibt in der App).
- Hauptfilm: bis 09.11.2026 wie in der App (laengste Spielzeit), seitdem in Stufen (Abschnitt
  Hauptplaylist unten). Die App waehlt noch nach der alten Regel.
- Tests: die synthetischen Tests der App (MPLS mit STN und Winkel, CLPI mit EP_map ueber die
  17-Bit-Grenze, Hauptplaylist bei Gleichstand, kaputte Playlist, fehlendes BDMV) und das echte Abbild.

`filmhort-server abbild the-loved-ones.img` (Release, Mac):

    Blu-ray: 11 Playlists
      00002.mpls 1:24:05.874 17 Kapitel, 1 PlayItems (00006)
      00005.mpls 0:19:21.160 1 Kapitel, 20 PlayItems (00007+00007+...)
      ... (neun kurze: Logos, Menue, Trailer)
    Hauptfilm: 00002.mpls, 1:24:05.874, 17 Kapitel
      Clip 00006.m2ts 20211873792 Bytes, 1:24:05.874, Winkel 1; video audio:deu audio:eng audio:eng pg:deu pg:deu ig:deu
    Kapitel: 0:00:00.000 0:07:28.281 0:10:58.741 ... 1:24:05.123

Playlists und Hauptfilm kosten unter 1 ms nach dem Lesen des Baums. Gegenproben, unabhaengig vom
Swift-Code, auf dem per hdiutil eingehaengten Abbild:
- Ein kleiner Python-Leser der MPLS-Felder liefert dieselben IN/OUT-Zeiten (27.000.000 bis
  254.064.337 in 45 kHz, also 5045,874 s) und dieselben 17 Kapitel auf die Millisekunde.
- ffprobe gibt fuer `00006.m2ts` 5045,888 s an (der Transportstrom laeuft wenige Bilder ueber OUT).
- Die CLPI von 00006 hat Start und Ende gleich IN/OUT der Playlist; `SPN_count x 192` ist genau die
  Dateigroesse; Stichproben ueber die ganze EP_map treffen im M2TS (19 Extents) jeweils ein Paket mit
  Sync-Byte 0x47 hinter dem 4-Byte-Kopf.

Zur Frage nach der MKV-Doppelhaltung: Der Kern findet im .img den Hauptfilm, seine Dauer, Kapitel,
Spuren mit Sprachen und die Byte-Bereiche des Streams, ohne Einhaengen und ohne Fremdbibliothek. Ob
die App daraus so fluessig spielt wie aus einer MKV (Spulen ueber die EP_map, Wechsel zwischen
PlayItems), zeigt erst der Versuch mit der App gegen den Server.

## Hauptplaylist (Stand 09.11.2026)

Die laengste Playlist ist auf vielen Discs nicht der Film. Gegen die 116 Blu-ray-Abbilder am Pi
(MPLS-Dateien lesend geholt, neue Wahl lokal gerechnet) waehlte die alte Regel bei 83 die falsche:

- **Schleifen** (78 Discs): ein kurzer Clip hundertfach, laenger als der Film. `00071.mpls` mit
  00071 + 200 x 00072 (3:37; Arbitrage, Killing Them Softly, The Hateful Eight, Valerian),
  `00020.mpls` mit 300 x einem Clip (Star Wars, Deadpool, Alien: Covenant, Game of Thrones),
  `00000.mpls`/`00133.mpls` mit 240 x (Lucy, The Purge, Bourne), `00004.mpls` mit 800 x (Insidious);
  Game of Thrones s02e10 `00955.mpls` mit 743 PlayItems aus vielen Clips, jedes Stueck dreifach
  (eindeutig noch 16 h).
- **Sammlung** ("alle abspielen"): Gravity `00201.mpls`, neun Dokumentationen (1:46) gegen den Film
  (1:30); Serien-Discs mit allen Folgen.
- **Film mit Anhang:** The Dark Knight Rises `00091.mpls` = Film + 53 Kurzclips (+13 min).
- **Bonusfassung:** Inception `00101.mpls` (Extraction Mode, Film mit eingeschobenen Clips, 3:10,
  eine Tonspur) gegen `00100.mpls` (2:28, vier Tonspuren).

Regel in `BlurayDisc.mainPlaylist`, in Stufen:

1. `uniqueDuration`: je Clip die Vereinigung der Bereiche [IN, OUT). Playlists, deren Spielzeit zu mehr
   als 10 % aus Wiederholungen besteht, kommen zuletzt.
2. Sammlungen (ab 3 PlayItems, jedes auch als eigene Playlist, keins nahtlos angeschlossen) und
   Playlists, die mit einer anderen ganz beginnen und hinten mehr als 1 min, aber weniger als ein
   Viertel anhaengen, kommen danach. "Nahtlos" heisst `connection_condition` 5 oder 6: Disney legt
   jede Filmrolle auch als eigene Playlist ab (Rogue One: 20 Rollen), verbindet sie im Film aber
   nahtlos; Bonus-Sammlungen haben 1. Ein Anhang von einem Bild (Monsieur Claude: Film + 1 Bild
   schwarz, nur diese Playlist hat Kapitel) zaehlt nicht.
   Ebenso (seit 12.11.2026) zerhackte Playlists: ab 100 PlayItems, keins nahtlos, im Mittel unter einer
   Minute je PlayItem, also Verschleierung aus vielen verschiedenen kurzen Clips ohne Wiederholung.
3. Unter den uebrigen mit mindestens 60 % der laengsten eindeutigen Spielzeit: die mit den meisten
   Ton- und Untertitelspuren.
4. Dann laengste eindeutige Spielzeit (auf Sekunden), mehr Kapitel, weniger PlayItems, Name.

Danach passen alle 116 Hauptplaylists zur Laufzeit des Films bzw. einer Folge. Nicht erkannt waeren
Verwirr-Playlists ohne Wiederholung, die dieselben Clips nur umsortieren (Disney mit 99 gleich langen
Playlists); die stehen in diesem Bestand nicht. Die Liste der umgestellten Discs steht in
docs/offen.md 35. `filmhort-server abbild` zeigt bei Schleifen die Spielzeit ohne Wiederholungen.

Nachpruefung 12.11.2026 (Server-Sitzung 56, `filmhort-server abbild` am Pi mit dist/ fa26e3c, nur gelesen): Return
of the Jedi (00020 5:12:30 aus 00020 + 301 x 00021, 00720 2:14:48 aus 451 x einem Clip; Film 00800 = 00850 =
00300 + 00301, 2:14:47), Bourne Identity (00133 3:58:12 aus 242 x einem Clip; Film 00000), Valerian (00071),
Mission: Impossible 5 (00020, 01000, 01001), The Force Awakens (00000 aus 304 Stuecken, 00020; Film 00800 neben
00801/00802 mit anderem Vorspann), Dune: ueberall der Film. Die 18750,7 s (und 14292,3, 13079,1 s), die der
Abgleich noch als Laufzeit der Disc fuehrte, waren Belege aus dem ersten Einlesen vor dieser Regel
(docs/server.md, Abgleich, Stand 10). Die Strukturen stehen als Test in `BlurayTests.verschleierteDiscsVomPi`.

## Echte Abbilder (~/Testdaten, Pruefsummen laut kopie.log in Ordnung)

`filmhort-server abbild <datei> --strikt`, Release-Build, Mac:

| Abbild | Dateisystem | Inhalt | Zeit fuer den ganzen Baum |
|---|---|---|---|
| gattaca.img (4,2 GB, DVD) | UDF 1.02, Partition ab Sektor 257, 2.057.407 Bloecke; dazu ISO 9660 als Bruecke | VIDEO_TS, 10 Dateien, VOBs je knapp 1 GiB | 1 ms |
| the-loved-ones.img (21,5 GB, Blu-ray) | UDF 2.50, Partition ab Sektor 257, 10.483.231 Bloecke, Metadata Partition (Metadatendatei in 1 Abschnitt) | 76 Dateien, 16 Verzeichnisse, 20,8 GB | 4 ms |

Blu-ray im Einzelnen:
- `BDMV/index.bdmv` (216 Bytes, beginnt mit `INDX`), `BDMV/MovieObject.bdmv`, 11 Playlists unter
  `BDMV/PLAYLIST/*.mpls` (alle beginnen mit `MPLS`), 15 Streams unter `BDMV/STREAM/*.m2ts`,
  dazu CLIPINF, BDJO, JAR, META, AUXDATA, BACKUP und CERTIFICATE.
- Hauptfilm `BDMV/STREAM/00006.m2ts`: 20.211.873.792 Bytes in **19 Extents** (Allocation Descriptors
  zu je hoechstens 0x3FFFF800 Bytes), auf der Disc lueckenlos hintereinander, also ein Abschnitt ab
  Byte 609.957.888 im Abbild.
- Das Abbild ist entschluesselt: 2.000 Zufallsstichproben treffen an den berechneten Positionen das
  Sync-Byte 0x47 jedes 192-Byte-Pakets.

## Abgleich mit dem UDF-Treiber von macOS

Test `EchteAbbilderTests` haengt das Abbild mit `hdiutil attach -readonly -nobrowse` ein und vergleicht:

- Blu-ray: alle Dateien unter 16 MiB vollstaendig byte-gleich; beim Hauptfilm je 256 KiB an Anfang,
  Ende, um jede der 18 Extent-Grenzen (Vielfache von 0x3FFFF800) und an 16 Zufallsstellen: gleich.
- DVD: UDF- und ISO-Sicht zeigen dieselben Dateien mit denselben Groessen und Abschnitten; kleine
  Dateien und Stuecke des groessten VOB gleich dem Treiber.
- Alle Abbilder lesen sich im strikten Modus (Tag-Lagen, Partitionsgrenzen) fehlerfrei.

## Synthetische Abbilder (laufen ueberall, ohne echte Discs)

`hdiutil makehybrid` schreibt nur UDF 1.02/1.50 (ohne Metadata Partition), mkisofs ist nicht
installiert. Deshalb erzeugt `FilmhortKern/Tests/FilmhortKernTests/Testabbild.swift` ein UDF-2.50-Abbild von Hand,
gezielt mit dem, was libudfread nicht kann oder was auf echten Discs selten ist:
Metadatendatei in zwei Stuecken, Verzeichnis mit 120 Eintraegen ueber vier verstreute Bloecke, davon
drei per Allocation Extent Descriptor, File Identifier ueber Blockgrenzen, Datei ueber 5 GB mit
Luecke, eingebettete Datei, UTF-16-Name, kaputte Metadatendatei mit Spiegel. Das Abbild ist duenn
(nur geschriebene Sektoren im Speicher), braucht also keinen Plattenplatz.
Dazu hdiutil-Abbilder (UDF 1.02, 1.50, ISO+Joliet, UDF+ISO-Bruecke) und ein ISO mit Datei aus drei Extents.

In den beiden echten Abbildern liegen alle Verzeichnisse in einem Extent; fragmentierte Verzeichnisse
sind also bisher nur synthetisch geprueft.

## Offen fuer Spike 2

- Lesen per Range ueber HTTPS (Bereichsleser fuer HTTP, Zwischenspeicher davor) und Messung der
  Round-Trips beim Oeffnen.
- Zwei weitere Abbilder laut Plan: UHD (UDF 2.60/2.50, HEVC) und eine Disney-Disc mit vielen Playlists.
- Die App auf `FilmhortKern` fuer MPLS/CLPI umstellen (Sache der App-Sitzung) und gegen den Server
  aus dem .img spielen; dann Antwort auf die Frage nach der MKV-Doppelhaltung.
- Titel aus dem Abbild im Katalog des Servers (Hauptfilm als Titel, Bonus als Extras).
