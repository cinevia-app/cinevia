/// More help topics (gaps of the MCP audit, 29 Dec 2026): installing, apps, watching away from home, backing up discs,
/// converter, moving. Summaries of docs/installation.md, remote-access.md, operations.md and of the guide in cinevia-sichern.
extension Help {
    static let installation = Topic(
        name: "installation",
        title: ("Cinevia installieren", "Installing Cinevia"),   // language-check: german-data
        short: ("Pi oder Linux-Rechner, Debian-Paket oder Docker, danach einrichten", "Raspberry Pi or Linux machine, Debian package or Docker, then setting up"),   // language-check: german-data
        text: (de: "# Cinevia installieren\n"   // language-check: german-data
                + "\n"
                + "Noetig: ein Raspberry Pi 4 oder 5 mit **64-Bit**-System oder ein Rechner mit Debian, Ubuntu oder Raspberry Pi OS (arm64 oder amd64, systemd ab 248), dazu die Filme als Dateien auf einer Platte oder im Netz.\n"   // language-check: german-data
                + "\n"
                + "- **Skript:** `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash`. Vorher nur ansehen, was es taete: `sudo ./install.sh --dry-run`.\n"   // language-check: german-data
                + "- **Debian-Paket:** `sudo apt install ./cinevia_<version>_arm64.deb` (oder `_amd64`) von https://github.com/cinevia-app/cinevia/releases.\n"   // language-check: german-data
                + "- **Docker** (NAS, kein systemd): `FILMS=/srv/films docker compose -f compose.example.yml up -d`. Damit die App den Server selbst findet, braucht der Container `network_mode: host`.\n"   // language-check: german-data
                + "\n"
                + "Danach im Browser im Heimnetz `https://<rechner>.local:8443/web/` oeffnen (die Zertifikatswarnung einmal annehmen), Zugang anlegen, Ordner mit den Filmen waehlen. Diesen ersten Zugang legt bewusst nur ein Mensch im Browser an. Dann die App koppeln (Thema pairing).\n"   // language-check: german-data
                + "\n"
                + "Ein Assistent kann die Installation auch begleiten, bevor es einen Server gibt: MCP-Server cinevia-setup, https://github.com/cinevia-app/cinevia-setup. Ganze Anleitung: https://github.com/cinevia-app/cinevia/blob/main/docs/installation.de.md",   // language-check: german-data
               en: """
            # Installing Cinevia

            You need a Raspberry Pi 4 or 5 with a **64-bit** system, or a machine with Debian, Ubuntu or Raspberry Pi OS (arm64 or amd64, systemd 248 or newer), and your films as files on a disk or on the network.

            - **Script:** `curl -fsSL https://github.com/cinevia-app/cinevia/releases/latest/download/install.sh | sudo bash`. To see first what it would do: `sudo ./install.sh --dry-run`.
            - **Debian package:** `sudo apt install ./cinevia_<version>_arm64.deb` (or `_amd64`) from https://github.com/cinevia-app/cinevia/releases.
            - **Docker** (NAS, no systemd): `FILMS=/srv/films docker compose -f compose.example.yml up -d`. For the app to find the server by itself, the container needs `network_mode: host`.

            Then open `https://<host>.local:8443/web/` in a browser at home (accept the certificate warning once), create the login and choose the folders with your films. Only a human creates this first login, in the browser, on purpose. Then pair the app (topic pairing).

            An assistant can also guide the installation before there is a server: MCP server cinevia-setup, https://github.com/cinevia-app/cinevia-setup. Full guide: https://github.com/cinevia-app/cinevia/blob/main/docs/installation.md
            """))

