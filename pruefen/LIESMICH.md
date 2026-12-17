# pruefen

Konformitaetspruefung eines Servers gegen `../protokoll/openapi.yaml`. Stufe A: Selbstauskunft,
Anmeldung, Pairing, Suche, Titel, Aushandeln (mit `faehigkeiten.regeln`), Range-Stream mit `206` und
`416`, Ereignisstrom (S01 bis S24), Sprachcodes (S38), Testmedien (S40, mit `--testmedien`), Titelliste mit `nach`, Quellen und Filter `umwandlung` (S54). Stufe B: Geraete, Befehle nur an das Zielgeraet, Zustand,
`Last-Event-ID` und `strom.luecke` (S25 bis S33). Stufe C: Pruefliste, Identitaet mit `ETag`,
`If-Match`, `412` und `409 titel_gesperrt` (S34 bis S37), Pruefberichte (S39), gleiche Filme (S44, ohne Entscheidung), Auftrag `video_umwandeln` fuer eine DVD (S53, angelegt und gleich wieder abgebrochen). Die Punkte stehen in
`../protokoll/konformitaet.md` 3.4. Nur
Foundation und URLSession, dazu die Typen aus `../FilmhortProtokoll`.

```bash
swift build
.build/debug/protokoll-pruefen --url http://127.0.0.1:8443 --token mh1_... --bericht bericht
```

| Option | |
|---|---|
| `--url` | Server, mit oder ohne `/api/v1` |
| `--token` | Token mit mindestens `lesen` und `abspielen`, fuer B dazu `steuern`, fuer C `pflegen` (auch `PRUEF_TOKEN`). Ohne Token koppelt die Pruefung selbst |
| `--pairing-log DATEI` | Log des Servers; daraus liest die Pruefung den Pairing-Code (Zeile `Kopplung <id>: ... Code 123456`) |
| `--pairing-code C` | Code fest vorgegeben |
| `--unsicher` | selbst signiertes Zertifikat annehmen; S03 vergleicht trotzdem den SPKI-Hash mit `/server` |
| `--pin SPKI` | nur das Zertifikat mit diesem SPKI-Hash (Base64) annehmen |
| `--datei ID` | Datei fuer die Range-Punkte, wenn der Server keine Titel hat |
| `--sse-sekunden S` | so lange auf ein Lebenszeichen im Ereignisstrom warten (Standard 25) |
| `--stufe A\|B\|C` | Stufe (Standard A); B und C koppeln immer ein Geraet und brauchen dafuer den Code |
| `--nur S01,S19` | nur diese Punkte |
| `--testmedien ORDNER` | Ordner mit den Testmedien und ihren Sollwerten (`testmedien.sh`); fuer S40 |
| `--scannen` | S61 liest eine Quelle wirklich ein (`POST /quellen/{id}/scannen`); ohne nur die Fehlerfaelle, die nichts anlegen (fuer Server, an denen nichts gescannt werden darf) |
| `--bewegen ORDNER` | S73: Ordner in einer Quelle des (lokalen) Servers, in dem die Pruefung einen eigenen Unterordner anlegt, darin ein Testmedium umbenennt und loescht und ihn am Ende wegraeumt; braucht `--testmedien` und `--scannen`. Nie gegen einen Server mit echten Filmen |
| `--neustart-probe` | S74 spielt die angebotene Fassung wirklich ein (wartet auf einen Stream, den die Pruefung selbst haelt, dann `trotz_stream`, Ankuendigung, Neustart). Nur gegen den Wegwerf-Server aus `scripts/freigabe-probe.sh` (Probe-Bau mit kurzer Frist). Nie gegen einen echten Server; ohne die Option prueft S74 nur lesend |
| `--bericht PFAD` | schreibt `PFAD.md` und `PFAD.json` |

Exit-Code 0, wenn kein MUSS-Punkt abweicht, sonst 1; 2 bei falschem Aufruf. Hat die Pruefung selbst
gekoppelt, widerruft sie das Token am Ende (`DELETE /tokens/{id}`) und vermerkt das unter Hinweise.

