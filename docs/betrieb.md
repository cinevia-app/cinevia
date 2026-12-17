# Betrieb: Installieren, Betreiben, Aktualisieren (Stand 11.11.2026)

Nur einen Pi und eine Platte, keine Kommandozeile: Kapitel "In zehn Minuten am Pi". Karte oder Pi kaputt:
Kapitel "Wenn der Pi kaputt ist: in zehn Minuten wieder da".

Der Server ist ein einzelnes statisches Programm (Linux aarch64 und x86_64, musl, ohne
Abhaengigkeiten). Er braucht einen Ordner fuer seine Daten (Katalog in SQLite, Tokens, Zertifikat)
und lesenden Zugriff auf die Filme. Der Umwandler ist ein zweites, optionales Programm, das Auftraege
vom Server abholt (unter Linux mit ffmpeg: Ton umwandeln, DVDs nach H.264, Vorschaubilder) und auf
demselben oder einem anderen Rechner laeuft. Schnittstellen und Optionen: `docs/server.md`, Umwandler: `docs/umwandler.md`.

Drei Wege:

| Weg | fuer | Abschnitt |
|---|---|---|
| systemd-Dienst mit `scripts/installieren.sh` | Raspberry Pi OS, Debian, Ubuntu, jede Distribution mit systemd >= 248 | 1 bis 4 |
| Docker / Docker Compose | NAS, Rechner mit Docker, ohne systemd | 5 |
| Von Hand | zum Ausprobieren | 6 |

## In zehn Minuten am Pi

Fuer alle, die nur einen Raspberry Pi und eine Platte mit Filmen haben und noch nie auf einer
Kommandozeile gearbeitet haben. Drei Befehle zum Abtippen, der Rest geht im Browser.

**Was du brauchst:** einen Raspberry Pi 4 oder 5 (ab 4 GB), sein Netzteil, eine microSD-Karte ab
16 GB, die USB-Platte mit deinen Filmen, ein Netzwerkkabel zum Router (WLAN geht auch, Kabel ist
ruhiger) und fuer die Vorbereitung einen anderen Rechner (Windows, Mac oder Linux) oder ein Telefon
fuer den Browser. Dazu das Archiv `cinevia-0.3.0-linux-aarch64.tar.gz`.

**1. Karte vorbereiten (5 Minuten).** Am anderen Rechner den *Raspberry Pi Imager* von
raspberrypi.com installieren und starten. Als Geraet deinen Pi waehlen, als System
*Raspberry Pi OS Lite (64-bit)* (unter "Raspberry Pi OS (other)"), als Ziel die Karte. Bei der
Frage nach eigenen Einstellungen "Bearbeiten" waehlen:

- Hostname: `mediathek`
- Benutzername und Passwort: frei waehlen und aufschreiben
- WLAN nur, wenn kein Kabel geht
- Reiter "Dienste": SSH aktivieren, mit Passwort

Schreiben lassen, Karte in den Pi, Netzwerkkabel und Platte anstecken, Strom an. Nach etwa zwei
Minuten ist der Pi im Netz.

**2. Anmelden.** Am anderen Rechner ein Terminal oeffnen (Windows: "PowerShell" im Startmenue,
Mac: "Terminal") und das Archiv auf den Pi kopieren, dann anmelden. `pi` durch deinen Benutzernamen
ersetzen; die Frage nach dem Schluessel mit `yes` beantworten, dann das Passwort eingeben (es
erscheint beim Tippen nicht):

```bash
scp cinevia-0.3.0-linux-aarch64.tar.gz pi@mediathek.local:
ssh pi@mediathek.local
```

Wer Tastatur und Bildschirm am Pi hat, kann sich auch direkt dort anmelden und das Archiv von
einem USB-Stick kopieren.

**3. Installieren (2 Minuten).** Auf dem Pi, Zeile fuer Zeile:

```bash
tar xzf cinevia-0.3.0-linux-aarch64.tar.gz
cd cinevia-0.3.0-linux-aarch64
sudo ./installieren.sh
```

Das Skript richtet Server und Umwandler als Dienste ein, die bei jedem Start des Pi mitstarten und
nach einem Absturz neu starten. Angesteckte Platten haengt es dauerhaft unter `/srv/cinevia/<Name>`
ein (fehlt die Platte einmal, startet der Pi trotzdem). Am Ende nennt es die Adresse fuer den Browser.
Damit der Umwandler Ton fuer den Fernseher und DVDs umwandeln kann, noch:

```bash
sudo apt install -y ffmpeg
```

Ohne ffmpeg spielt alles ab, was der Fernseher direkt kann; der Umwandler wartet und uebernimmt
ffmpeg ohne Neustart, sobald es da ist.

**4. Einrichten im Browser (3 Minuten).** Auf dem anderen Rechner oder dem Telefon, im selben Netz:

    https://mediathek.local:8443/web/

Findet der Browser `mediathek.local` nicht (aeltere Windows-Rechner, manche Android-Telefone), dieselbe Seite mit
der Zahlenadresse, die `installieren.sh` am Ende darunter nennt.

Der Browser warnt beim ersten Mal, die Verbindung sei nicht privat: Der Server hat sein Zertifikat
selbst erzeugt, die Verbindung ist trotzdem verschluesselt. "Erweitert" bzw. "Details" und "Weiter
zu mediathek.local" waehlen. Dann fuehrt die Seite durch vier Schritte:

1. **Dein Zugang:** Namen lassen oder aendern, "Zugang anlegen". Dieser Browser darf jetzt alles.
   Das geht nur aus dem eigenen Netz und nur einmal.
2. **Ordner mit Filmen:** Die Platte steht mit ihren Ordnern da, der oberste ist angekreuzt.
   "Uebernehmen", der Server liest ein. Darunter steht, was er gerade tut ("Einlesen laeuft: liest die
   Technik der Filme (12 von 40)"), und am Ende "Einlesen fertig: 40 Titel in der Liste" (bei einigen tausend
   Filmen dauert das ein paar Minuten; Schritt 4 geht schon vorher). Findet er keine Filme, sagt er es dort.