    static let apps = Topic(
        name: "apps",
        title: ("Die Apps", "The apps"),   // language-check: german-data
        short: ("Apple TV, iPhone, iPad und Mac: laden, verbinden, per Assistent steuern", "Apple TV, iPhone, iPad and Mac: getting them, connecting, control by an assistant"),   // language-check: german-data
        text: (de: "# Die Apps\n"   // language-check: german-data
                + "\n"
                + "Cinevia gibt es fuer **Apple TV, iPhone, iPad und Mac** im App Store: https://apps.apple.com/app/id6846833034. Eine App fuer andere Fernseher gibt es nicht.\n"   // language-check: german-data
                + "\n"
                + "- **Verbinden:** App oeffnen, den Server waehlen (im selben Netz erscheint er von selbst, sonst Adresse eingeben), koppeln (Thema pairing). Ausser Haus: Thema remote_access.\n"   // language-check: german-data
                + "- **Steuern per Assistent:** `list_devices` zeigt, wo die App offen ist und was laeuft; `start_playback` startet einen Titel, `control_playback` haelt an, springt, wechselt Ton und Untertitel. Die App muss auf dem Geraet geoeffnet sein; eine geschlossene App kann der Server nicht wecken.\n"   // language-check: german-data
                + "- **iPhone oder iPad als Fernbedienung** fuer das Apple TV: ab App 1.0.1, in der App auf dem iPhone.\n"   // language-check: german-data
                + "- **Eigene MCP-Schnittstelle der App** (Bildschirm bedienen, Einstellungen): in der App unter Einstellungen, \"API & MCP\", ab Werk aus.\n"   // language-check: german-data
                + "- **Etwas spielt nicht:** `check_title` zeigt die Fassungen und ihre Technik, `get_check_reports` fruehere Pruefungen. VC-1 (manche Blu-rays, viele HD DVDs) braucht App 1.0.1 oder neuer.",   // language-check: german-data
               en: """
            # The apps

            Cinevia is available for **Apple TV, iPhone, iPad and Mac** in the App Store: https://apps.apple.com/app/id6846833034. There is no app for other TVs.

            - **Connecting:** open the app, choose the server (on the same network it appears by itself, otherwise enter the address), pair (topic pairing). Away from home: topic remote_access.
            - **Control by an assistant:** `list_devices` shows where the app is open and what is playing; `start_playback` starts a title, `control_playback` pauses, jumps, switches audio and subtitles. The app must be open on the device; the server cannot wake a closed app.
            - **iPhone or iPad as a remote control** for the Apple TV: from app 1.0.1, in the app on the iPhone.
            - **The app's own MCP interface** (using its screens, settings): in the app under Settings, "API & MCP", off by default.
            - **Something does not play:** `check_title` shows the variants and their technical data, `get_check_reports` earlier checks. VC-1 (some Blu-rays, many HD DVDs) needs app 1.0.1 or newer.
            """))