## Gegen den Beispielserver

```bash
cd ../FilmhortMCP && swift run mcp-beispielserver --port 8799 2> beispiel.log &
cd ../pruefen && swift run protokoll-pruefen --url http://127.0.0.1:8799 --pairing-log ../FilmhortMCP/beispiel.log

# Stufe C: Beispielserver mit festem Token (alle Rechte), Geraet wird trotzdem gekoppelt
MCP_TOKEN=pruefgeheim swift run mcp-beispielserver --port 8799 2> beispiel.log &
swift run protokoll-pruefen --url http://127.0.0.1:8799 --pairing-log ../FilmhortMCP/beispiel.log \
    --stufe C --token pruefgeheim --sse-sekunden 5 --bericht berichte/beispielserver-stufe-c
```

## Gegen den Server

```bash
swift run cinevia-server starten --ohne-tls --port 8843 --daten /tmp/pruefdaten \
    --quelle ~/Projekte/filmhort-app/Testdaten 2> server.log &
cd pruefen && swift run protokoll-pruefen --url http://127.0.0.1:8843 --pairing-log ../server.log --bericht bericht
```

Mit TLS dasselbe ohne `--ohne-tls` und mit `https://` und `--unsicher`. Ein eigenes `--daten`
haelt die Pruefung aus dem echten Katalog und den echten Tokens heraus.

**Stichprobe** (seit Server-Sitzung 72): S15, S17, S45 und S47 nehmen nicht mehr die ersten 100 Titel von
`GET /titel` ("Stichprobe alt", alle Pi-Laeufe bis 64), sondern lesen alle Seiten (zu 200, hoechstens 10) und nehmen
zuerst je den ersten Titel mit Genres, die erste Folge, den ersten Film ohne DVD-Umwandlung und das erste Extra, dann
jeder n-te Titel ueber den ganzen Katalog, zusammen hoechstens 100 (`PlanStichprobe.swift`). Findet S45 unter den
Abbildern aus S41 (weiter die ersten 100 Titel) keine Blu-ray mit H.264/HEVC und AC-3, sucht es in der Stichprobe. Der
Bericht nennt die Auswahl als Hinweis ("Stichprobe (S15/S17/S45/S47): …"). Alle anderen Punkte bleiben bei den ersten
100 Titeln.

Die Berichte vom 08.11.2026 (Beispielserver Stufe A bis C, Server auf `main` mit und ohne TLS) liegen in
`berichte/`; die Abweichungen stehen in `../protokoll/abgleich.md`.

## Testmedien

`testmedien.sh` erzeugt kleine, urheberrechtsfreie Medien mit bekannten Sollwerten in `testmedien/`
und prueft sie gleich danach gegen diese Werte (docs/pruefstand.md, Ebene c). Braucht `ffmpeg`,
`ffprobe` und `python3`; die Werkzeuge in `werkzeuge/` nutzen nur die Standardbibliothek. Laeuft in
etwa 12 s und legt rund 70 MB ab. Eingecheckt sind nur die Sollwerte (`<name>.soll.json`).

```bash
pruefen/testmedien.sh                              # alle erzeugen und pruefen
pruefen/testmedien.sh --nur bdmv-zwei-clips        # eines
python3 pruefen/werkzeuge/testmedien.py pruefen    # nur pruefen
```