3. **Umwandeln:** Die Vorgaben passen; aendern spaeter unter "Einstellungen".
4. **Geraete koppeln:** In der App auf dem Fernseher oder Telefon den Server waehlen. Der
   sechsstellige Code, nach dem das Geraet fragt, erscheint auf dieser Seite ("Wohnzimmer (Fernseher)
   moechte sich koppeln. Code 381 204"); am Geraet eingeben. Danach steht dort "Wohnzimmer (Fernseher) ist
   gekoppelt". Ein Rechner oder Telefon ohne App oeffnet die Adresse, die unter Schritt 4 steht, fragt dort
   die Kopplung an und gibt den Code ebenso ein.

"Fertig, zu den Filmen" zeigt die Liste. Die Einrichtung bleibt in der Navigation erreichbar,
etwa fuer eine zweite Platte. Spielt ein Film im Browser nicht (die meisten Browser koennen MKV, DTS oder
HEVC nicht selbst), sagt die Seite das; in der App spielt er.

**Gemessen** (Server-Sitzung 53, `clients/referenz-web/test/einrichtung.test.mjs`, in der CI): derselbe Weg
von der Adresse im Log bis zum ersten Stream der App, nur mit der Tastatur und mit dem, was vorgelesen wird,
gegen einen frischen Server mit drei kleinen Filmen. Die Maschine braucht dafuer rund 5 s ohne Einlesen (Einlesen
8 s); ein Mensch braucht fuer Schritt 4 im Browser etwa drei Minuten (Zertifikat, Name, Ordner, Code abtippen).
Die zehn Minuten des Kapitels liegen also in Karte und Installation, nicht in der Einrichtung.

**Danach: alles im Browser.** Die Seite `https://mediathek.local:8443/web/` hat oben sechs Bereiche; fuer den
Alltag reichen diese:

- **Weitere Platte oder weiterer Ordner:** Platte anstecken, "Einrichtung", Schritt 2 "Neu suchen", Ordner ankreuzen,
  "Uebernehmen". Der Server nimmt ihn sofort, ohne Neustart. Den ganzen Pi, Systemordner oder den Ordner mit den
  Daten des Servers nimmt er nicht ("... kann keine Quelle sein"): einen Ordner auf der Platte waehlen.
- **Neue Filme:** einfach auf die Platte kopieren. Eine Minute nach der letzten Aenderung liest der Server ein; was
  noch kopiert wird, kommt beim naechsten Mal dazu ("wird noch kopiert"). Sofort: "Quellen", Quelle waehlen, "Jetzt
  einlesen".
- **Sicherung:** laeuft von selbst jede Nacht um 03:30 auf die Platte (Ordner `.cinevia-sicherung`, versteckt):
  Katalog, Zugaenge, Kopplungen, Fortschritt, Einstellungen und die gewaehlten Ordner (nicht die Filme); die letzten
  sieben Staende bleiben. Die Uhrzeit aendert "Einstellungen", "Sicherung taeglich" (leer = aus). Damit kommt alles
  wieder, wenn die Karte des Pi ausfaellt (naechstes Kapitel).
- **Waehrend ein Film laeuft** hat er Vorrang: Einlesen und Pruefsummen lesen dann langsamer, die Sicherung wartet
  (hoechstens drei Stunden) (unter "Server" steht "Stream: laeuft"). Neue Filme erscheinen dann etwas spaeter. Das
  gilt auch, wenn **andere Programme** den Rechner auslasten (etwa eine Pruefsumme ueber eine Sicherung): bei hoher
  Last tritt die Arbeit im Hintergrund noch weiter zurueck und laeuft mit niedriger Prioritaet (docs/server.md
  "Vorrang des Streams auch gegen fremde Last"; im Log "Last hoch ...").
- **Filme verschoben oder geloescht:** Der Titel bleibt in der Liste, ist aber nicht abspielbar ("Datei fehlt"), denn
  neben der fehlenden Datei liegt noch ihre Beschreibung (`<film>.mediathek.json`) mit allem, was du zum Titel
  eingestellt hast. Kommt die Datei an dieselbe Stelle zurueck, ist der Titel wieder da. Unter "Quellen", Quelle
  waehlen, zeigt **"Befunde zeigen"** je fehlender Datei, ob eine gleiche anderswo liegt und was zu tun waere; das
  aendert nichts. **"Vorschau"** und dann **"Aufraeumen"** schiebt die Beschreibungen nach `.verwaist/` auf der Platte
  (geloescht wird nichts) und nimmt die Titel aus der Liste; Titel mit Fortschritt oder auf der Merkliste bleiben.
  Hast du Filme absichtlich an einen anderen Ort gebracht und willst sie spaeter wieder einbinden, nicht
  aufraeumen: die Beschreibungen tragen die Zuordnung.
- **Neue Fassung des Servers:** unter "Server", Abschnitt "Aktualisierung". Der Server sieht jede Nacht nach; "Jetzt
  nachsehen" tut es sofort. Steht eine Fassung unter "Verfuegbar", spielt **"Einspielen"** sie ein: der Server prueft
  Signatur und Pruefsumme, tauscht die Programme, startet neu und ist nach etwa einer Minute wieder da; Katalog,
  Zugaenge und Einstellungen bleiben. Startet die neue Fassung nicht, laeuft die vorige weiter ("Stand: fehlgeschlagen"
  mit Grund). Ohne Internet oder solange es keine veroeffentlichte Freigabe gibt, steht dort "Kanal nicht erreichbar";
  dann geht es wie bisher mit dem neuen Archiv und `sudo ./aktualisieren.sh` (Abschnitt 3).
- **Was tut der Server gerade?** Ganz oben unter "Server" steht eine Zeile mit vier Teilen, jeder mit Stand und
  naechstem Schritt (Server-Sitzung 45): **Einlesen** (laeuft seit 2 min und welcher Schritt, oder fertig um 18:12;
  wieder, wenn sich auf der Platte etwas aendert), **Technik** (12 von 40 Dateien, gebremst, weil ein Stream laeuft),
  **Sicherung** (zuletzt, naechste; oder "aus" mit dem Hinweis auf Einstellungen) und **Pruefung** der Sicherung
  (wiederherstellbar, geprueft um 03:30; naechste nach der naechsten Sicherung). Jeder Teil ist ein Verweis auf seine
  Seite (Quellen, Einstellungen, Server). Waehrend eines Einlesens zieht die Zeile alle 3 Sekunden nach; vorgelesen
  wird sie beim Oeffnen und bei jedem Wechsel (Schritt, Bremse, Ergebnis der Pruefung, neue Sicherung), nicht bei jeder
  Zahl. Die Zahlen kommen aus `GET /einstellungen` (Feld `einlesen`, Recht `verwalten`); ohne dieses Recht zeigt die
  Zeile nur, was `/gesundheit` sagt.
- **Laeuft alles?** Unter "Server" steht "Gesundheit: ok". Steht dort "Eingeschraenkt", nennt die Zeile den Grund:

  | Grund | Was hilft |
  |---|---|
  | Platz knapp im Datenordner | Auf der Karte des Pi ist weniger als 1 GB frei; der Server liest nichts mehr ein, bis wieder Platz ist. Platz schaffen oder eine groessere Karte nehmen |
  | Platz knapp bei den Sicherungen | Wie oben, nur die taegliche Sicherung faellt aus |
  | nach einem Absturz neu gestartet | Steht eine Stunde lang da. Kommt es oefter: Netzteil pruefen (der Pi braucht das Original-Netzteil) |
  | einem Umwandler fehlt ffmpeg | `sudo apt install -y ffmpeg` (Schritt 3); abspielen geht auch ohne |

**Wenn etwas nicht klappt**

| Was du siehst | Was hilft |
|---|---|
| `mediathek.local` wird nicht gefunden (aeltere Windows-Rechner, manche Android-Telefone) | Die Zahlenadresse nehmen: auf dem Pi `hostname -I` eingeben, dann `https://<erste Zahl>:8443/web/` |
| "nur aus dem eigenen Netz" beim Zugang | Die Seite im selben Netz wie der Pi oeffnen, nicht ueber das Mobilnetz |
| "Schon eingerichtet" | Jemand hat den Zugang schon angelegt; dieses Geraet mit einem Code koppeln |
| Die Platte fehlt in der Liste | Platte anstecken, `sudo ./installieren.sh` noch einmal starten (es aendert nur, was fehlt), dann "Neu suchen" |
| Der Hinweis, der Desktop haenge eine Platte unter `/media` ein | Der Dienst darf dort oft nicht lesen: Platte abziehen, Skript noch einmal starten, wieder anstecken |
| Ein Film spielt am Fernseher nicht | `sudo apt install -y ffmpeg` (Schritt 3); der Umwandler bereitet ihn dann vor |
| Laeuft der Server? | `systemctl status cinevia-server` und `journalctl -u cinevia-server -n 50` |

Neue Fassungen kommen ueber "Server", "Aktualisierung", "Einspielen" (oben); ohne Kanal spielt
`sudo ./aktualisieren.sh` aus dem neuen Archiv sie ein (Abschnitt 3). Katalog, Zugaenge und Einstellungen bleiben.

### Bedienung ohne Maus

Die Verwaltung im Browser (`/web/`: Einrichtung, Server, Quellen, Auftraege, Befunde, Aktualisierung) geht ganz mit der
Tastatur und mit VoiceOver (Server-Sitzung 43):

| Taste | Was passiert |
|---|---|
| Tab, Umschalt-Tab | durch alles, was sich bedienen laesst, in der Reihenfolge der Seite: zuerst "Zum Inhalt", dann Profil, Entkoppeln, die Bereiche, dann die Ansicht. Gesperrte Knoepfe (etwa "Einreihen" vor der Vorschau) uebergeht Tab. Ein Knopf, der gerade arbeitet ("Jetzt einlesen" waehrend des Einlesens), behaelt den Fokus und heisst "gedimmt", bis er fertig ist |
| Enter | Verweis folgen, Knopf druecken, Formular abschicken (Leertaste fuer Knoepfe und Kaestchen) |
| Escape | schliesst, was offen ist, von innen nach aussen: aufgeklappte Details, eine Vorschau vor "Einreihen" bzw. "Aufraeumen" (verwirft sie), die geoeffnete Quelle (der Fokus steht danach wieder auf ihrem Verweis). Im Suchfeld und in Auswahllisten bleibt Escape beim Browser. Rueckfragen ("... abbrechen?") und die PIN eines Profils sind Abfragen des Browsers: Enter bestaetigt, Escape bricht ab |
| Safari | Tab erreicht Verweise erst mit "Safari, Einstellungen, Erweitert, Mit Tabulatortaste jedes Objekt auf Webseiten markieren" (oder Wahl-Tab) |

**Wohin der Fokus geht:** nach einem Wechsel des Bereichs auf dessen Ueberschrift (VoiceOver liest sie vor), beim
Oeffnen einer Quelle auf ihren Namen, zurueck vom Film auf seinen Eintrag in der Liste, nach dem Anlegen des Zugangs
bei der Einrichtung auf "2. Ordner mit Filmen", nach einer Vorschau mit Treffern auf den Knopf, der sie ausfuehrt.
Verschwindet etwas mit dem Fokus, springt er auf die Ueberschrift der Ansicht statt an den Anfang der Seite.

**Was vorgelesen wird** (ohne dass der Fokus dorthin muss): Meldungen ("Gespeichert", Fehler sofort), das Ergebnis
einer Vorschau, neue Kopplungen bei der Einrichtung mit Geraet und Code ("381 204"), der angekuendigte Neustart beim
Erscheinen, bei 10 Sekunden Rest und wenn der Server wieder da ist (die sichtbare Zeile zaehlt jede Sekunde, vorgelesen
wird sie nicht jede Sekunde), Einlesen und Aktualisierung bei jedem Wechsel des Zustands und sonst hoechstens alle
15 Sekunden. Knoepfe, die es in jeder Zeile gibt, tragen ihren Zusammenhang im Namen ("Wiederholen: Auftrag auf-12
(video_umwandeln, tit-7)").

Zum Nachsehen in der Konsole des Browsers: `referenzWeb.zugaenglichkeit()` nennt die Ansicht, wo der Fokus steht,
wie viele Elemente sich bedienen lassen und welche keinen Namen haben. Tests: `clients/referenz-web/test/tastatur.test.mjs`,
Tastaturrunde im Safari-Ablauftest (`test/safari.js`) und seit Server-Sitzung 50 `test/barrierefrei.test.mjs` (axe-core und
Tab-Durchgang je Ansicht im echten Browser gegen einen Wegwerf-Server, in der CI).

## Wenn der Pi kaputt ist: in zehn Minuten wieder da

Die Karte im Pi gibt nach Jahren am ehesten auf, manchmal der Pi selbst. Die Filme liegen auf der Platte und sind
nicht betroffen. Alles andere sichert der Server jede Nacht um 03:30 ebenfalls auf die Platte (Kapitel oben,
"Sicherung"): Zugaenge, gekoppelte Geraete, Fortschritt und Merkliste, Einstellungen, die gewaehlten Ordner, den
Stand der Pruefliste und das Zertifikat des Servers. Mit diesem Zertifikat erkennen Fernseher und Telefone den neuen
Pi als ihren alten: **sie bleiben gekoppelt**, niemand muss einen Code eintippen.

**Was du brauchst:** eine neue microSD-Karte (oder einen neuen Pi mit Karte), die Platte und wie beim ersten Mal das
Archiv `cinevia-0.3.0-linux-aarch64.tar.gz` (oder eine neuere Fassung, nie eine aeltere als die, die zuletzt lief).

**1. Karte vorbereiten.** Genau wie in "In zehn Minuten am Pi" Schritt 1, mit **demselben Hostnamen** wie vorher
(`mediathek`): unter diesem Namen suchen die Geraete den Server.

**2. Platte anstecken, anmelden.** Platte und Netzwerkkabel an den Pi, Strom an, dann wie Schritt 2 das Archiv
kopieren und anmelden.

**3. Installieren und zurueckholen (2 Minuten).** Auf dem Pi, Zeile fuer Zeile:

```bash
tar xzf cinevia-0.3.0-linux-aarch64.tar.gz
cd cinevia-0.3.0-linux-aarch64
sudo ./installieren.sh --wiederherstellen
```

Das Skript haengt die Platte wieder ein, sucht auf ihr die neueste Sicherung, prueft jede Datei gegen ihre
Pruefsumme und spielt sie ein, bevor der Server zum ersten Mal startet. Es meldet "Stand ... Pruefsummen in
Ordnung" und am Ende wie immer die Adresse. (Wer nur `sudo ./installieren.sh` tippt, bekommt den Hinweis, dass auf
der Platte eine Sicherung liegt, und kann den Befehl mit `--wiederherstellen` einfach noch einmal starten.)

**4. Im Browser nachsehen.** `https://mediathek.local:8443/web/` wie gewohnt; der Browser warnt nicht neu, denn das
Zertifikat ist das alte. Es gibt keine Einrichtung, dein Zugang gilt. Unter "Einstellungen" steht
"Wiederhergestellt aus der Sicherung vom ..." mit Datum und Uhrzeit des Standes. Fernseher und Telefone spielen
sofort weiter, mit Fortschritt und Merkliste.

Was zwischen der letzten Sicherung (03:30) und dem Ausfall dazukam, fehlt: ein Fortschritt von gestern Abend, ein
Geraet, das du erst danach gekoppelt hast (dieses einmal neu koppeln). Neue Filme auf der Platte findet der Server
beim Einlesen von selbst.

**Wenn etwas nicht klappt**

| Was du siehst | Was hilft |
|---|---|
| "Keine Sicherung gefunden" | Ist die Platte angesteckt? Das Skript sucht unter `/srv/cinevia/<Name der Platte>/.cinevia-sicherung`. Liegt die Sicherung woanders (Stick, anderer Ordner): `sudo ./installieren.sh --sicherung /pfad/zum/ordner` |
| "stammt von einer neueren Fassung" | Das Archiv ist aelter als der Server, der die Sicherung angelegt hat: das Archiv der neueren Fassung nehmen |
| "Pruefsumme ... stimmt nicht" | Dieser Stand ist beschaedigt, eingespielt wurde nichts. Den vorigen nehmen: `ls /srv/cinevia/*/.cinevia-sicherung/`, dann `sudo ./installieren.sh --sicherung /srv/cinevia/<Name>/.cinevia-sicherung/sicherung-<Zeit>` |
| Geraete fragen nach einem neuen Code | Anderer Hostname als vorher, oder der Stand stammt von vor der Kopplung. Hostname zuruecksetzen (`sudo raspi-config`, "System Options", "Hostname") oder das Geraet neu koppeln |
| "Sicherung ... faellt aus: Ordner fehlt" im Log | Die Platte war zur Uhrzeit nicht eingehaengt; der Server legt die Sicherung dann absichtlich nicht auf der Karte an. Platte pruefen (`ls /srv/cinevia/`) |

**Auch die Platte kann ausfallen.** Gegen den Ausfall der Platte hilft keine Sicherung auf ihr selbst. Wer die
Filme auf einer zweiten Platte doppelt hat, kopiert ab und zu auch den Ordner `.cinevia-sicherung` dorthin.

**Aeltere Installationen auf den heutigen Stand** (0.2.0 oder 0.3.0 vor der Einrichtung im Browser): nichts von Hand.
Programm tauschen (Kapitel 3), neu starten; der Server hebt Katalog und Zugang beim Start an. Zugaenge, gekoppelte
Geraete, Fortschritt, Merkliste, Einstellungen, Quellen und Schluessel bleiben, eine alte Sicherung laesst sich mit
dem heutigen `wiederherstellen` einspielen. Gibt es einen Zugang mit `verwalten` (das Token aus der Anleitung, `token
anlegen ... verwalten`, oder ein Geraet, das unter 0.2.0 als erstes gekoppelt hat), gilt der Server als eingerichtet.
Hatte die Installation nur das Token des Umwandlers aus `installieren.sh` und gekoppelte Geraete, zeigt der Browser
einmal die Einrichtung: sie gibt den ersten Zugang mit `verwalten`, die Geraete bleiben gekoppelt. Geprueft mit den
Servern von damals: `scripts/pruefe-alte-daten.sh` (Pruefpunkt S70, CI `testen:alte-daten`).

**Aeltere Installationen** (vor Server-Sitzung 38) sichern nur, wenn unter "Einstellungen" eine Uhrzeit steht, und
dann nach `/var/lib/cinevia/sicherungen` auf der Karte. Umstellen auf die Platte, einmal (`<Name>` wie unter
`/srv/cinevia/`):

```bash
sudo install -d -m 700 -o cinevia -g cinevia /srv/cinevia/<Name>/.cinevia-sicherung
sudo nano /etc/cinevia/konfiguration.json   # Zeile ergaenzen: "sicherungOrdner": "/srv/cinevia/<Name>/.cinevia-sicherung",
sudo systemctl restart cinevia-server
```

Dann unter "Einstellungen", "Sicherung taeglich" eine Uhrzeit eintragen, falls dort noch keine steht.

## 1. Installieren (systemd)

Voraussetzungen: Linux mit systemd ab 248 (Raspberry Pi OS und Debian ab 12, Ubuntu ab 22.04),
64 Bit (aarch64 oder x86_64; ein Pi 3, 4 oder 5 mit 64-Bit-System), `useradd` und `runuser`
(util-linux, ueberall da). Fuer den Umwandler zusaetzlich `ffmpeg` und `curl`.

Die Binaries kommen aus `dist/` (gebaut mit `scripts/baue-linux.sh` auf einem Mac) oder aus einem
Release-Archiv, das dieselben Dateien und die Skripte enthaelt. Jedes Binary hat eine
`.sha256` daneben; die Skripte pruefen sie, bevor sie etwas anfassen.

```bash
# ohne Argumente: Server und Umwandler, angesteckte Platten nach /srv/cinevia, Quellen im Browser
sudo scripts/installieren.sh

# Server mit zwei festen Quellen, Standard-Port 8443
sudo scripts/installieren.sh --quelle /mnt/raid/filme --quelle /mnt/raid/archiv

# vorher ansehen, was passieren wuerde (auch ohne root)
scripts/installieren.sh --probe --quelle /mnt/raid/filme
```

Das Skript

- prueft die Pruefsummen von Server und Browser-Client (`web.sha256`),
- legt den Systemnutzer `cinevia` an (ohne Anmeldung, Heimat `/var/lib/cinevia`),
- legt ab: `/usr/local/bin/cinevia-server`, `/usr/local/share/cinevia/web/` (Browser-Client
  unter `/web/`), `/usr/local/share/cinevia/betrieb.md` (diese Datei),
- schreibt `/etc/cinevia/konfiguration.json` mit Quellen, Port und `webOrdner`, aber nur, wenn
  es die Datei noch nicht gibt (Modus 0640, root:cinevia),
- legt `/var/lib/cinevia` an (0750, cinevia) fuer Katalog, Tokens, Zertifikat,
- haengt angesteckte, nicht eingehaengte Platten (ab 8 GB, nicht die Systemplatte, ext4, btrfs, xfs,
  exFAT, FAT, NTFS) unter `/srv/cinevia/<Name>` ein, mit einer Zeile in `/etc/fstab` (UUID, `nofail`;
  FAT, exFAT und NTFS gehoeren dem Nutzer `cinevia`); `--ohne-platten` laesst das,
- installiert `/etc/systemd/system/cinevia-server.service` (Schreibrecht unter `/srv`, `/mnt`,
  `/media`, `/run/media`, soweit die Dateirechte es erlauben) und fuer `--quelle` an anderen Orten
  ein Drop-in `cinevia-server.service.d/quellen.conf` (der Server legt neben jede Datei eine
  `<datei>.mediathek.json`, abschaltbar mit `"sidecars": false`),
- richtet den Umwandler mit ein, wenn sein Binary daliegt (Abschnitt 4; `--ohne-umwandler` laesst ihn weg),
- startet die Dienste und nennt die Adresse fuer die Einrichtung im Browser.

Optionen: `--port N`, `--von DIR` (Ordner mit den Binaries), `--arch aarch64|x86_64`,
`--ohne-umwandler`, `--ohne-platten`, `--ohne-start`, `--probe`, `--wurzel DIR` (alles unter DIR ablegen, ohne Nutzer und systemctl; so
prueft `scripts/pruefe-betrieb.sh` die Skripte ohne root; `scripts/pruefe-erstinstallation.sh` spielt
dazu die Installation ohne Argumente mit einer Platte und die Einrichtung ueber HTTP durch).

**Danach:** im Browser `https://<rechner>.local:8443/web/` oeffnen und einrichten (Kapitel "In zehn
Minuten am Pi", Schnittstelle: docs/server.md "Einrichtung"). Ohne Browser ein Token fuer sich selbst
anlegen (das Geheimnis erscheint nur einmal):

```bash
sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia \
    --name ich --rechte lesen,abspielen,steuern,pflegen,verwalten
```

Oder ein Geraet koppeln (Abschnitt "Geraet koppeln" unten). Die erste Kopplung, solange es kein Token mit
`verwalten` gibt, bekommt auch `verwalten` (das Token des Umwandlers zaehlt nicht).

#### Geraet koppeln

Das Geraet schickt `POST /pairing`, der Server haelt einen sechsstelligen Code fuenf Minuten lang bereit (nur im
Speicher). Wo der Code steht, mit dem Namen des Geraets und einer Kennung aus vier Zeichen:

1. **Browser:** `/web/#/kopplung` (Ziel des Knopfs "Server-Seite oeffnen" der App), mit Knopf "Freigeben"; auf jeder
   anderen Seite steht ein Hinweis oben. Nur mit `verwalten`. Ein Browser ohne Zugang bekommt einen mit
   `sudo cinevia-server web-link`: Link `https://<adresse>:8443/web/#/anmelden/<token>`, 15 Minuten gueltig; die Seite
   tauscht ihn gegen ein eigenes Token und widerruft das des Links.
2. **Kommandozeile am Server:** `sudo cinevia-server kopplung` (`--warten`: bis zu 5 Minuten auf ein Geraet warten),
   `sudo cinevia-server kopplung bestaetigen <code>` gibt frei. Beide fragen den laufenden Dienst mit dem Schluessel
   aus `/var/lib/cinevia/ort.schluessel` (0600, bei jedem Start neu, gilt nur vom selben Rechner ohne Proxy und nur
   fuer Kopplungen und den Einmal-Link); daher `sudo`. Fallback ohne laufenden Befehl: `journalctl -u cinevia-server
   -n 50 | grep Kopplung`.
3. **MCP:** `kopplungen_wartend` (Recht `verwalten`), ab Werk aus: `"mcpKopplung": true` in konfiguration.json und
   Neustart. Jedes Lesen steht im Audit.

**Freigeben** (Browser, `kopplung bestaetigen`, `POST /pairing/{id}/freigeben`): eine App, die den Stand ihrer
Kopplung abfragt (Erweiterung `pairing_freigabe`), bekommt den Code dann selbst und koppelt ohne Eintippen; aeltere
Apps fragen weiter nach dem Code. Zeigt das Geraet eine Kennung, vorher vergleichen. `diagnose` nennt wartende
Kopplungen ohne Code.

### Raspberry Pi

Raspberry Pi OS (64 Bit, Bookworm oder neuer) ist ein Debian; es gilt dasselbe. Hinweise aus dem
Messlauf (`docs/spike-6-pi.md`): der Server braucht auf dem Pi 13 MB nach dem Start und unter 40 MB
bei drei parallelen Streams, die zusammen das Gigabit-Netz fuellen; HLS (Browser, Geraete ohne
MKV-Wiedergabe) kostet rund 100 MB je gleichzeitig abspielendem Client, und der Speicher geht danach nur
nach und nach zurueck (docs/server.md "Betrieb unter Last"), also auf einem Pi mit 1 GB hoechstens zwei
bis drei HLS-Clients. Filme auf USB- oder Netzlaufwerken einhaengen, bevor der Dienst startet
(`/etc/fstab` mit `nofail`; die Unit wartet auf `remote-fs.target`). Ordner auf Netzlaufwerken (NFS, SMB)
beobachtet der Server nicht per inotify, die liest er nach Zeitplan neu (`einlesenAlleSekunden`).

### Debian und Ubuntu

Wie oben. Firewall: `sudo ufw allow 8443/tcp` und fuer Bonjour `sudo ufw allow 5353/udp`. Der
Server kuendigt sich selbst per mDNS an (`_cinevia._tcp`) und laeuft neben Avahi.

## 2. Betreiben

```bash
systemctl status cinevia-server
journalctl -u cinevia-server -f              # Log; Stufen mit -p warning, -p err
journalctl -u cinevia-server -b -o cat       # ohne Zeitstempel, seit dem Start
sudo systemctl restart cinevia-server
sudo systemctl edit cinevia-server           # eigenes Drop-in (bleibt bei Aktualisierungen)
systemd-analyze security cinevia-server      # Haertung ansehen
```

Unter systemd schreibt der Server ohne eigenen Zeitstempel und mit Stufe (`<4>` = warning), journald
uebernimmt beides. Die Log-Stufe steht in `konfiguration.json` (`"logStufe": "debug"`).

**Konfiguration** in `/etc/cinevia/konfiguration.json`; alle Felder in `docs/server.md` (Start).
Unbekannte Felder sind ein Fehler, damit Tippfehler auffallen. Nach einer Aenderung:
`sudo systemctl restart cinevia-server`. Kommt eine Quelle dazu, auch die Zeile
`ReadWritePaths="-/pfad"` in `cinevia-server.service.d/quellen.conf` ergaenzen und
`sudo systemctl daemon-reload`.

**Verwaltung im Browser** (Server-Sitzung 25): `https://<server>:8443/web/` ist der Referenz-Client aus
`webOrdner`. Nach dem Koppeln (oder mit einem Token aus `cinevia-server token anlegen`) stehen oben die
Bereiche Titel, Auftraege, Einstellungen, Quellen und Server:

| Seite | zeigt und kann | Recht |
|---|---|---|
| Auftraege | Uebersicht (Stand, laeuft seit, naechster fertig, naechster Start und worauf er wartet, Nachtfenster, Tagesgrenze, Platz, je Umwandler was er kann und was ihm fehlt, etwa `fehlt: tesseract`), Liste nach Art und Status mit `nach`; DVDs einreihen erst als Vorschau (`probe`), dann mit Rueckfrage; Wiederholen bei `fehler`/`abgebrochen`, Abbrechen bei `wartet`/`laeuft`. `untertitel_erkennen` (Server-Sitzung 47) mit Spur und Sprache, Fortschritt ("Bild 12 von 910"), Ergebnis als Spur ab 10001 und, wenn ihn kein Umwandler bekommt oder er scheitert, dem naechsten Schritt (`fehlt: tesseract`: installieren, dann Wiederholen) | lesen; Einreihen, Wiederholen, Abbrechen `pflegen` |
| Titel | Fassungen mit Technik; "Bilduntertitel als Text erkennen" unter den Fassungen: Bildspur (PGS, VobSub) einer Datei waehlen, Sprache leer = die der Spur, mit Rueckfrage anlegen; nicht fuer Abbilder | Formular nur mit `verwalten`; Anlegen `pflegen` |
| Einstellungen | Nachtfenster, Reihenfolge, gleichzeitig, je Tag, Sicherung taeglich mit Herkunft je Feld; leer = aus; nur geaenderte Felder gehen per `PATCH`; ueber die API gesetzte Werte verwerfen (`zuruecksetzen`) | verwalten |
| Quellen | Quellen mit Dateizahl und Erreichbarkeit, je Quelle die verwaisten Sidecars (Titel, woran sie haengen); Aufraeumen erst als Vorschau, dann mit Rueckfrage; "Jetzt einlesen" (ganze Quelle oder ein Ordner, der Stand des Scan-Auftrags laeuft mit); Dateien wie auf dem Datentraeger mit Titeln und Sidecar, filterbar (ohne Sidecar, verwaist, Video, Abbilder) | lesen; Aufraeumen und Einlesen `pflegen`; Dateien `verwalten` |
| Server | Name, Software, Protokoll, Erweiterungen, Gesundheit, Laufzeit, Last (Hinweis bei Last ueber der Kernzahl) | keins |

**Bilduntertitel im Browser** (Server-Sitzung 29): beim Abspielen stehen PGS- und VobSub-Spuren, die HLS nicht
traegt, als "Bilder vom Server" in der Untertitel-Auswahl; ohne Wahl zeigt der Client die erzwungene Spur der
Tonsprache. Bei Abbildern und M2TS liest der Server die Spuren beim ersten Mal aus dem ganzen Titel (am Pi bei
30 GB einige Minuten); die Zeile unter dem Video nennt dann den Fortschritt, der Client fragt selbst wieder
nach. Je Wiedergabe hoechstens zwei Bildabrufe zugleich.

Fehlt dem Token ein Recht, sagt die Seite welches (`403` mit `recht_noetig`). Texte des Servers kommen
nach `*_code` auf Deutsch oder Englisch (Sprache des Browsers). Fuer die Verwaltung genuegt ein eigenes
Token, etwa `--rechte lesen,pflegen,verwalten`; es liegt im `localStorage` des Browsers.

**Last:** `GET /api/v1/server` nennt in `last` Loadavg, iowait (Prozent seit der vorigen Abfrage) und
die Dauer der letzten Katalogabfrage. Ein Client, der in einer Schleife feuert, bekommt ab 20 Anfragen
je Sekunde `429` (Log "Anfragegrenze: tok-... ueber 20 je Sekunde", Audit `anfragegrenze`); das Token
dann in der App pruefen oder mit `cinevia-server token widerrufen` sperren. Grosse Kopien in eine
Quelle (rsync, tar) liest der Server erst nach 60 s Ruhe und ueberspringt Dateien, die noch wachsen.

**Ueberwachen:** `GET /api/v1/gesundheit` braucht kein Token und antwortet `200` mit `status`,
`version`, `laufzeit_sekunden` und `katalog_bereit` (erstes Einlesen seit dem Start fertig; bis dahin gilt
der Katalog vom letzten Lauf, der Server ist also schon benutzbar). Fuer Uptime-Pruefer (Uptime Kuma,
Gatus): HTTP-Pruefung auf diese Adresse, TLS-Fehler ignorieren (selbst signiert). Auf dem Rechner selbst
fragt `cinevia-server gesundheit` (Standard `https://127.0.0.1:8443`, `--port`, `--ohne-tls`; Exit 0 oder
1, ohne Zertifikatspruefung), etwa in einem Skript oder als Docker-Healthcheck (Abschnitt 5).

`GET /api/v1/metrics` liefert Prometheus-Textformat und braucht ein Token mit dem Recht `messen` (nur
das; damit kann der Scraper keinen Katalog lesen):

```bash
sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia --name Prometheus --rechte messen \
    | sed -n 2p | sudo tee /etc/prometheus/cinevia.token >/dev/null
sudo chown prometheus /etc/prometheus/cinevia.token && sudo chmod 0400 /etc/prometheus/cinevia.token
```

```yaml
# /etc/prometheus/prometheus.yml (Ausschnitt), Prometheus auf demselben Rechner
scrape_configs:
  - job_name: cinevia
    scheme: https
    metrics_path: /api/v1/metrics
    scrape_interval: 30s
    authorization:
      credentials_file: /etc/prometheus/cinevia.token
    tls_config:
      insecure_skip_verify: true   # selbst signiert; ueber das Netz besser ein eigenes Zertifikat
    static_configs:
      - targets: ["127.0.0.1:8443"]
```

Laeuft Prometheus in einem Container (wie am Pi, Prometheus 2.41 im Docker-Netz), ist `127.0.0.1` der
Container selbst: dann die Adresse des Rechners im LAN als Ziel nehmen (der Server bindet an alle
Adressen) oder `host.docker.internal` mit `extra_hosts: ["host.docker.internal:host-gateway"]` im
Compose-Dienst von Prometheus, und die Token-Datei mit einhaengen. `credentials_file` gibt es seit
Prometheus 2.26.

| Metrik | Art | Bedeutung |
|---|---|---|
| `filmhort_anfragen_total{route,methode,status}` | Zaehler | beantwortete Anfragen; `route` ist die Pfadvorlage (`/titel/{titel_id}`), dazu `/mcp`, `/web`, `vorab` (OPTIONS) und `unbekannt` |
| `filmhort_gesendet_bytes_total` | Zaehler | Bytes in Antwortkoerpern (Streams je Block, auch abgebrochene) |
| `filmhort_streams_laufend` | Stand | gerade ausgelieferte Dateien (Stream, Titelstrom, Abbild-Inhalt) |
| `filmhort_anfragegrenze_abgewiesen_total` | Zaehler | `429` der Anfragegrenze |
| `filmhort_auftraege{art,status}` | Stand | Auftraege je Art und Status (jede bekannte Kombination, auch 0) |
| `filmhort_auftraege_neu_vergeben_total{grund}` | Zaehler | Eben vergebene Auftraege, die sofort wieder `wartet` sind: `nicht_bestaetigt` (Umwandler mit `empfang_bestaetigen` hat sich nicht in 5 s gemeldet), `verbindung_zu` (Verbindung beim Vergeben schon geschlossen); Server-Sitzung 52 |
| `filmhort_katalog_titel`, `filmhort_katalog_dateien{zustand="da"\|"fehlt"}` | Stand | Katalog; `fehlt` = nur die Sidecar ist noch da |
| `filmhort_katalog_titel_nicht_verfuegbar{grund}` | Stand | `abbild_fehlt`, `wird_kopiert`, `quelle_nicht_erreichbar` |
| `filmhort_last_loadavg{minuten}`, `filmhort_last_iowait_prozent` | Stand | wie `last` in `GET /server` (iowait nur Linux) |
| `filmhort_katalog_abfrage_sekunden` | Stand | Dauer der letzten Katalogabfrage |
| `filmhort_speicher_rss_bytes` | Stand | Arbeitsspeicher des Servers |
| `filmhort_speicher_rss_spitze_bytes` | Stand | Linux: hoechste RSS seit dem Start (`VmHWM`) |
| `filmhort_speicher_anonym_bytes`, `filmhort_speicher_lazyfree_bytes` | Stand | Linux: anonyme Seiten; davon mit `MADV_FREE` freigegeben, aber noch in RSS (der Kernel holt sie bei Bedarf) |
| `filmhort_speicher_heap_bytes` | Stand | macOS: lebende Bytes im Allokator |
| `filmhort_speicher_sqlite_bytes` | Stand | SQLite (nur wo die Bibliothek es zaehlt, also nicht mit der SQLite von macOS) |
| `filmhort_speicher_zwischenspeicher_eintraege{speicher}`, `_bytes`, `_grenze_eintraege`, `_grenze_bytes`, `_leerlauf_sekunden` | Stand | je Zwischenspeicher (`titel`, `untertitel_spuren`, `untertitel_bilder`, `hls_index`, `hls_segmente` (laufende Segmentanfragen), `abbilder`, `titelstroeme`; docs/server.md "Zwischenspeicher"): Eintraege, geschaetzte Bytes, Grenzen, Sekunden seit dem letzten Abruf (fehlt, wenn leer) |
| `filmhort_speicher_ablage_bytes{ablage="untertitel"}`, `filmhort_speicher_ablage_grenze_bytes` | Stand | Untertitel-Ablage auf der Platte (Grenze 512 MB) |
| `filmhort_laufzeit_sekunden`, `filmhort_katalog_bereit`, `filmhort_info{version}` | Stand | wie `/gesundheit` |
| `filmhort_einlesen_laeufe_total`, `filmhort_einlesen_sekunden_total`, `filmhort_einlesen_technik_dateien_total` | Zaehler | fertige Laeufe des Einlesens (Start, Beobachter, Zeitplan, Scan), ihre Dauer zusammen, Dateien mit gelesener Technik |
| `filmhort_einlesen_letzter_lauf_sekunden`, `_letzter_lauf_technik_dateien`, `_letzter_lauf_gebremst_dateien` | Stand | letzter fertiger Lauf (fehlt vor dem ersten); gebremst = waehrend eines Streams |
| `filmhort_einlesen_laeuft_sekunden` | Stand | so lange laeuft das Einlesen gerade schon, 0 ohne Lauf |
| `filmhort_hintergrund_gelesen_bytes_total{art}`, `filmhort_hintergrund_zugriffe_total{art}` | Zaehler | Lesen im Hintergrund je `art` (`technik`, `kopfsumme`, `pruefsumme`); docs/server.md "Einlesen schonen" |
| `filmhort_schreib_bytes_total{ziel}`, `filmhort_schreib_vorgaenge_total{ziel}` | Zaehler | was der Server dauerhaft schreibt, je Ziel: `katalog`, `zugang`, `abgleich` (Seiten der Datenbanken ins WAL), `audit`, `stand` (kleine Dateien im Datenverzeichnis), `ablage` (Bilder, Untertitel), `log`, `sicherung`, `quelle` (Platte der Filme, nicht die Karte); Abschnitt "Was der Pi schreibt" |
| `filmhort_schreib_prozess_bytes_total` | Zaehler | nur Linux: was der Kernel fuer den Server an Blockgeraete uebergeben hat (`/proc/self/io`, alle Dateisysteme) |
| `filmhort_schreib_fortschritt_gemeldet_total`, `_laeufe_total`, `_ausstehend` | Zaehler, Stand | gemeldete Wiedergabestaende, Schreiblaeufe (gebuendelt) und was noch aussteht |
| `filmhort_audit_eintraege`, `filmhort_audit_bytes`, `filmhort_audit_abschnitte`, `filmhort_audit_grenze_bytes`, `filmhort_audit_grenze_tage` | Stand | Audit-Log auf der Platte und seine Grenzen |
| `filmhort_hintergrund_gewartet_sekunden_total` | Zaehler | so lange hat das Lesen im Hintergrund einem Stream den Vortritt gelassen |
| `filmhort_hintergrund_gewartet_last_sekunden_total`, `_gewartet_anlauf_sekunden_total` | Zaehler | Teile davon: wegen fremder Last (Lastdruck) bzw. weil ein HLS-Stream anlief (Server-Sitzung 46) |
| `filmhort_hintergrund_zugriffe_last_total` | Zaehler | Zugriffe im Hintergrund, die unter fremder Last gebremst liefen |
| `filmhort_hintergrund_threads`, `filmhort_hintergrund_prioritaet_gesenkt{art="cpu"\|"io"}` | Stand | Threads fuer das Lesen im Hintergrund und ob ihre Prioritaet gesenkt ist (nice 10, E/A best effort 7; 0, wenn das System es nicht erlaubt) |
| `filmhort_last_hoch` | Stand | 1, solange fremde Last den Hintergrund bremst (Lastdruck, docs/server.md); dazu `_hoch_sekunden_total` und `_hoch_wechsel_total` (Zaehler) |
| `filmhort_last_fremd_cpu_prozent`, `_eigen_cpu_prozent`, `_fremd_iowait_prozent`, `_eigen_io_anteil_prozent` | Stand | worauf der Lastdruck schaut: CPU und iowait anderer Programme (geglaettet) gegen den eigenen Anteil |
| `filmhort_hls_anlauf_total`, `_anlauf_gemessen_total`, `_anlauf_langsam_total` | Zaehler | begonnene Anlaeufe je Stream (Datei, Playlist, Winkel, Zuschauer), gemessene, und solche ueber 2 s (dann auch Logzeile "HLS-Anlauf ... langsam") |
| `filmhort_hls_anlauf_ms`, `_ms_summe`, `_ms_hoechstens`, `_laufend` | Stand | letzter Anlauf bis zum ersten Video- und Tonsegment (Index eingeschlossen), Summe, hoechster, gerade laufende |
| `filmhort_hls_vorrang_gewartet_sekunden_total` | Zaehler | so lange haben Segmente laufender Streams einem anlaufenden den Vortritt gelassen (hoechstens 2 s je Segment) |

Schwellen fuer den Speicher (Pi mit 1 GB, Ziel dauerhaft unter 256 MB): `filmhort_speicher_rss_bytes -
filmhort_speicher_lazyfree_bytes > 256e6` fuer 15 Minuten (was nach Abzug der zurueckholbaren Seiten
bleibt; HLS-Segmente heben RSS kurz um 60 bis 100 MB je Client, das ist kein Alarm),
`filmhort_speicher_rss_spitze_bytes > 600e6` (eine Spitze, die einen Pi mit 1 GB eng macht), und
`filmhort_speicher_zwischenspeicher_eintraege{speicher!="titel"} > 0 and
filmhort_speicher_zwischenspeicher_leerlauf_sekunden > 600` (ein Zwischenspeicher, der nach Leerlauf nicht
leer wird; sollte nie feuern). `filmhort_speicher_ablage_bytes` nahe der Grenze ist normal, die Ablage
raeumt selbst auf.

Beispiele fuer Regeln: `up{job="cinevia"} == 0` (Server weg), `increase(filmhort_anfragegrenze_abgewiesen_total[10m]) > 0`
(ein Client feuert in einer Schleife), `filmhort_katalog_titel_nicht_verfuegbar{grund="quelle_nicht_erreichbar"} > 0`
(Platte nicht eingehaengt), `filmhort_auftraege{status="fehler"} > 0`. Beide Wege zaehlen zur Anfragegrenze
(20 je Sekunde); ein Abruf alle 15 bis 60 s ist weit darunter. Die Zaehler beginnen bei jedem Start bei 0.

### Was der Pi schreibt

Eine SD-Karte vertraegt Lesen beliebig, Schreiben nur begrenzt. Der Server schreibt deshalb auf die Karte (das
Datenverzeichnis `/var/lib/cinevia` und das Log) nur, wenn sich etwas aendert, und buendelt, was oft kaeme
(Server-Sitzung 42). Die Filme, ihre Sidecars, die Ergebnisse des Umwandlers und nach `installieren.sh` auch die
taegliche Sicherung liegen auf der Platte.

| Was | Wo | Wann | Grenze |
|---|---|---|---|
| Katalog, Wiedergabestaende, Auftraege | `katalog.sqlite` (mit `-wal`) | Einlesen nur bei Aenderungen in den Quellen (ein Lauf, der nichts findet, schreibt nichts); Wiedergabestaende gebuendelt alle 60 s je Zuschauer (`fortschrittSichernSekunden`), sofort bei "gesehen"; Auftraege, wenn sie sich aendern (ein Umwandler meldet alle 5 s, solange er rechnet) | waechst mit dem Katalog, rund 5 KB je Datei |
| Tokens, Geraete | `zugang.sqlite` | Kopplung, Widerruf, Verbinden eines Geraets; "zuletzt benutzt" hoechstens einmal je Stunde und Token | wenige zehn KB |
| Antworten von Wikidata und TMDB | `abgleich.sqlite`, `bilder/` | einmal je neuem Titel, Plakate beim ersten Abruf | rund 30 KB je Titel und ein bis zwei Bilder |
| Audit-Log | `audit.jsonl`, `audit-<Zeit>-<Zeilen>.jsonl` | eine Zeile je Ereignis (Kopplung, Token, Zuordnung, Sicherung, Einstellungen); nur angehaengt | `auditTage` (90) und `auditMegabyte` (50): der aelteste Abschnitt faellt als ganzer weg |
| Stand der Aktualisierung, Einstellungen, Absturzmarke | `aktualisierung/stand.json`, `einstellungen.json`, `laeuft` | einmal je Nacht (Nachsehen im Kanal), bei Aenderungen, beim Start | je unter 1 KB |
| Bilduntertitel aus dem Strom | `untertitel/` | beim ersten Abruf einer Spur (PGS, VobSub) | 512 MB, aelteste zuerst weg |
| Log | journald | wenige Zeilen je Stunde im Betrieb; mehr nur bei Warnungen | `journald.conf` (`SystemMaxUse`) |
| Sicherung | `/srv/cinevia/<Platte>/.cinevia-sicherung` (ohne Platte `sicherungen/` auf der Karte) | einmal taeglich, wenn `sicherung_taeglich` gesetzt ist | `sicherungBehalten` Staende (7) |

Nicht auf die Karte kommen HLS-Segmente und umgepackte Stroeme (sie entstehen im Arbeitsspeicher); ein
Zugriffsprotokoll fuehrt der Server nicht.

**Gemessen** (`scripts/schreiblast.py`, Release-Bau unter macOS, Katalog mit 123 Dateien und 40 Titeln, je Phase 11 Minuten mit einem Einlesen nach Zeitplan, ein Token fragt alle 5 s; `pruefen/berichte/schreiblast-2026-11-11.md`), in KiB je Stunde, was
der Server selbst an die Dateien uebergibt:

| | Leerlauf | Wiedergabe (ein Zuschauer, Stand alle 10 s gemeldet) | dasselbe mit `fortschrittSichernSekunden: 0` (wie bis 1f8de26) |
|---|---|---|---|
| `katalog.sqlite` (Seiten ins WAL) | 0 | 589 (147 Seiten, 49 Schreiblaeufe fuer 360 Meldungen) | 4320 (1080 Seiten, 360 Schreiblaeufe) |
| `zugang.sqlite`, Audit, Stand-Dateien, Ablage, Log | 0 | 0 | 0 |
| **Karte zusammen** | **0** | **589** (0,6 MB) | **4320** (4,2 MB) |

Ein Abend mit drei Stunden Film schreibt also knapp 2 MB statt 13 MB, ein Tag ohne Zuschauer nichts ausser dem,
was sich aendert (eine Zeile im Audit-Log je Ereignis, einmal je Nacht `stand.json`, je Stunde und benutztem Token
eine Seite in `zugang.sqlite`). Ein erster Lauf mit einer einzelnen Datei und dem Stand vor dem Einlesen ohne
Schreiben ergab im Leerlauf 96 KiB je Stunde (das Einlesen alle 10 Minuten) und 0,7 KiB Log.

Vorher (bis 1f8de26) kamen dazu: jedes Einlesen nach Zeitplan (alle 10 Minuten) schrieb jede Zeile der
Dateitabelle neu, auch ohne Aenderung, gemessen 40 KiB je Lauf bei 123 Dateien, bei 683 Dateien (der Pi im Haus)
rund 230 KiB je Lauf und 1,4 MB je Stunde; und jedes Token, das laeuft (ein verbundener Umwandler fragt staendig),
schrieb "zuletzt benutzt" einmal je Minute (am Pi mit `stat` beobachtet: `zugang.sqlite-wal` alle 60 s,
`katalog.sqlite-wal` alle 600 s). SQLite schreibt jede geaenderte Seite beim Checkpoint spaeter noch einmal in die
Datenbank; die Karte sieht also hoechstens das Doppelte der Zahlen. Den Checkpoint macht SQLite nach rund 1000
geschriebenen Seiten von selbst; dazu uebernimmt der Server das WAL der drei Datenbanken einmal je Stunde (nur, was
sich geaendert hat), damit keine `-wal`-Datei ohne Ende waechst (bis Server-Sitzung 69 tat es `zugang.sqlite-wal`:
10,7 MB nach zwei Wochen am Pi; die Datei behaelt ihre Groesse, wird aber von vorn neu beschrieben).

**Am eigenen Pi nachsehen** (Token mit `messen`): zweimal im Abstand `GET /api/v1/metrics` lesen und die Zaehler
`filmhort_schreib_bytes_total{ziel=...}` vergleichen (`katalog`, `zugang`, `abgleich`, `audit`, `stand`, `ablage`,
`log` landen auf der Karte, `sicherung` nur ohne Platte, `quelle` nie). `filmhort_schreib_prozess_bytes_total`
ist die Summe des Kernels fuer den Server ueber alle Dateisysteme, auch die Platte.
`filmhort_schreib_fortschritt_gemeldet_total` gegen `_laeufe_total` zeigt das Buendeln.

**Wer die Karte weiter schonen will:** das Log im Arbeitsspeicher halten (`Storage=volatile` in
`/etc/systemd/journald.conf`, dann ist es nach einem Neustart weg) oder begrenzen (`SystemMaxUse=50M`);
`fortschrittSichernSekunden` hoeher setzen (bis 3600; ein Stromausfall kostet dann so viel Wiedergabestand, nie ein
"gesehen"); das Datenverzeichnis auf die Platte legen (`--daten`, dann haengt der Start an der Platte).

**Umziehen innerhalb des Servers:** Abbilder und Videos duerfen innerhalb einer Quelle verschoben,
umbenannt oder in eine andere Quelle desselben Servers gelegt werden (auch auf eine andere Platte,
kopieren und am alten Ort loeschen). Das Einlesen erkennt die Datei an Groesse und Kopfsumme (SHA-256
ueber das erste und letzte MiB) und zieht Titel, Fortschritt, Merkliste und umgewandelte Fassungen mit;
die Sidecar kommt mit an den neuen Ort (liegt dort schon eine, kommt die alte nach `.verwaist/`). Log
"... umgezogen (Groesse und Kopfsumme)", Audit `datei_umgezogen`. Fuer Dateien aus der Zeit vor dem
Stand mit Kopfsumme (Server-Sitzung 21) gilt beim ersten Mal Groesse und Dateiname; die Kopfsummen
rechnet das erste Einlesen nach dem Update nach (2 MiB je Datei). Hardlinks bleiben ein Titel. Auf einen
anderen Server: Abschnitt 10, "Eine Quelle auf einen zweiten Server".

**Verschobene Abbilder (verwaiste Sidecars):** Wer Abbilder umraeumt und die Sidecar
(`<datei>.mediathek.json`) liegen laesst, sieht die Titel weiter, aber `verfuegbar: false` mit
`verfuegbar_grund: abbild_fehlt`; Fortschritt und Merkliste bleiben. Ansehen und aufraeumen:

```bash
T=mh1_...   # Token mit pflegen
curl -sk -H "Authorization: Bearer $T" https://localhost:48443/api/v1/quellen/qu-mediathek \
  | jq '.verwaiste_sidecars[] | {pfad, titel: [.titel[] | .titel], haengt: [.titel[].haengt]}'
curl -sk -X POST -H "Authorization: Bearer $T" "https://localhost:48443/api/v1/quellen/qu-mediathek/aufraeumen?probe=1" | jq .meldung
curl -sk -X POST -H "Authorization: Bearer $T" "https://localhost:48443/api/v1/quellen/qu-mediathek/aufraeumen" | jq '{meldung, bleibt}'
```

Aufraeumen verschiebt die Sidecars nach `<quelle>/.verwaist/<pfad>` (nichts wird geloescht) und nimmt die
Titel aus dem Katalog; Titel mit Fortschritt oder auf einer Merkliste bleiben samt Sidecar stehen.
Kommt ein Abbild spaeter zurueck (gleicher Pfad oder gleicher Name, gleiche Groesse), holt der Server
die Sidecar beim Einlesen von dort zurueck. `.verwaist/` kann man von Hand leeren, wenn sicher ist, dass
die Abbilder nicht wiederkommen.

**Haertung der Unit:** eigener Nutzer ohne Capabilities, `ProtectSystem=strict` (nur
`/var/lib/cinevia` und die Quellen beschreibbar), `ProtectHome=read-only`, `PrivateTmp`,
`PrivateDevices`, `NoNewPrivileges`, `MemoryDenyWriteExecute`, Systemaufrufe auf
`@system-service` ohne `@privileged`, aber mit `@chown` (nur die eigene Gruppe: Sidecars bekommen die Gruppe der
Mediendatei), Adressfamilien IPv4/IPv6/Unix/Netlink. Ports unter 1024 gehen
nur mit `AmbientCapabilities=CAP_NET_BIND_SERVICE` und `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`
im Drop-in. Liegen Filme unter `/home`, braucht es fuer die Beisatzdateien
`ReadWritePaths=` (das Drop-in setzt es) - `ProtectHome=read-only` erlaubt das Lesen ohnehin.

**Sicherung:** `/var/lib/cinevia` (`katalog.sqlite`, `zugang.sqlite` mit den Tokens, `abgleich.sqlite`, je
samt `-wal`, dazu `zertifikat.pem` und `schluessel.pem`) und `/etc/cinevia`. Mit neuem Zertifikat aendert sich die Schluessel-Kennung; gepinnte
Clients muessen dann neu koppeln. Am einfachsten im laufenden Betrieb: `cinevia-server sichern` oder die
taegliche Sicherung (`sicherung_taeglich`, Abschnitt 10). Fuer einen anderen Rechner oder andere Pfade:
`cinevia-server exportieren` (Abschnitt 10).

**TLS:** Ohne Angabe erzeugt der Server ein selbst signiertes Zertifikat; Clients pinnen den
Schluessel (`schluessel_fingerabdruck` in `GET /api/v1/server`). Mit eigenem Zertifikat
(z. B. Let's Encrypt): `"zertifikat"` und `"schluessel"` (PEM) in der Konfiguration, lesbar fuer
den Nutzer `cinevia`.

### Zwangsuntertitel (erkannte Einblendungen)

Nachts erkennt der Umwandler Bilduntertitel als Text (`*.ocr.vtt` neben dem Film). Manche Blu-ray hat als erste deutsche
oder englische Bildspur nur die Einblendungen (Schilder, fremdsprachige Stellen; ein bis sechzig Bilder im ganzen
Film). Seit Server-Sitzung 71 erkennt der Server das beim Ablegen: weniger als **4 Eintraege je zwei Minuten
Laufzeit** heisst erzwungen, die Datei heisst dann `Film (2013).de.forced.ocr.vtt`, die Spur erscheint in den Clients
als "Deutsch (erzwungen)", und in der naechsten Nacht kommt die zweite deutsche Bildspur dran (meist die volle). Im
Journal:

```
Untertitel erkannt fuer auf-812 (dat-1503) von Pi: 1210 Bytes nach /mnt/.../Film (2013).de.forced.ocr.vtt (erzwungen: 7 Eintraege in 97 min)
```

Ohne bekannte Laufzeit markiert der Server nichts. Mehr als eine weitere Spur je Sprache und Film legt er nicht an;
ist auch die zweite erzwungen, bleibt es dabei.

Dateien, die vor dieser Regel erkannt wurden, benennt ein eigener Befehl um (kein stilles Umbenennen beim Start).
Ohne `--ausfuehren` zeigt er nur die Liste und laeuft neben dem Dienst; zum Ausfuehren den Dienst kurz anhalten (nicht
zwischen 01:00 und 04:30, dann laeuft die Erkennung und die Sicherung):

```bash
sudo -u cinevia /usr/local/bin/cinevia-server untertitel nachziehen --daten /var/lib/cinevia        # Liste, --alle auch die unveraenderten
# umbenennen   auf-201  64 Eintraege in 90 min, 1.43 je 2 min  /mnt/.../Only God Forgives (2013).de.ocr.vtt -> Only God Forgives (2013).de.forced.ocr.vtt
# umzubenennen: 7, unveraendert: 312, Datei fehlt: 0, nicht lesbar: 0 (Auftraege ohne ergebnis: 319)
sudo systemctl stop cinevia-server
sudo -u cinevia /usr/local/bin/cinevia-server untertitel nachziehen --daten /var/lib/cinevia --ausfuehren
sudo systemctl start cinevia-server
```

Der Befehl nimmt nur fertige `untertitel_erkennen` ohne `ergebnis` (also die von vor der Regel), zaehlt die Eintraege
der Datei, benennt nie ueber eine vorhandene Datei um (Eigner und Rechte bleiben, es ist dieselbe Datei) und traegt
am Auftrag `ergebnis` und den neuen Namen ein; ein zweiter Lauf findet nichts mehr. Zurueck geht es mit `mv` auf den
alten Namen (bei angehaltenem Dienst); die Auftraege behalten dann `erzwungen: true`, die zweite Spur kommt trotzdem.

## 3. Aktualisieren

```bash
sudo scripts/aktualisieren.sh                      # aus dist/ bzw. dem entpackten Release
sudo scripts/aktualisieren.sh --von /tmp/neu       # anderer Ordner
sudo scripts/aktualisieren.sh --url https://.../0.3.0 --nur server --sha256 <hex aus CHANGELOG/Release>
sudo scripts/aktualisieren.sh --zurueck            # vorige Fassung wieder einsetzen
```

Je Programm: Pruefsumme (aus der `.sha256` daneben oder, sicherer bei einem Download, ausdruecklich
mit `--sha256`), Probestart mit `--version`, die laufende Fassung wird `<programm>.alt`, die neue
kommt atomar an ihren Platz, die Unit wird erneuert, der Dienst neu gestartet. Beim Server wartet das
Skript bis zu 30 s, bis `GET /api/v1/server` die neue Version meldet; sonst setzt es die alte wieder
ein und bricht ab. Der Browser-Client wird mit erneuert, wenn `web/` und `web.sha256` dabei sind.
Konfiguration, Katalog und Tokens bleiben; Schema-Aenderungen am Katalog macht der Server beim Start
selbst (neue Tabellen, einmaliges Neulesen, im Log und im CHANGELOG vermerkt).

### Aktualisieren ohne Handarbeit

Der Server sieht einmal am Tag zwischen 3 und 5 Uhr (Ortszeit) in seinem Aktualisierungskanal nach: einer
Freigabeliste unter `aktualisierungKanal` (konfiguration.json; Vorgabe `freigaben.json` an der neuesten
Veroeffentlichung auf GitHub, `https://github.com/cinevia-app/cinevia/releases/latest/download/freigaben.json`,
`""` schaltet ab). Ist dort eine neuere Fassung mit einem Archiv
fuer diesen Rechner, meldet er sie: `aktualisierung_verfuegbar` in `GET /server` und `GET /gesundheit`,
Ereignis `aktualisierung.geaendert`, im Browser unter "Server", Abschnitt "Aktualisierung", und ueber MCP
`aktualisierung_pruefen`. **Eingespielt wird nur auf Anfrage** (Recht `verwalten`): Knopf im Browser,
`POST /api/v1/aktualisierung/einspielen` oder MCP `aktualisierung_einspielen`. Sofort nachsehen statt
nachts: `POST /api/v1/aktualisierung/pruefen`.

Ablauf: Erst die Ed25519-Signatur der Freigabe gegen die zwei Schluessel, die im Binary stehen (eine
fremde Freigabe wird gar nicht geladen); dann das Archiv nach `<daten>/aktualisierung` laden (noetig:
viermal seine Groesse plus 64 MB frei, sonst `platz_knapp`), Groesse und SHA-256 pruefen; dann einspielen.
Der Stand (`GET /aktualisierung`: `zustand` laeuft/fertig/fehlgeschlagen, `schritt`, `prozent`, `grund`)
und das Audit (`aktualisierung`, `aktualisierung_fertig`, `aktualisierung_fehlgeschlagen`) zeigen, was
geschah. Wie eingespielt wird, sagt `weg`:

- `automatisch` (mit installieren.sh): Der Server selbst darf seine Programme nicht aendern
  (`ProtectSystem=strict`). Er legt Archiv und `auftrag.json` ab; `cinevia-aktualisieren.path` startet
  den Helfer `cinevia-aktualisieren.service` als root. Der kopiert beides in einen Ordner nur fuer root,
  prueft dort mit dem **installierten** Binary noch einmal Signatur, Pruefsumme und dass die Fassung neuer
  ist (`cinevia-server aktualisierung pruefen`), entpackt und ruft das `aktualisieren.sh` aus dem Archiv
  (`--von`): Tausch mit `.alt`, Units, Web-Client, Neustart, Rueckfall, wenn die neue Fassung nach 30 s
  nicht antwortet. Danach schreibt er `ergebnis.json`; der Server meldet `fertig` oder `fehlgeschlagen`.
  Log: `journalctl -u cinevia-aktualisieren`.
- `selbst` (Server laeuft ohne Systemdienst, sein Binary ist fuer ihn beschreibbar, etwa im eigenen
  Ordner): Tausch durch den Server mit Probe der neuen Fassung vorher und nachher, Server, Umwandler
  daneben und Web-Ordner; das Vorige bleibt als `.alt`. Unter systemd endet der Server danach mit Status 75
  und wird neu gestartet, sonst steht `neustart_noetig` da.
- `von_hand`: Laden und Pruefen wie oben, dann nennt `hinweis` den Befehl
  (`sudo tar -xzf <archiv> -C /tmp && sudo /tmp/cinevia-<version>-linux-<arch>/aktualisieren.sh --von ...`).

Installationen von vor dem Helfer bekommen ihn mit dem naechsten `aktualisieren.sh` von Hand.

**Niemand wird mitten im Film unterbrochen.** Laeuft beim Einspielen ein Stream, laedt und prueft der Server
schon, wartet dann aber auf dessen Ende ("wartet auf das Ende eines Streams", hoechstens 10 Minuten; 20 s
nach dem letzten Abruf gilt der Stream als beendet). Laeuft danach noch einer, spielt er nicht ein und sagt
es (`grund: stream_laeuft`); spaeter noch einmal druecken, oder im Browser "Trotz Stream einspielen"
(`{"trotz_stream": true}`). Vor jedem Neustart sagt der Server ihn allen verbundenen Clients an ("Server
startet in 30 s neu", ohne Stream 10 s; Ereignis `server.neustart_angekuendigt`). Das gilt fuer die Wege
`automatisch` und `selbst` unter systemd; wo kein Neustart folgt (`neustart_noetig`, `von_hand`), wartet er
nicht. Ein `systemctl restart cinevia-server` oder `aktualisieren.sh` von Hand kuendigt nichts an: wer das
aufruft, sieht vorher mit `curl -s https://<pi>:8443/api/v1/server` nach, ob `last.stream_laeuft` `false` ist.

**Im Log** (`journalctl -u cinevia-server | grep Aktualisierung:`): Kann der Server die Freigabeliste nicht lesen,
steht dort eine Warnung mit der Adresse und dem Grund (Netz, Zertifikat, HTTP-Status, ungueltige Liste oder
Signatur), einmal je Nacht. Eine Ausnahme (Server-Sitzung 70): hat der Server noch nie eine Freigabeliste gelesen
und antwortet der Kanal mit 404, gibt es schlicht noch keine Freigabe. Das meldet er einmal nach dem Start als
Hinweis ("Aktualisierung: noch keine Freigabe veroeffentlicht ...", Stufe `notice`) und schweigt danach, damit
`journalctl -p warning` nur zeigt, was jemand ansehen sollte. Ein 404, nachdem es schon eine Liste gab (die Liste
ist verschwunden), bleibt eine Warnung. Der Stand unter "Server", in `GET /aktualisierung` und `GET /einstellungen`
ist in beiden Faellen derselbe: `grund: kanal_nicht_erreichbar`, `detail` mit "HTTP 404".

**Kanal hinter eigenem Zertifikat** (Server-Sitzung 53): Liegt die Freigabeliste auf einem Rechner mit
selbst signiertem Zertifikat oder eigener CA (etwa einem GitLab im Haus), besteht es nicht gegen die Wurzeln
des Systems. Der Server meldet dann `grund: kanal_nicht_erreichbar` mit `detail_code: kanal_zertifikat_unbekannt`,
dem Fingerabdruck, den der Kanal zeigt, und dem naechsten Schritt. Vertrauen gibt es **nur fuer den Kanal**
(genau Rechner und Port aus `aktualisierungKanal`), nie fuer Clients, Archive auf anderen Rechnern oder den
Abgleich; die Ed25519-Signatur der Freigaben bleibt Pflicht. Drei Wege, der erste passende gilt:

1. `aktualisierungKanalFingerabdruck` in `konfiguration.json`: SPKI-SHA-256 als Base64 (44 Zeichen, dieselbe Form
   wie die Schluessel-Kennung von Cinevia). Uebersteht eine Zertifikatserneuerung mit gleichem Schluessel.
2. `aktualisierungKanalCA`: absoluter Pfad zu einer PEM-Datei mit der CA (oder dem selbst signierten Zertifikat, wenn
   es `CA:TRUE` traegt, wie von `openssl req -x509`). Volle Pruefung samt Namen; nur fuer den Kanal.
3. Im Browser: Server, Aktualisierung, "Zertifikat des Kanals" zeigt Rechner, Fingerabdruck in Vierergruppen,
   Aussteller und Ablauf; "Fingerabdruck bestaetigen" speichert genau den gezeigten Wert in
   `<daten>/aktualisierung/kanal-vertrauen.json` (der Server liest das Zertifikat dabei neu und speichert nur bei
   Gleichheit; Audit `kanal_vertrauen`). Steht 1. oder 2. in der Konfiguration, aendert der Browser nichts. Diese
   Datei steht seit Server-Sitzung 54 in der Sicherung und kommt beim Wiederherstellen zurueck (vorher: einmal neu
   bestaetigen).
   API: `GET /api/v1/aktualisierung/kanal/zertifikat`, `PUT` bzw. `DELETE /api/v1/aktualisierung/kanal/vertrauen`
   (`{"fingerabdruck": "..."}`), Recht `verwalten`.
4. **Vorgabe-Kanal** (seit Server-Sitzung 77): die Freigabeliste auf GitHub, Vertrauen ueber die Wurzeln des Systems;
   kein eingebauter Schluessel mehr. Ein eigener Kanal (etwa ein GitLab im Haus mit selbst signiertem Zertifikat) bekommt
   seinen Fingerabdruck ueber 1. oder 3. Am Kanal-Rechner ablesen:
   `openssl x509 -in <zertifikat.pem> -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.

Den Fingerabdruck **auf dem Rechner des Kanals** ablesen, nicht ueber das Netz (sonst misst man gerade den, der
sich dazwischen stellt), und mit dem im Browser vergleichen:

```bash
openssl x509 -in <zertifikat.pem> -pubkey -noout | openssl pkey -pubin -outform der \
  | openssl dgst -sha256 -binary | openssl base64
```

(Beim GitLab-Omnibus liegt das Zertifikat unter `/etc/gitlab/ssl/`.) Weitere Codes, jeweils mit naechstem Schritt in
`detail`: `kanal_zertifikat_gewechselt` (bestaetigter Schluessel, Kanal zeigt einen anderen: nur nach Rueckfrage
beim Betreiber neu bestaetigen), `kanal_ca_passt_nicht`, `kanal_ca_datei_fehlt`, `kanal_tls_fehlgeschlagen`;
beim Bestaetigen `409 kanal_fingerabdruck_passt_nicht`, `kanal_vertrauen_konfiguration`, `kanal_ohne_tls`.

**Freigabeliste** (Format 1; signiert ist je Archiv die Nachricht
`filmhort-freigabe 1\n<version>\n<plattform>\n<sha256>\n<groesse>\n`, sie bindet Fassung und Archiv):

```json
{"format": 1, "freigaben": [{"version": "0.3.1", "datum": "2026-11-20", "hinweis": "HLS stueckweise",
  "archive": [{"plattform": "linux-aarch64", "url": "https://.../cinevia-0.3.1-linux-aarch64.tar.gz",
               "sha256": "<64 hex>", "groesse": 51234567, "signatur": "<base64, 64 Bytes>"}]}]}
```

Freigeben (Owner, mit dem geheimen Schluessel, der nicht im Repo liegt; die beiden Schluessel zu den
oeffentlichen im Binary liegen derzeit unter `~/.filmhort-freigabe/` in der VM, in der die Server-Sitzungen
laufen, nicht auf dem Rechner des Owners; wohin sie dauerhaft gehoeren, entscheidet der Owner): Archive mit
`scripts/baue-linux.sh` bauen, dann

```bash
cinevia-server aktualisierung liste --schluessel ~/.filmhort-freigabe/schluessel-1 --version 0.3.1 \
  --url-basis https://<ablage>/0.3.1 --hinweis "..." --alt freigaben.json \
  dist/cinevia-0.3.1-linux-aarch64.tar.gz dist/cinevia-0.3.1-linux-x86_64.tar.gz > freigaben.neu.json
```

Archive und `freigaben.json` an die Veroeffentlichung haengen. Schluesselwechsel: eine Fassung mit dem
zweiten Schluessel an erster Stelle und einem neuen zweiten ausliefern (noch mit dem ersten signiert),
danach mit dem zweiten signieren. Ein neues Paar: `cinevia-server aktualisierung schluessel --ausgabe <datei>`
(oeffentlicher Schluessel auf stdout, fuer `Freigabeliste.schluessel`).

### Freigabe veroeffentlichen

Oeffentliche Fassungen baut `.github/workflows/release.yml` beim Tag `v<v>`: Linux-Archive, `.deb`, `install.sh`,
`SHA256SUMS` und `freigaben.json` als Anhaenge der GitHub-Veroeffentlichung, dazu die Docker-Images auf GHCR. Die Liste
`freigaben.json` signiert der Owner mit `cinevia-server aktualisierung liste --schluessel <datei> --version <v>
--url-basis https://github.com/cinevia-app/cinevia/releases/download/v<v> <archive>`; nur Schluessel aus
`Freigabeliste.schluessel` werden angenommen. Ein eigener Kanal: `aktualisierungKanal` (und bei eigenem Zertifikat
`aktualisierungKanalFingerabdruck`) in `konfiguration.json`.

## 4. Umwandler als zweiter Dienst

Auf demselben Rechner wie der Server:

```bash
sudo apt install ffmpeg curl
sudo scripts/installieren.sh --umwandler --ohne-server      # oder zusammen mit dem Server
```

Das Skript legt den Nutzer `cinevia-umwandler` an, `/usr/local/bin/cinevia-umwandler`,
`/var/lib/cinevia-umwandler` (Arbeitsordner), `/etc/cinevia/umwandler.env` (Server-Adresse und
Optionen) und `/etc/cinevia/umwandler.token` (Token mit `lesen,abspielen,umwandeln`, legt es beim
lokalen Server selbst an), dazu `cinevia-umwandler.service`. systemd reicht das Token als
Credential durch (`LoadCredential`), es steht weder in der Prozessliste noch im Arbeitsordner.

Auf einem anderen Rechner (etwa einem staerkeren x86-Rechner neben dem Pi):

```bash
# am Server: Token anlegen
sudo -u cinevia cinevia-server token anlegen --daten /var/lib/cinevia \
    --name "Umwandler nas" --rechte lesen,abspielen,umwandeln
# am Umwandler-Rechner
sudo scripts/installieren.sh --umwandler --ohne-server --server https://pi.local:8443 \
    --schluessel <schluessel_fingerabdruck aus GET /api/v1/server> [--quelle-mount /mnt/filme]
echo 'mh1_...' | sudo tee /etc/cinevia/umwandler.token >/dev/null && sudo chmod 600 /etc/cinevia/umwandler.token
sudo systemctl enable --now cinevia-umwandler
```

Mit `--quelle-mount` liest der Umwandler die Originale ueber das eigene Mount und schreibt das
Ergebnis daneben (`<Name>.eac3.mkv`); dafuer braucht der Nutzer `cinevia-umwandler` Schreibrecht im
Ordner (Gruppe), das Drop-in `mounts.conf` gibt es ihm in der Unit. Ohne laedt er das Original vom
Server und das Ergebnis wieder hoch. Die Unit laeuft mit `Nice=10`, `CPUWeight=20` und
`IOSchedulingClass=idle`, damit Wiedergabe vorgeht.

**Neustart des Pi mitten in einer Umwandlung.** Nichts von Hand: der Server haelt laufende Auftraege mit
ihrer Frist ueber seinen Neustart und traegt ein Ergebnis nach, das er vor dem Ausfall schon umbenannt,
aber nicht mehr eingetragen hatte (kein zweiter Titel, Sidecar mit der Fassung). Der Umwandler findet in
`laufend.json` im Arbeitsordner, woran er war, loescht sein halbes `<Name>.teil` neben dem Original, gibt
den Auftrag frei und holt ihn gleich wieder ab (`video_umwandeln` setzt bei den fertigen Abschnitten fort).
War das Ergebnis schon angenommen, meldet er nur noch `fertig`; doppelte Ergebnisdateien entstehen nicht.
Im Journal: "lief beim Ende des letzten Umwandlers, am Server freigegeben" bzw. "Ergebnis ... nach dem
Neustart als dat-... eingetragen" (docs/umwandler.md 7).

**Dauerbetrieb.** Die Unit hat `Restart=always` und `RestartSec=10`: beendet sich der Umwandler (Absturz,
falsches Token nach einem Widerruf), startet systemd ihn nach 10 s neu. Ein Neustart oder kurzer Ausfall
des Servers beendet ihn nicht: er rechnet weiter, meldet danach weiter und holt mit wachsender Pause
(10 s bis 5 min) neu ab (docs/umwandler.md 7). Unter 20 GB frei im Arbeitsordner oder auf dem Mount holt
er nichts ab (`platz_knapp` im Journal); anders mit `--platz-mindestens <GB>` in `OPTIONEN` von
`/etc/cinevia/umwandler.env`. Reste beendeter Auftraege im Arbeitsordner raeumt er stuendlich weg. Log:

```bash
journalctl -u cinevia-umwandler -f                          # unter systemd
cinevia-umwandler dienen ... --log /var/log/umwandler.log   # von Hand: mit Zeitstempel, gedreht ab 10 MB
```

**Fehlgeschlagene Auftraege** ansehen und neu anlegen (Token mit `pflegen`):

```bash
S=https://pi.local:8443/api/v1; T="Authorization: Bearer mh1_..."
curl -s -H "$T" "$S/auftraege?status=fehler" | jq -r '.eintraege[] | "\(.id) \(.meldung_code // "-") \(.meldung)"'
curl -s -X POST -H "$T" "$S/auftraege/auf-123/wiederholen" | jq '.id, .status'
```

`wiederholen` legt die gleiche Anlage (Art, Datei, Ziel, Parameter) als neuen Auftrag an; der alte
bleibt mit seiner Meldung stehen. Nur nach `fehler` oder `abgebrochen`, sonst `409
auftrag_nicht_wiederholbar`; ist der gleiche Auftrag schon offen, kommt er mit `200` zurueck. Im Audit
steht `auftrag_wiederholt`.

**Alle DVDs auf einmal einreihen** (docs/server.md, Auftrag `video_umwandeln`). Mit einem Token mit
`pflegen` erst zaehlen, dann einreihen; ein zweiter Aufruf nimmt, was `uebrig` bleibt:

```bash
S=https://pi.local:8443/api/v1; T="Authorization: Bearer mh1_..."
curl -s -X POST -H "$T" "$S/auftraege/einreihen?probe=1" -d '{"grenze": 250}' | jq '.meldung, .nachtfenster'
curl -s -X POST -H "$T" -H 'content-type: application/json' "$S/auftraege/einreihen" -d '{"grenze": 250}' | jq .meldung
```

Filme kommen zuerst (angefangene, dann neuere), danach Serien Staffel fuer Staffel. Mit
`umwandlungNachtfenster` in `konfiguration.json` rechnet der Umwandler nur nachts; die Auftraege warten
bis dahin. Ohne Neustart und aus der App geht das ueber die API (Recht `verwalten`, docs/server.md):

```bash
V="Authorization: Bearer mh1_...verwalten..."
curl -s -X PATCH -H "$V" -H 'content-type: application/json' "$S/einstellungen" \
     -d '{"umwandlung_nachtfenster": "23:00-06:30", "umwandlung_gleichzeitig": 1, "umwandlung_je_tag": 4}' | jq .
curl -s -H "$T" "$S/auftraege/uebersicht" | jq '.meldung, .naechster_start, .fertig_etwa, .platz_geschaetzt'
```

Die Werte landen in `einstellungen.json` im Datenverzeichnis und gehen `konfiguration.json` vor (die ist
beim Systemdienst unter `/etc` nur lesbar); `{"zuruecksetzen": true}` gilt wieder die Datei. Die
Uebersicht nennt, wie viele warten, wann der naechste beginnt, die gemessene Geschwindigkeit (am Pi
rund 2,4-fache Echtzeit, Median der fertigen), das voraussichtliche Ende mit Nachtfenster und den geschaetzten Platz. Ein einzelner Auftrag laesst sich mit `DELETE /auftraege/{id}` abbrechen. Aus einem
Sprachmodell: MCP-Werkzeug `dvds_einreihen` (mit `probe: true` erst zaehlen).

**Vorschaubilder** fuer DVD-Titel ohne Poster (Folgen-DVDs, Raritaeten): `{"vorschaubilder": true}` beim
Einreihen legt zusaetzlich je Titel einen Auftrag `vorschaubild` an (ohne Nachtfenster, unter einer
Sekunde je Bild; schwarze Balken schneidet der Umwandler weg, bei Schwarzbild nimmt er eine spaetere
Stelle, docs/umwandler.md 10). **Abschnitte parallel:** der Umwandler rechnet die Abschnitte eines
`video_umwandeln` zu zweit, wenn der Rechner 4 Kerne hat (Standard: halbe Kernzahl); `--parallel 1` in
`OPTIONEN` von `/etc/cinevia/umwandler.env` spart Speicher (am Mac 770 MB statt 1,07 GB je Auftrag).
`video_umwandeln` braucht ffmpeg mit libx264 (Debian und Raspberry Pi OS: das Paket `ffmpeg`).

## 5. Docker

Drei Dockerfiles, alle mit Daten im Volume `/daten` und Nutzer ohne root:

| Datei | baut aus | Kontext | Laufzeit |
|---|---|---|---|
| `Dockerfile` | den Quellen im Swift-Image (`swift:6.4.2-noble`), Ziele `server` und `umwandler` | der Klon des Repos | Ubuntu 24.04 mit libsqlite3 (Server), dazu ffmpeg und curl (Umwandler) |
| `Dockerfile.dist` | den statischen Binaries in `dist/`, mehrere Architekturen mit `buildx` | der Klon **mit gebautem `dist/`** | `distroless/static` (CA-Zertifikate, keine Shell) |
| `Dockerfile.archiv` | einem Release-Archiv `cinevia-<version>-linux-<arch>.tar.gz` (Build-Argument) | der Ordner mit dem Archiv | wie `Dockerfile.dist` |

**`dist/` liegt nicht im Git.** Ein frischer Klon hat es nicht, `docker build -f Dockerfile.dist .`
bricht dann mit `/dist: not found` ab. Vorher `scripts/baue-linux.sh` laufen lassen (macOS mit
swift.org-Toolchain und Static Linux SDK). Ohne das: `Dockerfile.archiv` mit dem Archiv aus der CI
(Artefakt des Jobs `linux-dist`) oder einem Release:

```bash
# eine Architektur, Archiv im aktuellen Ordner
docker build -f ~/filmhort/Dockerfile.archiv --build-arg ARCHIV=cinevia-0.3.0-linux-aarch64.tar.gz \
    -t cinevia-server:0.3.0 .
# beide Architekturen: Ordner mit beiden Archiven, Name aus VERSION und Plattform
docker buildx build -f Dockerfile.archiv --build-arg VERSION=0.3.0 \
    --platform linux/arm64,linux/amd64 -t cinevia-server:0.3.0 dist/
```

`Dockerfile.archiv` prueft die Pruefsummen im Archiv (Server und `web/`) und bricht mit einer klaren
Meldung ab, wenn das Archiv fehlt oder zur falschen Architektur gehoert. Das Archiv selbst vorher gegen
`SHA256SUMS` oder die Pruefsumme aus dem Release pruefen (`shasum -a 256 -c SHA256SUMS`).

```bash
docker build -t cinevia-server .
docker run -d --name cinevia -p 8443:8443 -v filmhort-daten:/daten -v /srv/filme:/filme:ro \
    cinevia-server starten --daten /daten --quelle /filme --ohne-bonjour
docker logs -f cinevia                                     # Fingerabdruck, Pairing-Code
docker exec cinevia cinevia-server token anlegen --daten /daten --name ich --rechte lesen,abspielen,pflegen,verwalten
```

Mit Compose (Server und Umwandler, `docker-compose.yml`):

```bash
FILME=/srv/filme docker compose up -d server
docker compose exec server cinevia-server token anlegen --daten /daten \
    --name Umwandler --rechte lesen,abspielen,umwandeln | sed -n 2p > umwandler.token
UMWANDLER_SCHLUESSEL=<schluessel_fingerabdruck> FILME=/srv/filme docker compose --profile umwandler up -d
```

Hinweise:

- **Healthcheck:** Die Images pruefen alle 30 s mit `cinevia-server gesundheit` (kein curl im Image
  noetig). Das setzt Port 8443 mit TLS voraus; wer im Container `--port` oder `--ohne-tls` setzt, passt
  den Healthcheck an (`docker run --health-cmd '/opt/filmhort/cinevia-server gesundheit --ohne-tls'`
  bzw. `healthcheck.test` in `docker-compose.yml`). `docker ps` zeigt dann `healthy`.
- **Bonjour** braucht Multicast; mit Port-Weiterleitung kommt es nicht aus dem Container. Entweder
  `network_mode: host` (nur Linux) oder `--ohne-bonjour` und die Clients mit Adresse verbinden.
- **Konfiguration:** `konfiguration.json` im Volume (`/daten/konfiguration.json`) oder als
  Bind-Mount mit `--konfiguration`. Pfade darin sind Pfade im Container (`/filme`).
- **Beisatzdateien:** Mit `:ro` kann der Server keine `<datei>.mediathek.json` schreiben; dann
  `"sidecars": false` setzen (der Katalog funktioniert ohne) oder ohne `:ro` einhaengen.
- **inotify** geht ueber Bind-Mounts nur fuer Aenderungen auf dem Host selbst, nicht fuer
  Netzlaufwerke; der Zeitplan (`einlesenAlleSekunden`) greift immer.
- **Aktualisieren:** neues Image bauen oder ziehen, `docker compose up -d`; das Volume bleibt.
- Geprueft am 09.11.2026 nur ohne Docker (auf dem Bau-Mac fehlt Docker): Inhalt, Pfade und
  YAML-Aufbau, die Schritte von `Dockerfile.archiv` als Shell-Lauf gegen das echte Archiv;
  `docker build` und ein Lauf stehen aus (`docs/offen.md` 54, 55).

## 6. Von Hand

```bash
./cinevia-server-linux-aarch64 starten --quelle /mnt/filme --daten ~/filmhort-daten
```

Ohne `--daten` nimmt der Server `/var/lib/cinevia`, wenn beschreibbar, sonst `~/.cinevia`. Ein
Programm fuer den Vordergrund; `Strg-C` beendet es sauber. Alle Optionen: `cinevia-server --help`.

### Umzug eines Handstarts auf die Dienste

Lief der Server bisher von Hand (`starten --daten ORDNER`, etwa zum Ausprobieren unter `/tmp`), zieht
`installieren.sh --daten-von ORDNER` seinen Stand in den Dienst um, ohne Handskript (seit Server-Sitzung 61):

```bash
# 1. alten Server und alten Umwandler beenden (Strg-C oder kill; die Datei ORDNER/laeuft verschwindet)
# 2. im entpackten Archiv, Quellen und Port genau wie beim Handstart:
sudo ./installieren.sh --quelle /mnt/raid/filme --quelle /mnt/raid/archiv --port 48443 --ohne-platten \
    --daten-von /tmp/filmhort-daten --umwandler-token-von /tmp/umwandler-token.txt \
    --quelle-mount /mnt/raid/filme --sicherung-nach /mnt/raid/filmhort-sicherung --staende 14
```

Was mitkommt (nach `/var/lib/cinevia`, Eigner `cinevia`): `katalog.sqlite`, `zugang.sqlite`, `abgleich.sqlite` (je
mit `-wal`), `einstellungen.json` (Einstellungen aus dem Browser), `quellen.json`, `tls/` (Zertifikat und Schluessel),
`aktualisierung/kanal-vertrauen.json`, `bilder/`, `untertitel/` (erkannte Untertitel) und `audit.jsonl`. Damit bleiben
**Titel-Kennungen, Zuordnungen, Fortschritt, Tokens und Kopplungen** erhalten, und weil der Schluessel des Zertifikats
derselbe ist, erkennen gekoppelte Geraete und der Umwandler den Server wieder (gleiche Schluessel-Kennung), solange
Rechnername und Port gleich bleiben.

Was zurueckbleibt: `laeuft`, `server.sperre`, `web/` (der Web-Client kommt aus dem Archiv), `sicherungen/` und die
`konfiguration.json` des Handstarts. Sie liegt zum Nachlesen als `/etc/cinevia/konfiguration.handstart.json`; es gilt
die neue `/etc/cinevia/konfiguration.json` aus `--quelle`, `--port`, `--sicherung-nach` und `--staende`. Eigene Werte
(etwa `abgleich`, `untertitelAutomatisch`) von dort von Hand uebernehmen, nicht `webOrdner` und keine Pfade unter dem alten
Ordner.

Regeln des Skripts:

- **Der alte Server muss beendet sein.** Nennt `ORDNER/laeuft` einen laufenden Prozess, bricht das Skript ab, bevor es
  etwas anlegt. Liegt die Marke nach einem Absturz noch da, warnt es und nimmt den Stand, wie er liegt.
- **Nur in ein leeres Datenverzeichnis.** Liegt unter `/var/lib/cinevia` schon ein Katalog, bricht es ab und aendert
  nichts; ein zweiter Lauf ueberschreibt also nie den Stand des Dienstes.
- **Der alte Ordner bleibt unveraendert.** Nach der Pruefung (Titel, Kopplungen, Fortschritt im Browser oder in der App)
  kann er weg; bis dahin ist er der Rueckweg (Dienst stoppen, alten Server wieder von Hand starten).
- **Quellen unter demselben Pfad.** Der Katalog kennt seine Dateien unter dem Pfad der Quelle. Kommt eine `--quelle`
  im uebernommenen Katalog nicht vor, warnt das Skript: unter einem anderen Pfad entstuenden die Titel neu.
- `--umwandler-token-von DATEI` legt die letzte Zeile der Datei als `/etc/cinevia/umwandler.token` ab (Modus 600; das
  Token erscheint nie in der Ausgabe). Ohne die Option legt das Skript beim Start ein neues Token an; das alte bleibt
  dann als unbenutzter Zugang stehen (`cinevia-server token liste`, `token widerrufen`).
- `--probe` zeigt jeden Schritt, `--wurzel DIR` macht den Umzug unter einem Probeordner.

Nach dem Start: `journalctl -u cinevia-server -n 30` zeigt "Katalog: n Dateien (0 neu, ...)" mit der Zahl des
Handstarts; steht dort "n neu" in voller Hoehe, stimmt ein Quellpfad nicht. `scripts/pruefe-betrieb.sh` prueft den Weg
ohne root: Dateien, Rechte, zweiter Lauf, laufender alter Server, und mit dem echten Server, dass ein Token des
Handstarts am umgezogenen Server gilt und die Schluessel-Kennung dieselbe ist.

**Was ein Handstart nicht zeigt** (Lauf 59 am Pi, Server-Sitzung 65): der Handstart lief als der Benutzer, dem die
Filme gehoeren; der Dienst laeuft als `cinevia`. Drei Dinge danach pruefen:

1. **Leserecht** (Abschnitt "Rechte der Quellen" unten): Dateien mit `0600` liest der Dienst nicht. Das Journal nennt
   sie nach dem ersten vollen Einlesen ("Quelle archiv: 143 Dateien fuer den Server nicht lesbar"), `GET /quellen`
   zaehlt sie (`nicht_lesbar`), der Browser zeigt sie unter Quellen.
2. **Schreibrecht fuer Sidecars**: "Sidecar neben … nicht geschrieben: Permission denied" heisst, der Dienst darf in
   den Ordnern der Quelle nichts anlegen. Nach der Abhilfe holt der Server die gescheiterten beim naechsten vollen
   Einlesen nach (seit Server-Sitzung 65; "Sidecars nachgeholt: …").
3. **Sicherung**: `sicherungTaeglich` steht nur in einer neu angelegten `konfiguration.json`. Wurde die Datei von Hand
   geschrieben, `"sicherungTaeglich": "03:30"` ergaenzen; `GET /einstellungen` zeigt `sicherung_taeglich`.

### Rechte der Quellen

Der Dienst laeuft als `cinevia` (Umwandler: `cinevia-umwandler`). Er braucht **Lesen** auf jeder Datei und **Lesen,
Schreiben und Betreten** in den Ordnern (Sidecars, erkannte Untertitel, Ergebnisse des Umwandlers). Gehoeren die Filme
einem anderen Benutzer, am einfachsten ueber dessen Gruppe:

```bash
sudo usermod -aG medien cinevia && sudo usermod -aG medien cinevia-umwandler   # Gruppe der Filme
sudo find /mnt/raid/filme -type d ! -perm -g+rwx -exec chmod g+rwx {} +                # Ordner: Gruppe darf schreiben
sudo find /mnt/raid/filme -type f -perm -u+r ! -perm -g+r -exec chmod g+r {} +         # Dateien: Gruppe darf lesen
sudo systemctl restart cinevia-server cinevia-umwandler                             # Gruppen gelten erst nach dem Neustart
sudo -u cinevia find -L /mnt/raid/filme -type f ! -readable | wc -l                   # soll 0 sein
```

**Ordner brauchen r und x fuer den Dienst** (Lesen und Betreten), sonst sieht er weder die Dateien darin noch kann
er den Ordner beobachten. Ein Ordner mit `drwx------` eines anderen Nutzers (am Pi 25.11.2026: Platzhalter, die das
Archivieren mit `0700` anlegt und erst nach dem Befuellen freigibt) steht im Journal als

```
Beobachter: 16 Ordner nicht beobachtbar (Permission denied), nur nach Zeitplan: /mnt/raid2/film-sicherung/archiv/the-game, ... (Ordner brauchen r und x fuer den Dienst, docs/betrieb.md "Rechte der Quellen")
```

und als `nicht_lesbar_ordner` an der Quelle in `GET /quellen` (seit Server-Sitzung 71; vorher nur die Zahl, ohne Pfade,
und bei jeder Aenderung eine Warnung). Die Pfade nennt das Log einmal je Start (die ersten fuenf), danach neue mit
einer Warnung; werden es weniger, steht nur ein Hinweis "noch n Ordner nicht beobachtbar (m wieder lesbar)" da.
Solange ein Ordner nicht lesbar ist, kommt sein Inhalt nur mit dem Einlesen nach Zeitplan. Pruefen:

```bash
sudo -u cinevia find -L /mnt/raid/filme -type d ! -readable                           # soll leer sein (oder nur, was gerade entsteht)
sudo find /mnt/raid/filme -type d ! -perm -g+rx -exec chmod g+rx {} +                  # wenn die Gruppe passt (siehe oben)
```

Werkzeuge, die neue Abbilder mit `0600` anlegen (makemkv und andere), mit `umask 027` oder `022` starten, sonst fehlt
das Leserecht bei jeder neuen Datei. Der Server prueft das Leserecht nach jedem vollen Einlesen (nur `access`, er liest
dafuer nichts) und meldet den Wechsel im Journal; Stream und HLS einer solchen Datei antworten `500 datei_nicht_lesbar`.

Sidecars (`*.mediathek.json`) und erkannte Untertitel (`*.ocr.vtt`) bekommen seit Server-Sitzung 66 die Gruppe und die
Leserechte der Mediendatei daneben (der Dienst laeuft mit `UMask=0027`; vorher entstanden sie als
`cinevia:cinevia 0640`, die der Eigner der Filme und seine Sicherung nicht lesen konnten). Aeltere so angelegte
Dateien bleiben, bis der Server sie neu schreibt, oder: `sudo find /mnt/raid/filme -name '*.mediathek.json' -user
cinevia ! -perm -o+r -exec chmod o+r {} +` (die Gruppe bleibt dann `cinevia`; die der Mediendatei bekommen sie beim
naechsten Schreiben). Die Gruppe setzt der Dienst mit `fchown`; die Unit erlaubt dafuer `SystemCallFilter=@chown`
nach `~@privileged` (bis Server-Sitzung 68 fehlte die Zeile: die Leserechte stimmten, die Gruppe blieb `cinevia`, Lauf
62). Pruefen, ob der Eigner der Filme alles lesen kann (am Pi `medien`, Lauf 61 und 62: 0):

```bash
sudo -u medien find /mnt/raid/filme -xdev \( -name '*.mediathek.json' -o -name '*.ocr.vtt' \) ! -readable | wc -l
```

### Kennungen der Dienstnutzer

`installieren.sh` legt `cinevia` und `cinevia-umwandler` mit einer Kennung (UID und GID gleich) an, die weder in
`/etc/passwd` und `/etc/group` steht noch von einem laufenden Prozess oder einer Datei unter `/srv`, `/mnt`, `/opt` und
den Docker-Volumes benutzt wird. Grund (Lauf 60 am Pi): Container ohne eigenen Nutzer-Namensraum (GitLab in Docker)
laufen mit Kennungen, die `/etc/passwd` des Rechners nicht kennt, und `useradd --system` vergab genau diese (redis 997,
postgres 996). Dann gehoeren die Daten des Containers auf dem Host dem Dienst: der Umwandler konnte GitLabs Datenbank
lesen, der Server die Daten von redis schreiben (`/mnt` ist fuer ihn beschreibbar), und beide koennen die Prozesse des
anderen beenden. Gibt es den Nutzer schon, warnt `installieren.sh`, wenn fremde Prozesse unter seiner Kennung laufen.
Pruefen:

```bash
for n in cinevia cinevia-umwandler; do echo "$n $(id -u $n):"; ps -e -o uid=,pid=,cgroup=,comm= | awk -v u=$(id -u $n) '$1 == u && $3 !~ /filmhort/'; done
```

Steht dort etwas, die Kennungen von Hand umstellen. So lief es am Pi (16.11.2026, Lauf 61: danach keine Datei mit
den alten Zahlen, GitLab unberuehrt, Pruefung A und C ohne Abweichung). **Nur die eigenen Ordner umschreiben**, nie die
Daten des Containers (am Pi `/mnt/raid/gitlab-new`), die gehoeren weiter der alten Zahl.

1. **Alte Zahlen notieren**, UID und Gruppe koennen verschieden sein (am Pi `cinevia` 997 mit Gruppe 985,
   `cinevia-umwandler` 996 mit Gruppe 984):

   ```bash
   id cinevia; id cinevia-umwandler
   ```

2. **Neue Zahlen frei pruefen** (Beispiel 983 und 982): kein Nutzer, keine Gruppe, kein Prozess, keine Datei:

   ```bash
   getent passwd 983 982; getent group 983 982                      # soll leer sein
   ps -e -o uid=,gid= | awk '$1 == 983 || $1 == 982 || $2 == 983 || $2 == 982'   # soll leer sein
   sudo find /srv /mnt /opt -xdev -maxdepth 4 \( -uid 983 -o -uid 982 -o -gid 983 -o -gid 982 \) | head   # soll leer sein
   ```

3. **Umstellen**, mit gestoppten Diensten (die alten Zahlen aus Schritt 1 in den `find`-Zeilen einsetzen):

   ```bash
   sudo systemctl stop cinevia-server cinevia-umwandler
   sudo groupmod -g 983 cinevia && sudo usermod -u 983 -g 983 cinevia
   sudo groupmod -g 982 cinevia-umwandler && sudo usermod -u 982 -g 982 cinevia-umwandler
   sudo chown -R cinevia:cinevia /var/lib/cinevia
   sudo chown -R cinevia-umwandler:cinevia-umwandler /var/lib/cinevia-umwandler
   sudo chgrp cinevia /etc/cinevia /etc/cinevia/konfiguration.json
   # Sidecars, .verwaist/, erkannte Untertitel, Sicherungen in den Quellen (am Pi: beide film-sicherung-Baeume)
   sudo find /mnt/raid/filme -xdev \( -uid 997 -o -gid 985 \) -exec chown -h cinevia:cinevia {} +
   sudo find /mnt/raid/filme -xdev \( -uid 996 -o -gid 984 \) -exec chown -h cinevia-umwandler:cinevia-umwandler {} +
   sudo systemctl start cinevia-server cinevia-umwandler
   ```

   `usermod` behaelt die Zusatzgruppen (am Pi `medien`, fuer das Leserecht auf die Filme). Eine Sicherung im
   Sicherungsordner gehoert nach dem `find` ebenfalls der neuen Zahl.

4. **Nachpruefen:**

   ```bash
   id cinevia; id cinevia-umwandler                               # neue Zahlen, Gruppe medien noch da
   ps -e -o uid=,comm= | awk '$1 == 997 || $1 == 996 || $1 == 983 || $1 == 982'   # alte Zahlen nur noch der Container
   sudo find /var/lib/cinevia /var/lib/cinevia-umwandler /etc/cinevia /mnt/raid/filme -xdev \
       \( -uid 997 -o -uid 996 -o -gid 985 -o -gid 984 \) | wc -l    # soll 0 sein
   journalctl -u cinevia-server -n 30                              # keine "Fehler 13"/"Permission denied"
   ```

   Die Zeilen "Failed to set thread priority … errno=13" kommen aus der Laufzeit (`Nice=10`) und gehoeren nicht dazu.

`installieren.sh --probe` zeigt vor einer Neuinstallation, welche Zahlen es nehmen wuerde (`groupadd --system --gid …`);
`scripts/pruefe-betrieb.sh` prueft die Wahl an einer nachgestellten Lage wie am Pi (Ergebnis 983/982).

## 7. Deinstallieren

```bash
sudo scripts/installieren.sh --deinstallieren                  # Programme und Units weg
sudo scripts/installieren.sh --deinstallieren --daten-loeschen # dazu /etc/cinevia, /var/lib/cinevia*, Nutzer
```

Ohne `--daten-loeschen` bleiben Konfiguration, Katalog, Tokens und Zertifikat fuer eine spaetere
Neuinstallation (die Clients bleiben gekoppelt). Die Filme und die Beisatzdateien daneben fasst die
Deinstallation nie an.

## 8. Pruefen ohne Linux-Rechner

`scripts/pruefe-betrieb.sh` laeuft auf macOS und in der CI: shellcheck, Probelauf, Installation
unter einer Wurzel mit Modus- und Inhaltspruefung, zweiter Lauf behaelt die Konfiguration, Start des
Servers mit der erzeugten `konfiguration.json`, Aktualisieren mit falscher Pruefsumme (abgelehnt),
Zurueck, Deinstallation mit und ohne Daten, Umzug eines Handstarts (`--daten-von`, Abschnitt 6). Unter Linux mit systemd zusaetzlich
`systemd-analyze verify`.

## 9. CI

Die Pruefungen laufen in GitHub Actions (`.github/workflows/ci.yml`): Bau und Tests unter Linux und macOS, Web-Client,
Protokoll-Abgleich. Die Release-Archive baut `.github/workflows/release.yml` mit der swift.org-Toolchain und dem Static
Linux SDK (`scripts/baue-linux.sh`).

## 10. Sicherung und Umzug (exportieren, importieren)

Zwei Wege, die sich ergaenzen (dazu: den Ordner bei gestopptem Dienst von Hand kopieren):

| Weg | sichert | taugt fuer |
|---|---|---|
| `cinevia-server sichern` oder taeglich (unten) | alles, auch Technik, Metadaten, Zertifikat, dazu ein Export | gleicher Rechner, gleiche Pfade; Versehen rueckgaengig machen |
| `cinevia-server exportieren` | was ein neues Einlesen nicht wiederherstellt | anderer Rechner, andere Pfade, neue Version |

Der Export ist eine JSON-Datei mit allem, was Menschen am Katalog getan haben:

- **Zuordnungen und Bestaetigungen**: die Identitaet jedes Titels (TMDB/Wikidata, Titel, Jahr, Serie, Status, Sperre, Belege);
- **getrennte Paare** ("verschiedene Filme");
- **Fortschritt** (Weiterschauen, gesehen);
- **Versatz** (Ton und Untertitel je Fassung);
- **Pruefberichte**;
- **Fassungen aus dem Umwandler** (umgewandelt, geglaettet, Ton) mit ihrem Original: ein frisches
  Einlesen machte aus einer Datei in `.umwandlungen/` sonst einen eigenen Titel ohne Bezug;
- **Auftraege** mit Stand und Ergebnis; ein laufender kommt als wartend zurueck und wird neu vergeben;
- **optional** Geraete und Tokens (nur als SHA-256, die Geheimnisse kennt der Server nicht) samt Server-ID.

Technik, Kapitel, Metadaten und Bilder stehen nicht darin. Sie entstehen beim Einlesen und im Abgleich neu.

Jeder Titel wird ueber die Dateien seiner Originalfassungen wiedererkannt:

- zuerst Pfad relativ zur Quelle und Playlist;
- sonst Dateiname, Groesse und Playlist, falls ein Ordner umbenannt wurde.

Die Datei ist eingerueckt und sortiert. Zwei Sicherungen lassen sich mit `diff` vergleichen.

Die Fassungen aus dem Umwandler stehen je Titel unter `ableitungen`, nicht oben in der Datei. `exportieren`,
das Log ("Export: ...") und das Audit nennen ihre Zahl ("512 Titel, 2 Fassungen aus dem Umwandler, 4
Auftraege"). Nachsehen mit jq:

```bash
jq '[.titel[] | .ableitungen // [] | .[]] | length' sicherung.json          # Zahl der Fassungen
jq -c '.titel[] | select(.ableitungen) | {nr, ableitungen: [.ableitungen[].ort.pfad]}' sicherung.json
```

Die Sicherung ueber die Kommandozeile laeuft neben dem Server, aber nur mit derselben Fassung wie
der laufende Dienst. Eine neuere Fassung wuerde den Katalog beim Oeffnen auf ihren Stand umstellen;
dann besser ueber die API sichern.

```bash
# Sicherung (laeuft neben dem Server, liest nur)
sudo -u cinevia cinevia-server exportieren --daten /var/lib/cinevia --datei /var/lib/cinevia/export.json
# mit Geraeten und Tokens: die Datei dann wie ein Passwort behandeln (sie wird mit 0600 angelegt)
sudo -u cinevia cinevia-server exportieren --daten /var/lib/cinevia --mit-tokens --datei - > sicherung.json
# oder ueber die API (Recht verwalten), z. B. aus einem Cron-Job auf einem anderen Rechner
curl -fsS -H "Authorization: Bearer $TOKEN" "https://cinevia.local:8443/api/v1/export?tokens=true" -o sicherung.json
```

**Umzug auf einen neuen Rechner:**

1. Am alten Rechner: `exportieren --mit-tokens` wie oben.
2. Am neuen Rechner: installieren (Abschnitt 1) und die Quellen in `konfiguration.json` eintragen. Die Pfade duerfen anders sein.
3. Den Dienst noch nicht starten, oder wieder anhalten: `sudo systemctl stop cinevia-server`.
4. Erst einen Probelauf, dann einspielen:

   ```bash
   sudo -u cinevia cinevia-server importieren --daten /var/lib/cinevia \
       --konfiguration /etc/cinevia/konfiguration.json --datei sicherung.json --mit-tokens --probe
   sudo -u cinevia cinevia-server importieren --daten /var/lib/cinevia \
       --konfiguration /etc/cinevia/konfiguration.json --datei sicherung.json --mit-tokens
   sudo systemctl start cinevia-server
   ```

`importieren` liest zuerst die Quellen ein, wie beim Start. Danach uebernimmt es die Eintraege und meldet:

- wie viele Titel es wiedererkannt hat (davon ueber Dateiname und Groesse);
- welche Titel es nicht gefunden hat (Datei fehlt oder ist geaendert);
- wie viele Identitaeten, Fortschritte, Versaetze, Pruefberichte und Paare es uebernommen hat.

`--probe` liest ebenfalls ein, schreibt vom Export aber nichts.

Liegen die Dateien eines alten Titels jetzt in mehreren Titeln, werden sie wie "gleiche Filme" zusammengelegt (nur Filme).

Ein zweiter Import derselben Datei aendert nichts mehr.

Tokens und Geraete kommen nur in einen Server ohne Tokens. Sie behalten ihre Nummern, und die Server-ID zieht mit. Die Clients melden sich danach ohne neue Kopplung an.

Das Zertifikat ist neu, solange `zertifikat.pem` und `schluessel.pem` nicht mit umziehen. Mit neuem Zertifikat muessen gepinnte Clients neu koppeln. Wer das vermeiden will, kopiert die beiden Dateien mit (Rechte 0600, Eigentuemer `cinevia`).

Ohne `--mit-tokens` werden Fortschritt und Versatz ohne Geraetebezug uebernommen.

Einspielen geht nur ueber die Kommandozeile bei gestopptem Dienst; einen Import-Endpunkt gibt es mit Absicht nicht (ein Import legt Titel zusammen, laufende Clients kaemen durcheinander).

### Datenverzeichnis sichern und wiederherstellen (sichern, wiederherstellen)

`sichern` legt im Zielordner je Lauf einen Stand `sicherung-<UTC-Zeit>/` an. Es laeuft neben dem Server:

- `katalog.sqlite`, `zugang.sqlite`, `abgleich.sqlite` mit `VACUUM INTO`, also in einer Lesetransaktion
  konsistent, auch wenn der Server gerade schreibt; ohne `-wal`/`-shm`, verdichtet;
- `einstellungen.json` (Werte aus `PATCH /einstellungen`), `quellen.json` (Quellen aus `POST /quellen`, also der
  Einrichtung im Browser; bis Server-Sitzung 38 fehlte sie), `konfiguration.json` (`--konfiguration`, wenn
  sie nicht im Datenverzeichnis liegt, unter systemd `/etc/cinevia/konfiguration.json`) und `tls/`
  (Zertifikat und Schluessel: mit ihnen bleibt die Schluessel-Kennung gleich, gekoppelte Geraete
  brauchen keine neue Kopplung; deshalb den Ordner wie einen Schluessel behandeln), dazu
  `aktualisierung/kanal-vertrauen.json`, wenn im Browser ein Kanal-Fingerabdruck bestaetigt wurde (seit Server-Sitzung
  54; sonst nichts aus `aktualisierung/`);
- `export.json`: Katalogexport Version 4 ohne Tokens als Beilage, lesbar und auf jeden Server importierbar;
- `stand.json`: Zeit, Version, Schema, Zahl der Titel und je Datei Groesse und SHA-256.

Tokens stehen nirgends im Klartext: `zugang.sqlite` kennt nur ihren SHA-256 (der Test prueft, dass das
Geheimnis in keiner Datei der Sicherung vorkommt). Nicht dabei sind `audit.jsonl` (Protokoll) und `bilder/`
(Zwischenspeicher der Poster, laedt neu). Der Stand entsteht als `sicherung-....teil` und bekommt seinen
Namen erst, wenn alles geschrieben ist; alle Dateien mit 0600, Ordner mit 0700.

```bash
# einmal, neben dem laufenden Dienst; --behalten 7 loescht aeltere Staende
sudo -u cinevia cinevia-server sichern --daten /var/lib/cinevia --konfiguration /etc/cinevia/konfiguration.json \
    --nach /var/lib/cinevia/sicherungen --behalten 7
# zurueckspielen: Dienst anhalten, erst pruefen, dann einspielen
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server wiederherstellen --daten /var/lib/cinevia --von /var/lib/cinevia/sicherungen --ohne-konfiguration --probe
sudo -u cinevia cinevia-server wiederherstellen --daten /var/lib/cinevia --von /var/lib/cinevia/sicherungen --ohne-konfiguration
sudo systemctl start cinevia-server
```

`wiederherstellen --von` (gleichbedeutend `--sicherung`) nimmt einen Stand oder den Ordner mit den Staenden (dann
den neuesten). Es prueft zuerst jede Pruefsumme; stimmt eine nicht, spielt es nichts zurueck. Einen Stand einer
neueren Fassung (hoeheres Schema) weist es ab; aeltere hebt der Server beim Start an. Fehlt das Datenverzeichnis
(neue Karte), legt es dieses an. Danach steht in `<daten>/wiederhergestellt.json`, aus welchem Stand es kam; der
Server nennt das beim Start im Log und in `GET /einstellungen` als `sicherung_wiederhergestellt` (`stand`, `am`,
`version`), der Web-Client unter "Einstellungen". `installieren.sh --wiederherstellen` ruft es vor dem ersten Start
auf (Kapitel "Wenn der Pi kaputt ist"). Die bisherigen Dateien (samt `-wal`
und `-shm`) wandern nach `<daten>/vor-wiederherstellen-<zeit>/`, geloescht wird nichts. Solange ein Server
mit diesem Datenverzeichnis laeuft, verweigert es (Sperre `server.sperre`, die der Server beim Start nimmt;
ein zweiter Server auf demselben Datenverzeichnis startet deshalb auch nicht mehr). `--ohne-konfiguration`
laesst `konfiguration.json` stehen; unter systemd ist das der Normalfall, weil die Konfiguration in
`/etc/cinevia` liegt und der Stand sie nur zum Nachlesen enthaelt.

Wie bei `exportieren` (oben) gilt: `sichern` von der Kommandozeile nur mit derselben Fassung wie der
laufende Dienst.

**Taeglich:** `sicherung_taeglich` (Uhrzeit, Ortszeit des Servers) in `konfiguration.json`
(`"sicherungTaeglich": "03:30"`) oder zur Laufzeit:

```bash
curl -fsS -X PATCH -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
     -d '{"sicherung_taeglich": "03:30"}' https://cinevia.local:8443/api/v1/einstellungen | jq .
```

Standard ist aus. Der Server sichert dann taeglich nach `sicherungOrdner` (konfiguration.json, Standard
`<daten>/sicherungen`; `installieren.sh` setzt fuer eine neu eingehaengte Platte `/srv/cinevia/<Name>/.cinevia-sicherung`
und `sicherungTaeglich` `03:30`) und behaelt `sicherungBehalten` Staende (Standard 7, 1 bis 365).

**Ordner und Staende waehlen** (seit Server-Sitzung 59). Drei Wege:

- *Bei der Installation:* `sudo ./installieren.sh --sicherung-nach /mnt/raid/film-sicherung/filmhort-sicherung --staende 14`
  (nur fuer eine neue konfiguration.json). Das Skript legt den Ordner an (0700, Eigner `cinevia`).
- *Im Browser:* bei der Einrichtung unter "3. Umwandeln", "Taegliche Sicherung": Ordner auf einer der gefundenen Platten
  (`<Platte>/.cinevia-sicherung`, die mit dem meisten freien Platz zuerst) und Uhrzeit, dann "Sicherung einschalten".
  Spaeter unter "Einstellungen": "Sicherungsordner" (Vorschlaege aus den Platten) und "Staende behalten".
- *Ueber die API:* `PATCH /einstellungen` mit `sicherung_ordner` und `sicherung_behalten`:

```bash
curl -fsS -X PATCH -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
     -d '{"sicherung_ordner": "/mnt/raid/film-sicherung/filmhort-sicherung", "sicherung_behalten": 14}' \
     https://cinevia.local:8443/api/v1/einstellungen | jq '{sicherung_ordner, sicherung_behalten, herkunft}'
```

Ueber die API (und damit im Browser) nimmt der Server einen Ordner nur auf einem Laufwerk unter `/srv`, `/mnt`, `/media`,
`/run/media` (macOS `/Volumes`), im Datenverzeichnis oder den aus konfiguration.json, auch nach dem Aufloesen von Links:
ein Token mit `verwalten` soll nicht bestimmen, dass der Server irgendwo auf dem System schreibt. Der Elternordner muss
da sein (sonst Meldung `sicherung_ordner_fehlt`, meist ist die Platte nicht eingehaengt); den letzten Teil legt der
Server an. Mit einer Probedatei prueft er gleich, ob er dort schreiben darf (`sicherung_ordner_nur_lesbar`: systemd,
siehe unten; `sicherung_ordner_schreiben`: Dateirechte). Staende ueber die API 3 bis 90, weniger nur in
konfiguration.json. `null` heisst wieder der Wert aus konfiguration.json. Der neue Ordner gilt ab der naechsten
Sicherung ohne Neustart; die Staende im alten Ordner bleiben liegen (von Hand verschieben oder loeschen).

**Unter systemd** darf der Dienst nur in seinem Datenverzeichnis und unter `/srv`, `/mnt`, `/media`, `/run/media`
schreiben (`ProtectSystem=strict`, `ReadWritePaths=` in der Unit). Ein Sicherungsordner dort, etwa
`/mnt/raid/film-sicherung/filmhort-sicherung`, braucht nichts weiter. Fuer einen anderen Ort (etwa `/data/sicherung`
oder unter `/home`) schreiben `installieren.sh` und `aktualisieren.sh` das Drop-in
`/etc/systemd/system/cinevia-server.service.d/sicherung.conf` mit `ReadWritePaths="-<Ordner>"` aus `sicherungOrdner`
in konfiguration.json (liegt der Ordner wieder an einem freigegebenen Ort, entfernen sie es). Von Hand:

```bash
sudo install -d -m 700 -o cinevia -g cinevia /data/sicherung
sudo systemctl edit cinevia-server     # [Service] und ReadWritePaths="-/data/sicherung"
sudo systemctl restart cinevia-server
```

Der Ordner muss beim Start des Dienstes da sein; einen spaeter angelegten sieht der Dienst bis zum naechsten Neustart
nur lesend. Ueber die API ist so ein Ort ohnehin nicht waehlbar (siehe oben). War er zur Uhrzeit aus, holt er die Sicherung bis 6 Stunden spaeter nach, sonst am naechsten
Tag; nachgeholt wird nur, wenn die Einstellung zur Uhrzeit schon galt und die letzte Sicherung fehlt oder
aelter als 24 Stunden ist. Wer `sicherung_taeglich` auf eine heute schon vergangene Uhrzeit stellt, bekommt
die erste Sicherung also morgen zu dieser Uhrzeit, nicht sofort (sofort: `cinevia-server sichern`).
`naechste_sicherung` in `GET`/`PATCH /einstellungen` nennt den Beginn. Ob heute schon gesichert ist, liest er aus den Namen im Ordner; ein Neustart sichert also nicht doppelt.
Log und Audit (`sicherung`) nennen Ordner, Dateien, Groesse und Dauer; `GET /einstellungen` zeigt die letzte
unter `sicherung_letzte`. Eine Sicherung auf derselben Platte schuetzt vor Versehen (falsch
zusammengelegt, Import, Update), nicht vor dem Ausfall der Platte: dafuer den Ordner woanders hin kopieren.
Fehlt ein Sicherungsordner ausserhalb des Datenverzeichnisses zur Uhrzeit, legt der Server ihn nicht an, sondern
laesst die Sicherung ausfallen (Log, Audit `sicherung`): meist ist dann die Platte nicht eingehaengt, und ein neuer
Ordner laege auf der Karte unter dem leeren Einhaengepunkt. Der Standardordner im Datenverzeichnis entsteht weiter
von selbst.

**Sicherung pruefen ohne Handarbeit** (seit Server-Sitzung 44): eine Sicherung ist nur so gut wie ihre
Wiederherstellung. Gleich nach jeder taeglichen Sicherung (und nach `cinevia-server sichern`) spielt der Server den
neuen Stand probeweise zurueck, mit demselben Code wie `wiederherstellen`, in ein Wegwerf-Verzeichnis
`.pruefen-sicherung-<Zeit>` im Ordner der Sicherungen, und loescht es danach wieder. Geprueft wird:

- jede Datei mit Groesse und SHA-256 wie in `stand.json`, vor und nach dem Kopieren;
- jede Datenbank laesst sich oeffnen und besteht `PRAGMA quick_check`;
- Tokens, Kopplungen, Titel, Wiedergabestaende, Listeneintraege (Merkliste), Einstellungen und Quellen kommen in
  derselben Zahl zurueck, wie sie beim Sichern gezaehlt wurden (`stand.json` `inhalt`; aeltere Staende ohne diese
  Zaehlung pruefen nur Pruefsummen und Lesbarkeit).

Das kostet am Pi Sekunden (die Datenbanken haben wenige MB) und laeuft auf dem Thread mit niedriger Prioritaet. Darum
**taeglich** und nicht woechentlich: eine kaputte Sicherung faellt sonst bis zu sechs Tage nicht auf, und von sieben
Staenden waeren dann alle verdorben. Das Ergebnis steht als `sicherung_geprueft` (`stand`, `am`, `ergebnis` `ok` oder
`fehler`, `befund`, bei Fehler `befund_code`) in `GET /server`, `GET /gesundheit` und `GET /einstellungen`, im
Web-Client unter "Server" ("Sicherung geprueft"), im Log ("Sicherung geprueft: ..." mit den Zahlen) und im Audit
(`sicherung_geprueft`). Schlaegt die Pruefung fehl, meldet `GET /gesundheit` `eingeschraenkt` mit dem Grund
`sicherung_nicht_wiederherstellbar`; der Server laeuft normal weiter. Dann: Ordner der Sicherungen ansehen (Platte
voll? Datei beschaedigt?) und mit `cinevia-server sichern` sofort einen neuen Stand anlegen, der wieder geprueft
wird. Der Befund liegt in `<daten>/sicherung-geprueft.json` und gilt nach einem Neustart weiter; er gehoert nicht in
die Sicherung selbst.

```bash
curl -fsS https://cinevia.local:8443/api/v1/gesundheit | jq .sicherung_geprueft
# {"stand": "2026-11-12T02:30:04Z", "am": "2026-11-12T02:30:09Z", "ergebnis": "ok",
#  "befund": "Zurueckgespielt und geprueft: 9 Dateien, Pruefsummen gleich, Datenbanken lesbar, Inhalt vollstaendig"}
```

### Eine Quelle auf einen zweiten Server (Teilexport)

Ziehen Abbilder auf einen anderen Rechner mit eigenem Server um (am Pi: von `mediathek` nach Ferienhaus),
nimmt der Teilexport fuer genau diese Quelle mit, was der neue Server sonst neu ermitteln muesste:

- die Identitaet (Zuordnung, Bestaetigung, Sperre) und getrennte Paare;
- je Fassung die **Technik** samt Kapitelzahl und die Kopfsumme: der neue Server liest den Kopf der
  Abbilder nicht neu (bei einem Netzlaufwerk wie WebDAV der langsame Teil). Die Kapitel selbst liest er
  beim Abruf aus der Datei, wie immer;
- die **umgewandelten Fassungen** mit ihrem Original, die Auftraege;
- **Abgleich und Metadaten** (Kandidaten, Plakat- und Hintergrundadresse, Genres, Beschreibung) je Titel
  und Serie: der neue Server fragt Wikidata und TMDB nicht neu. Die Bilder laedt er beim ersten Abruf
  von der gespeicherten Adresse;
- Fortschritt, Merklisten und Profile nur auf Wunsch (`--mit-fortschritt`).

Dateien, die am alten Server schon fehlen (verschoben, Sidecar liegt noch da, `abbild_fehlt`), gehoeren
dazu. Der Export enthaelt nur Titel mit einer Originalfassung in der Quelle.

```bash
# am alten Server (Recht verwalten), Quelle wie in GET /quellen
curl -fsS -H "Authorization: Bearer $TOKEN" "https://pi:48443/api/v1/export?quelle=qu-mediathek" -o mediathek.json
# oder neben dem Dienst
sudo -u cinevia cinevia-server exportieren --daten /var/lib/cinevia --quelle qu-mediathek --datei mediathek.json

# am neuen Server: die Abbilder liegen unter /srv/filme/vom-pi (eine Quelle oder ein Ordner darin),
# die Ergebnisse des Umwandlers unter /srv/filme/.umwandlungen/vom-pi
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server import --daten /var/lib/cinevia --datei mediathek.json \
    --quelle-von qu-mediathek=/srv/filme/vom-pi --probe
sudo -u cinevia cinevia-server import --daten /var/lib/cinevia --datei mediathek.json \
    --quelle-von qu-mediathek=/srv/filme/vom-pi [--mit-fortschritt]
sudo systemctl start cinevia-server
```

`--quelle-von qu-alt=/pfad/neu` (mehrfach angebbar) sagt, wo die Dateien der alten Quelle jetzt liegen;
die Pfade darunter bleiben, wie sie waren. Ohne Angabe sucht der Import eine Quelle gleichen Namens, sonst
wie bisher ueber den relativen Pfad und dann ueber Dateiname und Groesse. Die Ergebnisse des Umwandlers
gehoeren in `.umwandlungen/` der Wurzel der neuen Quelle, darunter in denselben Unterordner
(`.umwandlungen/vom-pi/...`): dort legt der Umwandler sie auch selbst ab. `exportieren` und `importieren`
heissen auch `export` und `import`.

Was der Import meldet, steht in den letzten Zeilen ("... Abgleiche, ... Metadaten, ... Serien (ohne neue
Anfrage an Wikidata und TMDB)", "Technik aus dem Export fuer n Dateien"). Der Probelauf liest die Technik
selbst (er schreibt vom Export nichts) und dauert deshalb auf einem Netzlaufwerk laenger als der Import.
Am alten Server bleiben die Titel stehen (`abbild_fehlt`), bis dort aufgeraeumt wird (Abschnitt 2).

### Platte voll: Umzug auf ein zweites RAID

Die Platte mit der Mediathek ist voll, eine zweite haengt am Rechner. Zwei Wege, beide gehen, auch gemischt; in
beiden bleiben Titel, Kennungen, Fortschritt und Merkliste, und der Server loescht oder verschiebt selbst nichts
(Einzelheiten: docs/server.md, "Links in Quellen" und "Umzug auf eine andere Platte").

**Weg A: Ordner verschieben, am alten Ort einen Link lassen.** Fuer den Server aendert sich nichts: gleiche Pfade,
gleiche Zeilen im Katalog, kein Neulesen.

```bash
sudo -u <eigentuemer-der-quelle> bash -c '
  cp -a /mnt/raid/filme/serie-s01 /mnt/raid2/filme/ &&           # mit Sidecars (*.mediathek.json)
  diff -rq /mnt/raid/filme/serie-s01 /mnt/raid2/filme/serie-s01 && # Kopie vollstaendig?
  rm -r /mnt/raid/filme/serie-s01 &&
  ln -s /mnt/raid2/filme/serie-s01 /mnt/raid/filme/serie-s01'
```

Danach im Web-Client unter Quellen nachsehen: der Link steht bei der Quelle unter `links` als verfolgt, die Titel
spielen.

- Der Link muss **root, dem Benutzer des Servers oder dem Eigentuemer des Quellordners** gehoeren, sonst folgt ihm der
  Server nicht (`GET /quellen`: `grund` `fremder_eigentuemer`; Log "... nicht verfolgt"). In das Datenverzeichnis und
  in Systemordner folgt er nie. Wer gar keine Links aus den Quellen heraus will: `"linksNachAussen": false`.
- Zwischen `rm` und `ln` fehlt der Ordner einen Augenblick. Der Server liest erst nach 60 s Ruhe ein und sieht die
  Luecke im Skript oben nicht. Liegt mehr Zeit dazwischen, gilt "Reihenfolge vertauscht?" unten.
- **Ist die zweite Platte einmal nicht eingehaengt**, bleiben die Dateien hinter dem Link im Katalog (nicht
  verfuegbar, `quelle_nicht_erreichbar`) und sind nach dem Einhaengen ohne weiteres wieder da.
- **Unter systemd** darf der Dienst nur unter `/srv`, `/mnt`, `/media` und `/run/media` schreiben. Liegt die zweite
  Platte woanders, liest der Server sie, kann aber keine Sidecars neben die Dateien legen (Warnung im Log): dann
  `ReadWritePaths="-/pfad/zur/platte"` in `cinevia-server.service.d/quellen.conf` ergaenzen, `sudo systemctl
  daemon-reload`, Neustart.

**Weg B: die zweite Platte als weitere Quelle.** Im Web-Client unter Quellen hinzufuegen (oder `quellen` in
`konfiguration.json` und unter systemd die Zeile in `quellen.conf`, Abschnitt 2), **zuerst die Quelle eintragen, dann
verschieben**:

```bash
# 1. /mnt/raid2/filme als Quelle eintragen, warten bis sie eingelesen ist
# 2. verschieben, Sidecars mitnehmen:
mv /mnt/raid/filme/serie-s01 /mnt/raid2/filme/
```

Der Server erkennt jede Datei am neuen Ort an Groesse und Kopfsumme und zieht ihre Zeile um (Log "... -> ...:
umgezogen"). Soll die alte Platte ganz weg: alles verschieben, dann die alte Quelle austragen. Auch der harte
Tausch geht (alte Quelle raus, neue rein, ein Neustart): der Server findet die Dateien in der neuen Quelle wieder.

**Reihenfolge vertauscht?** Wer verschoben hat, bevor die neue Platte Quelle war oder ein Link stand, verliert
nichts: die Titel gehen aus dem Katalog, sobald Datei und Sidecar weg sind, liegen aber ein Jahr in der Ablage
des Servers. Kommen die Dateien **mit ihren Sidecars** wieder (Link oder neue Quelle), haben die Titel dieselben
Kennungen, den Fortschritt und die Merkliste von vorher (Log "... ist wieder da: Kennung bleibt"). Ohne Sidecars
(`"sidecars": false`, oder beim Kopieren weggelassen) sind es neue Titel. Darum: Sidecars immer mit umziehen, und
verwaiste Sidecars erst aufraeumen, wenn der Umzug fertig ist.

**Schon passiert, bevor der Server die Ablage hatte** (Titel sind mit neuen Kennungen wiedergekommen, Fortschritt
oder Merkliste fehlen)? Mit einem Export von vorher (`export.json` in jeder Sicherung, Abschnitt 10) laesst sich
nachziehen, was an den alten Kennungen hing. Erst ansehen, dann bei gestopptem Dienst schreiben:

```bash
sudo -u cinevia cinevia-server nachzug --daten /var/lib/cinevia --datei /pfad/sicherung-<zeit>/export.json --probe
sudo systemctl stop cinevia-server
sudo -u cinevia cinevia-server nachzug --daten /var/lib/cinevia --datei /pfad/sicherung-<zeit>/export.json \
    --konfiguration /etc/cinevia/konfiguration.json
sudo systemctl start cinevia-server
```

Der Befehl nennt je Titel, was er uebertraegt ("tit-12 (Name) -> tit-40: Fortschritt 1, Merkliste 1"), und was er
liegen laesst und warum. Er erkennt die Dateien an Groesse und Kopfsumme, uebertraegt nur bei gleichem Namen (oder wenn
der alte Titel von Hand bestaetigt war), ueberschreibt keinen Fortschritt von heute und laesst die heutigen Kennungen,
wie sie sind. Ein zweiter Lauf aendert nichts.

**Beides zugleich** (Link am alten Ort und die zweite Platte als Quelle) ist erlaubt: dieselbe Datei ist dann auf
zwei Wegen zu sehen und steht als ein Titel mit zwei Speicherorten im Katalog, nicht doppelt.

## 11. Sicherheit: Kopplung, Tokens, Audit

- **TLS-Zertifikat:** Das selbst signierte Zertifikat (`<daten>/tls/zertifikat.pem`, Schluessel
  `schluessel.pem`) gilt 825 Tage. Beim Start steht im Log `TLS-Zertifikat gueltig bis ...`. Ab 30
  Tagen vor Ablauf warnt der Server und signiert es mit demselben Schluessel neu, beim Start und im
  Betrieb alle 12 Stunden; neue Verbindungen bekommen das neue Zertifikat ohne Neustart (Logzeile
  `TLS-Zertifikat erneuert, ... Schluessel-Kennung unveraendert ...`). Die Schluessel-Kennung, die
  Clients bei der Kopplung gepinnt haben, bleibt gleich; neu koppeln ist nicht noetig. Den Schluessel
  nicht loeschen: dann entsteht ein neuer, und jedes Geraet muss neu gekoppelt werden. Ein eigenes
  Zertifikat (`zertifikat`/`schluessel` in der Konfiguration) tauscht der Server nicht; er warnt 30
  Tage vorher und meldet nach Ablauf einen Fehler. Ablauf von Hand pruefen:
  `openssl x509 -enddate -noout -in <daten>/tls/zertifikat.pem`.

- **Kopplung:** Der Code steht nur im Log, gilt 5 Minuten und 5 Versuche je Kopplung, hoechstens 8
  warten gleichzeitig. Je Quelladresse zaehlt der Server ueber alle Kopplungen hinweg falsche Codes
  und unbekannte Kopplungs-IDs (10 in 15 Minuten) und neue Anfragen (20 in 15 Minuten). Darueber
  antwortet er dieser Adresse 15 Minuten lang mit 429 und `Retry-After`; im Log steht
  `Kopplung: <adresse> fuer 900 s gesperrt (...)`. Die Sperre lebt nur im Speicher, ein Neustart hebt
  sie auf. Sind alle Geraete gekoppelt: `"pairingOffen": false`.
- **Token-Laufzeit:** `"tokenLaufzeitTage": 180` gibt Tokens aus Kopplung und Erneuern einen Ablauf
  (`gueltig_bis` in `GET /api/v1/ich`). Ohne den Eintrag laufen sie nicht ab. Clients erneuern mit
  `POST /api/v1/ich/erneuern`: neues Token mit denselben Rechten, das alte gilt noch 10 Minuten und erneuert kein zweites Mal
  (`409 token_erneuert`); wer das neue widerruft, widerruft das alte mit.
- **Audit-Log:** `audit.jsonl` im Datenverzeichnis (eine JSON-Zeile je Ereignis, nur fuer den
  Dienstnutzer lesbar). Es bleibt, was juenger ist als `auditTage` (Vorgabe 90) und zusammen in
  `auditMegabyte` (Vorgabe 50) passt; aeltere Abschnitte heissen `audit-<Zeit>-<Zeilen>.jsonl` und fallen
  als ganze weg (Abschnitt "Was der Pi schreibt"). Lesen:

  ```bash
  curl -sk -H "Authorization: Bearer $TOKEN" "https://server:8443/api/v1/audit?limit=20"
  ```

  Arten: `kopplung`, `kopplung_code_falsch`, `kopplung_gesperrt`, `token_angelegt`, `token_erneuert`,
  `token_widerrufen`, `geraet_entfernt`, `identitaet`, `gleiche_filme`, `export`, `aufraeumen`,
  `auftrag_wiederholt`, `datei_umgezogen` (von `server`: beim Einlesen erkannter Umzug, Abschnitt 2).