    static let remoteAccess = Topic(
        name: "remote_access",
        title: ("Unterwegs schauen (Zugriff aus dem Internet)", "Watching away from home (access from the internet)"),   // language-check: german-data
        short: ("Eigenen Port einschalten, im Router freigeben, testen, einladen", "Switching on the separate port, forwarding it in the router, testing, inviting"),   // language-check: german-data
        text: (de: "# Unterwegs schauen\n"   // language-check: german-data
                + "\n"
                + "Ab Server 2.2.0. Die App verbindet sich direkt mit dem Server zu Hause, ohne fremden Dienst dazwischen. Ab Werk aus. Dauert etwa zehn Minuten und braucht Zugang zum Router. Einschalten und einladen macht bewusst der Mensch im Browser, nicht ein Assistent.\n"   // language-check: german-data
                + "\n"
                + "1. **Einschalten:** `https://<rechner>.local:8443/web/`, \"Koppeln\", Abschnitt \"Zugriff aus dem Internet\". Der Server oeffnet einen eigenen Port, meist 48443, ueber den man nur schauen kann. In Docker zusaetzlich `\"48443:48443\"` unter `ports`.\n"   // language-check: german-data
                + "2. **Im Router** TCP 48443 an diesen Rechner weiterleiten, Port 48443. **Nie den normalen Port 8443 freigeben**, nie \"Exposed Host\" oder DMZ. FRITZ!Box: Internet, Freigaben, Portfreigaben. Speedport: Internet, Portfreischaltung. UniFi: Settings, Policy Engine, Port Forwarding. Sonst nach \"Portfreigabe\" suchen.\n"   // language-check: german-data
                + "3. **Zugriff testen** im selben Abschnitt. Dabei versucht ein Dienst der Cinevia-Macher von aussen genau diese eine Verbindung und erfaehrt nur Adresse, Port und oeffentlichen Schluessel.\n"   // language-check: german-data
                + "4. **Adresse eintragen:** am besten ein DynDNS-Name, denn die Adresse vieler Anschluesse wechselt (FRITZ!Box: MyFRITZ!). Danach noch einmal testen.\n"   // language-check: german-data
                + "5. **Einladen:** \"Geraet fuer unterwegs einladen\". Der Link gilt sieben Tage, der Code mit 16 Zeichen (etwa fuer ein Apple TV) zehn Minuten, beide einmal und fuer ein Geraet. Nur der Person schicken, fuer die er ist.\n"   // language-check: german-data
                + "\n"
                + "**Kommt nichts durch:** Zuerst Schritt 2 pruefen. Teilt der Anbieter die Adresse (DS-Lite, CGNAT), hilft keine Portfreigabe: nach einer oeffentlichen IPv4-Adresse fragen oder ein VPN wie WireGuard nehmen. Mit VPN ist das Geraet im Heimnetz, die Schritte 1 bis 5 entfallen.\n"   // language-check: german-data
                + "\n"
                + "**Bildqualitaet:** Es zaehlt der Upload zu Hause. Blu-ray braucht 20 bis 35 Mbit/s, 4K oft ueber 60. `\"awayMbits\"` in `/etc/\(k)/configuration.json` begrenzt alle zusammen.\n"   // language-check: german-data
                + "\n"
                + "**Ausschalten:** derselbe Abschnitt, und die Freigabe im Router loeschen. \"Zugang beenden\" sperrt ein einzelnes Geraet, auch mitten im Film. Ganze Anleitung: https://github.com/cinevia-app/cinevia/blob/main/docs/remote-access.de.md",   // language-check: german-data
               en: """
            # Watching away from home

            From server 2.2.0. The app connects directly to the server at home, with no service in between. Off by default. Takes about ten minutes and needs access to the router. Switching it on and inviting is done by a human in the browser on purpose, not by an assistant.

            1. **Switch it on:** `https://<host>.local:8443/web/`, "Pairing", section "Access from the internet". The server opens a separate port, usually 48443, through which only watching is possible. With Docker also add `"48443:48443"` under `ports`.
            2. **In the router** forward TCP 48443 to this machine, port 48443. **Never forward the normal port 8443**, never use "exposed host" or DMZ. FRITZ!Box: Internet, Permit Access, Port Sharing. Speedport: Internet, Portfreischaltung. UniFi: Settings, Policy Engine, Port Forwarding. Otherwise look for "port forwarding".
            3. **Test access** in the same section. A service run by the makers of Cinevia then tries exactly this one connection from outside and learns only address, port and public key.
            4. **Enter the address:** best a DynDNS name, because the address of many lines changes (FRITZ!Box: MyFRITZ!). Then test again.
            5. **Invite:** "Invite a device away from home". The link is valid for seven days, the code of 16 characters (for example for an Apple TV) for ten minutes, both once and for one device. Send it only to the person it is for.

            **Nothing gets through:** check step 2 first. If the provider shares the address (DS-Lite, CGNAT), no forward helps: ask for a public IPv4 address or use a VPN such as WireGuard. With a VPN the device is in the home network and steps 1 to 5 are not needed.

            **Picture quality:** the upload at home decides. A Blu-ray needs 20 to 35 Mbit/s, 4K often more than 60. `"awayMbits"` in `/etc/\(k)/configuration.json` limits everybody together.

            **Switching it off:** the same section, and delete the forward in the router. "End access" shuts out a single device, even during a film. Full guide: https://github.com/cinevia-app/cinevia/blob/main/docs/remote-access.md
            """))