| Medium | Inhalt |
|---|---|
| `h264-1080p23976-sdr.mkv` | H.264 1920x1080, 24000/1001, BT.709; AC-3 5.1 `ger` 440 Hz, E-AC-3 2.0 `eng` 660 Hz, AAC 2.0 `fre` 880 Hz; SRT `ger` und SRT `ger` erzwungen; 4 Kapitel |
| `hevc10-2160p23976-hdr10.mkv` | HEVC Main10 3840x2160, HDR10 (PQ, BT.2020, Mastering-Display, MaxCLL 1000, MaxFALL 400); E-AC-3 5.1 `ger`, AC-3 2.0 `eng`; SRT; Kapitel |
| `h264-576p25-pal.mkv` | H.264 720x576, 25 Bilder/s, SAR 64:45 (16:9); zwei AC-3 2.0; SRT; Kapitel |
| `h264-1080i2997-pulldown.mkv` | 240 Filmbilder 23,976 hart auf 1080i 29,97 gezogen (3:2, oberes Halbbild zuerst); zwei AC-3; Kapitel |
| `*-m2ts.m2ts` | 1080p23,976 und das Pulldown-Medium als M2TS (192-Byte-Pakete, PIDs wie auf der Blu-ray), Ton `deu`/`eng`/`fra` in der Datei |
| `bdmv-zwei-clips/` | BDMV mit `index.bdmv`, `MovieObject.bdmv` (PlayPL 0), `00000.mpls` mit zwei Clips (6,006 s und 4,004 s, `connection_condition` 1), 4 Kapitel, CLPI mit EP_map; Zaehler und Ton laufen ueber beide Clips weiter |
| `dvd-pal-zwei-kapitel/` | VIDEO_TS: VMGI mit First-Play (JumpTT 1), ein Titel, zwei Kapitel (Zellen bei 0 und 6,0 s), MPEG-2 PAL 16:9, AC-3 `de` 440 Hz und `en` 660 Hz |
| `dvd-pal-untertitel/` | wie `dvd-pal-zwei-kapitel`, dazu zwei DVD-Bilduntertitel (dvdsub aus einer `.sup` von `werkzeuge/pgs.py`, Unterstrom 0x20 `de` mit Anzeigen bei 1,0 und 6,5 s, die zweite in Zelle 2; 0x21 `en` bei 3,0 s), Palette in der PGC, Attribute in der VTSI |
| `bdmv-untertitel/` | wie `bdmv-zwei-clips`, dazu PGS `deu` (PID 0x1200, Anzeigen bei 1,0 und 7,0 s, die zweite im zweiten Clip) und `eng` (0x1201, 4,0 s) in STN und CLPI |
| `dvd-pal-winkel/` | ein Titel mit zwei Winkeln: Zelle 1 (6,0 s) ohne Winkel, dann ein Winkelblock aus zwei verschachtelten Zellen (je vier ILVUs zu zwei VOBUs, abwechselnd, DSI mit SML_PBI/SML_AGLI); Winkel 2 zaehlt ab 1000 und hat den zweiten Untertitel an anderer Stelle; das Soll nennt Groesse und SHA-256 des Stroms von Winkel 1 |
| `bdmv-winkel/` | wie `bdmv-zwei-clips` mit einer PGS-Spur `deu` (1,0 und 7,0 s); PlayItem 1 ist Multi-Angle, Winkel 2 ist Clip `00002` (Zaehler ab 1000, Untertitel bei 60,80) |

Jedes Bild traegt oben einen Streifen: links ein Bitfeld (Marke weiss/schwarz, dann 24 Bit der
Bildnummer, weiss = 1), daneben ein Blitzfeld, das im ersten Bild jeder vollen Sekunde weiss ist, darunter
Bildnummer und Zeitcode als Ziffern. Lage und Groesse des Streifens stehen im Soll (`video.zaehler`),
damit eine Aufnahme (Ebene d) ihn ohne Texterkennung liest. Ton: Kanal k einer Spur hat den
Grundton + 10 Hz * k, dazu jede volle Sekunde ein Klick (10 ms, 3 kHz). Die Pruefung liest jedes Bild
zurueck (beim Pulldown jedes Halbbild, Muster 2, 3, 2, 3), misst die Frequenz jedes Kanals und
vergleicht Spuren, Sprachen, `forced`, Kapitel, Farbangaben und Halbbildfolge. BDMV und VIDEO_TS liest
ausserdem der Leser im Kern (`BlurayDisc`, `DVDDisc`) fehlerfrei; das war ein Lauf von Hand, kein Test
im Repo.