    static let discs = Topic(
        name: "discs",
        title: ("Discs sichern: DVD, Blu-ray, 4K UHD, HD DVD", "Backing up discs: DVD, Blu-ray, 4K UHD, HD DVD"),   // language-check: german-data
        short: ("Welches Laufwerk und welche Software jede Disc braucht und wie die Datei heissen muss", "Which drive and software each disc needs and how to name the file"),   // language-check: german-data
        text: (de: "# Discs sichern\n"   // language-check: german-data
                + "\n"
                + "Der Server liest keine Discs. Das macht ein Rechner mit Laufwerk (macOS oder Linux) mit den Werkzeugen aus **cinevia-sichern**: https://github.com/cinevia-app/cinevia-sichern. Die fertige Datei kommt in eine Quelle (Thema sources). Ob man eine Disc sichern darf, regelt jedes Land anders: https://github.com/cinevia-app/cinevia-sichern/blob/main/docs/legal.md\n"   // language-check: german-data
                + "\n"
                + "| Disc | Laufwerk | Software | Ergebnis |\n"   // language-check: german-data
                + "|---|---|---|---|\n"   // language-check: german-data
                + "| DVD | jedes DVD- oder Blu-ray-Laufwerk | libdvdcss, dvdbackup | Abbild `.img` |\n"   // language-check: german-data
                + "| Blu-ray | jedes Blu-ray-Laufwerk | MakeMKV | Abbild `.img` |\n"   // language-check: german-data
                + "| 4K UHD | BDXL-Laufwerk im LibreDrive-Modus | MakeMKV | Abbild `.img` |\n"   // language-check: german-data
                + "| HD DVD | HD-DVD-Laufwerk, etwa das externe der Xbox 360 | MakeMKV, ffmpeg | `.mkv` |\n"   // language-check: german-data
                + "\n"
                + "Der Ablauf ist immer gleich: `tools/rip.sh <kurzname> \"Titel (Jahr)\"` liest die Disc, `tools/verify.sh <kurzname>` prueft, `tools/file.sh <kurzname>` legt sie in die Mediathek.\n"   // language-check: german-data
                + "\n"
                + "**HD DVD, die Besonderheiten:**\n"   // language-check: german-data
                + "\n"
                + "- Ein Blu-ray-Laufwerk liest keine HD DVD. Bei Kombi-Discs liegt auf der Rueckseite nur die DVD-Fassung: Die richtige Seite hat den Ordner `HVDVD_TS`.\n"   // language-check: german-data
                + "- MakeMKV kann hier nur `mkv`, nicht `backup` (\"Backup failed\"). Bild und Ton werden nicht umgerechnet. Ein Rohabbild der Disc bleibt verschluesselt und laesst sich nicht abspielen.\n"   // language-check: german-data
                + "- Der Dateiname muss auf **HD DVD** enden: `Miami Vice (2006) HD DVD.mkv`. Sonst haelt der Server die Datei fuer eine Blu-ray.\n"   // language-check: german-data
                + "- Viele HD DVDs haben VC-1-Bild; das spielt die App ab 1.0.1.\n"   // language-check: german-data
                + "\n"
                + "**4K UHD:** Ob ein Laufwerk geht, sagt `makemkvcon info disc:0 | grep -i libredrive`. **Serien:** Name mit Folgen, etwa `The X-Files S01E01-E04`. DVD, Blu-ray, 4K und HD DVD desselben Films bleiben getrennte Eintraege.\n"   // language-check: german-data
                + "\n"
                + "Je Disc ein Kapitel: `dvd.md`, `blu-ray.md`, `4k-uhd.md`, `hd-dvd.md`, `drives.md`, `series.md` unter https://github.com/cinevia-app/cinevia-sichern/tree/main/docs",   // language-check: german-data
               en: """
            # Backing up discs

            The server does not read discs. A computer with a drive (macOS or Linux) does, with the tools from **cinevia-sichern**: https://github.com/cinevia-app/cinevia-sichern. The finished file goes into a source (topic sources). Whether you may back up a disc differs by country: https://github.com/cinevia-app/cinevia-sichern/blob/main/docs/legal.md

            | Disc | Drive | Software | Result |
            |---|---|---|---|
            | DVD | any DVD or Blu-ray drive | libdvdcss, dvdbackup | image `.img` |
            | Blu-ray | any Blu-ray drive | MakeMKV | image `.img` |
            | 4K UHD | BDXL drive in LibreDrive mode | MakeMKV | image `.img` |
            | HD DVD | HD DVD drive, for example the external one of the Xbox 360 | MakeMKV, ffmpeg | `.mkv` |

            The steps are always the same: `tools/rip.sh <short-name> "Title (Year)"` reads the disc, `tools/verify.sh <short-name>` checks it, `tools/file.sh <short-name>` puts it into the library.

            **HD DVD, what is special:**

            - A Blu-ray drive does not read HD DVDs. Combo discs carry only the DVD version on the back: the right side has the folder `HVDVD_TS`.
            - MakeMKV can only do `mkv` here, not `backup` ("Backup failed"). Picture and sound are not re-encoded. A raw image of the disc stays encrypted and does not play.
            - The file name must end in **HD DVD**: `Miami Vice (2006) HD DVD.mkv`. Otherwise the server takes the file for a Blu-ray.
            - Many HD DVDs have VC-1 video; the app plays it from 1.0.1.

            **4K UHD:** `makemkvcon info disc:0 | grep -i libredrive` tells whether a drive works. **Series:** a name with the episodes, such as `The X-Files S01E01-E04`. DVD, Blu-ray, 4K and HD DVD of the same film stay separate entries.

            One chapter per disc: `dvd.md`, `blu-ray.md`, `4k-uhd.md`, `hd-dvd.md`, `drives.md`, `series.md` at https://github.com/cinevia-app/cinevia-sichern/tree/main/docs
            """))

    static let converter = Topic(
        name: "converter",
        title: ("Umwandler (auch auf einem zweiten Rechner)", "Converter (also on a second machine)"),   // language-check: german-data
        short: ("Was der Umwandler rechnet, wie man ihn einrichtet und Fehler findet", "What the converter computes, how to set it up and find errors"),   // language-check: german-data
        text: (de: "# Umwandler\n"   // language-check: german-data
                + "\n"
                + "Der Server rechnet nie um. Das macht der **Umwandler** (`\(k)-converter`), ein eigener Dienst auf demselben oder einem staerkeren Rechner. Er ist freiwillig. Aufgaben: Begleitton fuer DTS und TrueHD (Thema companion_audio), DVDs nach H.264, fluessigere Bewegung (nur auf einem Mac), Untertitel aus Bildern als Text.\n"   // language-check: german-data
                + "\n"
                + "- **Auf demselben Rechner:** `sudo apt update && sudo apt install -y ffmpeg`, dann `sudo ./install-server.sh --converter --without-server` aus dem entpackten Archiv. install.sh richtet ihn gleich mit ein, wenn `ffmpeg` da ist.\n"   // language-check: german-data
                + "- **Auf einem zweiten Rechner:** am Server ein Token anlegen: `sudo -u \(k) \(k)-server token create --data /var/lib/\(k) --name Umwandler --permissions read,play,convert`. Auf dem zweiten Rechner `sudo ./install-server.sh --converter --without-server --server https://<server>:8443 --key <schluessel>`, das Token nach `/etc/\(k)/converter.token` (Rechte 600), dann `sudo systemctl enable --now \(k)-converter`. Den Schluessel nennt `https://<server>:8443/api/v2/server` als key_fingerprint. Das Token gehoert nicht in ein Gespraech mit einem Assistenten.\n"   // language-check: german-data
                + "- **Auftraege:** `create_job` fuer einen Titel, `create_jobs` fuer mehrere, `enqueue_dvds` fuer alle DVDs (erst mit `probe: true` zaehlen).\n"   // language-check: german-data
                + "- **Stand und Fehler:** `jobs_overview` (Summen, voraussichtliches Ende), `list_jobs` mit status error (Meldung je Auftrag), dann `retry_job`. Log: `journalctl -u \(k)-converter -f`.\n"   // language-check: german-data
                + "- **Wann er rechnet:** Nachtfenster und Grenzen mit `get_settings` und `set_settings`.\n"   // language-check: german-data
                + "\n"
                + "Mehr: https://github.com/cinevia-app/cinevia/blob/main/docs/operations.md (Abschnitt 4)",   // language-check: german-data
               en: """
            # Converter

            The server never transcodes. The **converter** (`\(k)-converter`) does, a separate service on the same or a more powerful machine. It is optional. Its tasks: companion audio for DTS and TrueHD (topic companion_audio), DVDs to H.264, smoother motion (only on a Mac), subtitles from pictures to text.

            - **On the same machine:** `sudo apt update && sudo apt install -y ffmpeg`, then `sudo ./install-server.sh --converter --without-server` from the unpacked archive. install.sh sets it up right away if `ffmpeg` is there.
            - **On a second machine:** create a token on the server: `sudo -u \(k) \(k)-server token create --data /var/lib/\(k) --name Converter --permissions read,play,convert`. On the second machine `sudo ./install-server.sh --converter --without-server --server https://<server>:8443 --key <key>`, put the token into `/etc/\(k)/converter.token` (mode 600), then `sudo systemctl enable --now \(k)-converter`. The key is the key_fingerprint at `https://<server>:8443/api/v2/server`. The token does not belong in a conversation with an assistant.
            - **Jobs:** `create_job` for one title, `create_jobs` for several, `enqueue_dvds` for all DVDs (count first with `probe: true`).
            - **Status and errors:** `jobs_overview` (totals, expected end), `list_jobs` with status error (message per job), then `retry_job`. Log: `journalctl -u \(k)-converter -f`.
            - **When it computes:** night window and limits with `get_settings` and `set_settings`.

            More: https://github.com/cinevia-app/cinevia/blob/main/docs/operations.md (section 4)
            """))