Grenzen: Homebrews ffmpeg hat weder `drawtext` (der Streifen wird in Python gerendert und als Rohvideo
eingespielt) noch einen PGS-Encoder; die Bilduntertitel schreibt deshalb `werkzeuge/pgs.py` selbst als
`.sup` (ffmpeg kopiert sie in die M2TS bzw. kodiert sie als dvdsub in die VOB), die MKV haben nur SRT.
Die NAV-Pakete der DVDs sind leer (Menue-Navigation mit libdvdnav geht nicht, das
Lesen der IFO schon), und Kapitel liegen auf GOP-Grenzen. Das Pulldown ist hart (eingebrannte
Halbbilder); weiches Pulldown (RFF-Flags im MPEG-2) waere ein weiterer Fall.

Der Beispielserver nimmt die Medien mit `--testmedien pruefen/testmedien` als weitere Titel
(`tit-0101` ...) auf: echte Bytes ueber `/stream`, Disc-Ordner ueber `/dateien/{id}/inhalt/{pfad}`,
Technik und `/dateien/{id}/kapitel` aus den Sollwerten. S40 prueft dann einen Server gegen dieselben
Sollwerte: die Fassung mit dem Dateinamen des Mediums suchen, Technik (Dauer, Aufloesung, Bildrate,
Zeilensprung, HDR, Ton mit Codec, Kanaelen und Sprache in der B-Form, Untertitel mit `erzwungen`,
Kapitelzahl), Kapitelzeiten und Bytes am Anfang und in der Mitte vergleichen. Fuer einen echten Server
den Ordner `testmedien/` als Quelle einlesen lassen und `--testmedien` auf eine Kopie zeigen.

## Container

`Dockerfile` baut Beispielserver und Pruefung in einem Image, mit den Testmedien unter `/testmedien`:
eine Stufe `medien` auf `ubuntu:24.04` mit ffmpeg und python3 erzeugt und prueft sie (ffmpeg kommt
nicht ins Image), gebaut wird auf `swift:6.4.2-noble` (mit `--static-swift-stdlib`), zur Laufzeit
`ubuntu:24.04` mit `libcurl4t64` (Benutzer `pruefung`, Berichte unter `/berichte`). Der Selbsttest
startet den Beispielserver mit `--testmedien /testmedien` und prueft S40 mit (`TESTMEDIEN=` schaltet
das ab). Kontext ist die Wurzel des Repos, weil die Pakete mit `../`
aufeinander verweisen; `Dockerfile.dockerignore` haelt `.build` und alte Berichte heraus (BuildKit).

```bash
docker build -f pruefen/Dockerfile -t protokoll-pruefen .
docker build -f pruefen/Dockerfile --build-arg TESTEN=1 -t protokoll-pruefen .   # dazu swift test aller drei Pakete

# Selbsttest: Beispielserver im Container, Stufe C dagegen (STUFE=A|B|C, Exit-Code der Pruefung)
docker run --rm -v "$PWD/berichte:/berichte" protokoll-pruefen

# Beispielserver allein, fuer einen Client, der von aussen zugreift
docker run --rm -p 8799:8799 -e MCP_TOKEN=geheim protokoll-pruefen \
    mcp-beispielserver --host 0.0.0.0 --port 8799

# einen Server im Netz pruefen
docker run --rm -v "$PWD/berichte:/berichte" protokoll-pruefen \
    protokoll-pruefen --url https://192.168.178.148:48443 --unsicher --token mh1_... --stufe B \
    --bericht /berichte/pi
```

Unter Linux sieht die Pruefung das Zertifikat nicht: FoundationNetworking (libcurl) fragt den
Delegaten nicht danach. `--unsicher` schaltet dort die Pruefung des Zertifikats ab (Umgebungsvariable
`URLSessionCertificateAuthorityInfoFile=INSECURE_SSL_NO_VERIFY`). S03 prueft dann nur, dass
`schluessel_fingerabdruck` Base64 von 32 Bytes ist, und steht als uebersprungen im Bericht; `--pin`
lehnt die Pruefung unter Linux ab. Fuer S03 und `--pin` die Pruefung unter macOS laufen lassen.