    static let moving = Topic(
        name: "moving",
        title: ("Umzug auf einen anderen Rechner", "Moving to another machine"),   // language-check: german-data
        short: ("Katalog, Zuordnungen, Fortschritt und Kopplungen mitnehmen", "Taking catalog, matches, progress and pairings along"),   // language-check: german-data
        text: (de: "# Umzug auf einen anderen Rechner\n"   // language-check: german-data
                + "\n"
                + "Die Filme ziehen mit der Platte um. Alles, was im Katalog von Hand gemacht wurde (Zuordnungen, Fortschritt, Tonversatz, Pruefberichte), kommt mit einer Datei mit.\n"   // language-check: german-data
                + "\n"
                + "**Gleiche Platte, neuer Rechner oder neue SD-Karte:** `sudo ./install-server.sh --restore` spielt die naechtliche Sicherung von der Platte ein (Thema backup). Das ist der kuerzeste Weg; auch das Zertifikat kommt mit, kein Geraet muss neu koppeln.\n"   // language-check: german-data
                + "\n"
                + "**Andere Pfade oder anderer Aufbau:**\n"   // language-check: german-data
                + "\n"
                + "1. Alter Rechner: `sudo -u \(k) \(k)-server export --data /var/lib/\(k) --with-tokens --file - > backup.json`. Die Datei wie ein Passwort behandeln.\n"   // language-check: german-data
                + "2. Neuer Rechner: installieren (Thema installation), Quellen in `/etc/\(k)/configuration.json` eintragen, `sudo systemctl stop \(k)-server`.\n"   // language-check: german-data
                + "3. Probelauf: `sudo -u \(k) \(k)-server import --data /var/lib/\(k) --configuration /etc/\(k)/configuration.json --file backup.json --with-tokens --probe`. Stimmt der Bericht, dasselbe ohne `--probe`.\n"   // language-check: german-data
                + "4. `certificate.pem` und `key.pem` aus `tls` im alten Datenordner `/var/lib/\(k)` mitnehmen (Rechte 600, Besitzer `\(k)`), sonst muessen die Geraete neu koppeln. Dann `sudo systemctl start \(k)-server`.\n"   // language-check: german-data
                + "\n"
                + "Titel werden am Pfad innerhalb der Quelle erkannt, sonst an Dateiname und Groesse. Den Zugriff aus dem Internet schaltet man auf dem neuen Rechner selbst wieder ein. Mehr: https://github.com/cinevia-app/cinevia/blob/main/docs/operations.md (Abschnitt 10)",   // language-check: german-data
               en: """
            # Moving to another machine

            The films move with the disk. Everything people did in the catalog (matches, progress, audio offset, check reports) comes along in one file.

            **Same disk, new machine or new SD card:** `sudo ./install-server.sh --restore` restores the nightly backup from the disk (topic backup). This is the shortest way; the certificate comes along too, no device has to pair again.

            **Other paths or another setup:**

            1. Old machine: `sudo -u \(k) \(k)-server export --data /var/lib/\(k) --with-tokens --file - > backup.json`. Treat the file like a password.
            2. New machine: install (topic installation), enter the sources in `/etc/\(k)/configuration.json`, `sudo systemctl stop \(k)-server`.
            3. Dry run: `sudo -u \(k) \(k)-server import --data /var/lib/\(k) --configuration /etc/\(k)/configuration.json --file backup.json --with-tokens --probe`. If the report is right, the same without `--probe`.
            4. Copy `certificate.pem` and `key.pem` from `tls` in the old data folder `/var/lib/\(k)` (mode 600, owner `\(k)`), otherwise the devices have to pair again. Then `sudo systemctl start \(k)-server`.

            Titles are recognized by their path inside the source, otherwise by file name and size. Access from the internet has to be switched on again on the new machine. More: https://github.com/cinevia-app/cinevia/blob/main/docs/operations.md (section 10)
            """))
}