Nicht gebaut: hier gibt es kein Docker. Geprueft ist nur, dass beide Programme mit dem Static Linux
SDK fuer `aarch64-musl` bauen (`TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl`)
und dass `docker/selbsttest.sh` mit den macOS-Binaries im `PATH` besteht (39 bestanden mit S40, S03
uebersprungen ohne TLS). Die Stufe `medien` ist ungetestet: Ubuntu 24.04 bringt ffmpeg 6.1 mit, die
Medien sind mit ffmpeg 9.0.2 erzeugt und geprueft.
Zu pruefen beim ersten echten Bau: dass der Tag `swift:6.4.2-noble` so heisst, dass libcurl zur Laufzeit
reicht (der Bau ruft dafuer beide Programme mit `--hilfe` auf) und dass `swift test` unter Glibc
durchlaeuft (lief bisher nur unter macOS).

## Tests

```bash
swift test
```

Startet die REST-Schicht des Beispielkatalogs im selben Prozess: der Plan muss bestehen, und zwei
absichtlich verbogene Antworten (falsche Gesamtgroesse in `Content-Range`, `401` als Text) muss er
finden. Sind die Testmedien erzeugt, laeuft Stufe C zusaetzlich mit `--testmedien` (S40 muss
bestehen, ein gekipptes Byte im Strom muss S40 finden); sonst wird dieser Test uebersprungen.

## Offen

- S03 und `--pin` nur unter macOS: den SPKI-Hash bestimmt `Security` (P-256 und P-384). Ereignisstrom
  und begrenztes Lesen gehen ueber einen Datentask mit Delegat und laufen auch unter Linux.
- S36 aendert einen Titel des Servers kurz (`jahr`) und stellt ihn wieder her; scheitert das
  Wiederherstellen, steht es als Abweichung im Bericht.
- `429` beim Pairing prueft der Plan nicht, weil neun wartende Kopplungen echte Geraete blockieren.

## Nacht am Pi auswerten

`nacht/nacht-auswerten.sh` liest nach einer Nacht (oder mehreren) am Pi, was der Server von selbst getan hat:
Sicherung (Zeit, Groesse, Aufschub, Pruefung), Untertitel nachts (Auftraege je Nacht, Dauer, was), Rechte der neuen
`ocr.vtt` gegen die Mediendatei, Speicher, Warnungen. Nur lesend (am Pi `journalctl`, `find`, `systemctl show`; ueber
die API nur GET), jeder Fernbefehl mit Zeitgrenze.

```bash
pruefen/nacht/nacht-auswerten.sh                      # letzte Nacht: seit heute 00:30 GMT
pruefen/nacht/nacht-auswerten.sh --seit "2026-11-17 00:30" --ziel ~/filmhort-nacht/woche/ergebnis --rest
```

`--seit` in GMT (Zeit des Pi), `--ziel` der Ergebnisordner (Standard `~/filmhort-nacht/<Tag>/ergebnis` mit `pi.txt`,
`api.json`, `zusammenfassung.txt`), `--rest` zaehlt die Bildspuren, die noch zu erkennen sind. Das Token (Recht
`lesen`) liegt ausserhalb des Repos: `~/filmhort-nacht/pruef-token` (0600), sonst `--token DATEI` oder
`FILMHORT_NACHT_TOKEN`. Nach 06:05 GMT starten, vorher ist das Untertitel-Fenster noch offen.

`nacht/spuren-zaehlen.py` zaehlt fuer jede bisher erkannte Bildspur Datei, Sprache, Bilder, Laufzeit und Bilder je
zwei Minuten (Grundlage fuer die Schwelle der unmarkierten Zwangsuntertitel, docs/offen.md). Ebenfalls nur lesend:
am Pi `find`/`grep` ueber die `*.ocr.vtt` und das Journal des Umwandlers ("n von m Bildern erkannt"), ueber die API
`GET /auftraege` und je Titel `GET /titel/{id}`; rund eine Minute.

```bash
python3 -I pruefen/nacht/spuren-zaehlen.py --aus ~/filmhort-nacht/<Tag>/spuren     # spuren.tsv, spuren.json
```
