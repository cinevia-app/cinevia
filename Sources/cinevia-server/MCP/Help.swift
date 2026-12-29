/// Help texts for MCP (task 87): resources `cinevia://help/{topic}` and the prompts `cinevia_introduction` and
/// `cinevia_troubleshooting`. Summaries of docs/installation.de.md (de) and docs/installation.md (en) and docs/operations.md;
/// `HelpTests` checks that the commands and settings named here appear there too. Without secrets.
enum Help {
    struct Topic: Sendable {
        var name: String
        var title: (de: String, en: String)
        var short: (de: String, en: String)
        var text: (de: String, en: String)

        func title(_ language: String) -> String { language == "de" ? title.de : title.en }
        func short(_ language: String) -> String { language == "de" ? short.de : short.en }
        func text(_ language: String) -> String { language == "de" ? text.de : text.en }
    }

    static let prefix = "cinevia://help/"
    static let k = Product.identifier

    static func uri(_ topic: String) -> String { prefix + topic }

    static func topic(_ name: String) -> Topic? { topics.first { $0.name == name } }

    /// `cinevia://help/pairing`, `cinevia://help/pairing?language=en` (also `lang=`); nil for a foreign URI.
    static func parse(_ uri: String) -> (topic: Topic, language: String?)? {
        guard uri.hasPrefix(prefix) else { return nil }
        let rest = uri.dropFirst(prefix.count)
        let parts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = parts.first, let t = topic(String(name)) else { return nil }
        var language: String?
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                guard kv.count == 2, kv[0] == "language" || kv[0] == "lang" else { continue }
                language = kv[1].lowercased().hasPrefix("en") ? "en" : "de"
            }
        }
        return (t, language)
    }

    static let topics: [Topic] = [installation, apps, pair, remoteAccess, discs, sources, converter, companionAudio, backup, moving,
                                  update, privacy]

    static let pair = Topic(
        name: "pairing",
        title: ("Geraet koppeln", "Pairing a device"),   // language-check: german-data
        short: ("Wo der sechsstellige Code steht und wie man ein Geraet freigibt", "Where the six-digit code appears and how to approve a device"),   // language-check: german-data
        text: (de: "# Geraet koppeln\n"   // language-check: german-data
                + "\n"
                + "Die Cinevia-App (Apple TV, iPhone, iPad, Mac) fragt nach einem **sechsstelligen Code**. Den zeigt der Server, "   // language-check: german-data
                + "nicht die App, fuenf Minuten lang mit dem Namen des Geraets. Drei Wege dorthin:\n"   // language-check: german-data
                + "\n"
                + "1. **Im Browser:** `https://<rechner>.local:8443/web/#/pairing`. Der Code steht gross da, dazu eine Kennung "   // language-check: german-data
                + "und der Knopf \"Freigeben\" (dann koppelt sich eine neuere App selbst). Die Seite braucht einen Browser mit "   // language-check: german-data
                + "Verwaltungsrecht; ist er nicht angemeldet: am Server `sudo \(k)-server web-link` und den Link (15 Minuten, "   // language-check: german-data
                + "einmal) oeffnen.\n"   // language-check: german-data
                + "2. **Am Server im Terminal:** `sudo \(k)-server pairing` zeigt Geraet, Code und Restzeit; "   // language-check: german-data
                + "`sudo \(k)-server pairing --wait` wartet auf ein Geraet; `sudo \(k)-server pairing confirm <code>` "   // language-check: german-data
                + "gibt frei, statt den Code einzutippen.\n"   // language-check: german-data
                + "3. **Per KI (MCP):** das Werkzeug `pending_pairings` nennt Code und Kennung. Es ist ab Werk aus, weil der "   // language-check: german-data
                + "Code zum Koppeln reicht; einschalten mit `\"mcpPairing\": true` in `/etc/\(k)/configuration.json` und "   // language-check: german-data
                + "`sudo systemctl restart \(k)-server`. Das Werkzeug `status` nennt ohne Code, ob ein Geraet wartet.\n"   // language-check: german-data
                + "\n"
                + "Vor dem Eintippen die **Kennung** am Geraet mit der am Server vergleichen. Ein Geraet, das du nicht kennst: "   // language-check: german-data
                + "nichts tun, die Anfrage verfaellt nach fuenf Minuten.\n"   // language-check: german-data
                + "\n"
                + "Findet die App den Server nicht: gleiches Netz? Im Container findet Bonjour ihn nur mit "   // language-check: german-data
                + "`network_mode: host`; sonst die Adresse in der App eingeben.",   // language-check: german-data
               en: """
            # Pairing a device

            The Cinevia app (Apple TV, iPhone, iPad, Mac) asks for a **six-digit code**. The server shows it, not the \
            app, for five minutes together with the device name. Three ways to get there:

            1. **In the browser:** `https://<host>.local:8443/web/#/pairing`. The code is shown in large digits, with an \
            identifier and an "Approve" button (a newer app then pairs by itself). The page needs a browser with \
            the manage permission; if it is not signed in, run `sudo \(k)-server web-link` on the server and open the \
            link (15 minutes, once).
            2. **On the server, in a terminal:** `sudo \(k)-server pairing` shows device, code and remaining time; \
            `sudo \(k)-server pairing --wait` waits for a device; `sudo \(k)-server pairing confirm <code>` \
            approves instead of typing the code.
            3. **Via AI (MCP):** the tool `pending_pairings` returns code and identifier. It is off by default because \
            the code is enough to pair; switch it on with `"mcpPairing": true` in `/etc/\(k)/configuration.json` and \
            `sudo systemctl restart \(k)-server`. The tool `status` tells, without the code, whether a device is waiting.

            Before typing the code, compare the **identifier** on the device with the one on the server. A device you do \
            not know: do nothing, the request expires after five minutes.

            If the app does not find the server: same network? In a container Bonjour only works with \
            `network_mode: host`; otherwise enter the address in the app.
            """))

    static let sources = Topic(
        name: "sources",
        title: ("Quellen (Ordner mit Filmen)", "Sources (folders with films)"),   // language-check: german-data
        short: ("Ordner mit Filmen waehlen, Rechte, Platten und Netzlaufwerke", "Choosing film folders, permissions, disks and network shares"),   // language-check: german-data
        text: (de: "# Quellen\n"   // language-check: german-data
                + "\n"
                + "Eine **Quelle** ist ein Ordner mit Filmen und Serien als Dateien: `.mkv`, `.mp4`, `.m2ts`, `.ts`, "   // language-check: german-data
                + "Disc-Abbilder `.iso`/`.img`, DVD- und Blu-ray-Ordner. Cinevia liest sie nur und aendert die Filme nie; neben "   // language-check: german-data
                + "die Dateien legt es kleine Sidecar-Dateien mit der Zuordnung.\n"   // language-check: german-data
                + "\n"
                + "- **Waehlen:** im Browser `https://<rechner>.local:8443/web/`, Abschnitt Quellen, Ordner waehlen. Bei der "   // language-check: german-data
                + "Installation geht auch `install.sh --source /srv/filme`. Angesteckte Platten haengt install.sh unter "   // language-check: german-data
                + "`/srv/\(k)/<Name>` ein.\n"   // language-check: german-data
                + "- **Netzlaufwerke** (NAS, SMB, NFS): am Rechner einhaengen (z. B. unter `/srv`), dann wie einen Ordner waehlen.\n"   // language-check: german-data
                + "- **Rechte:** der Dienstnutzer `\(k)` muss lesen koennen. Bleibt die Titelliste leer, nennt "   // language-check: german-data
                + "`sudo \(k)-server diagnose` (oder das MCP-Werkzeug `diagnose`) den Ordner, der nicht lesbar ist.\n"   // language-check: german-data
                + "- **Einlesen:** der Katalog fuellt sich im Hintergrund. Neu einlesen: MCP `scan_source`; was auf der "   // language-check: german-data
                + "Platte liegt: `list_source_content`; verwaiste Sidecars: `get_source_findings` und `clean_up_source`.\n"   // language-check: german-data
                + "- **Zuordnung:** jeder Titel hat den Status confirmed, suggestion oder open. Zu pruefen: "   // language-check: german-data
                + "`open_matches`, dann `check_title`, `set_match`, `confirm_match` (nur, wenn der Nutzer "   // language-check: german-data
                + "es will).",   // language-check: german-data
               en: """
            # Sources

            A **source** is a folder with films and series as files: `.mkv`, `.mp4`, `.m2ts`, `.ts`, disc images \
            `.iso`/`.img`, DVD and Blu-ray folders. Cinevia only reads them and never changes the films; next to the \
            files it writes small sidecar files with the match.

            - **Choosing:** in the browser at `https://<host>.local:8443/web/`, section Sources, pick a folder. At \
            installation `install.sh --source /srv/films` works too. install.sh mounts attached disks under \
            `/srv/\(k)/<name>`.
            - **Network shares** (NAS, SMB, NFS): mount them on the machine (e.g. below `/srv`), then choose them like \
            any folder.
            - **Permissions:** the service user `\(k)` must be able to read. If the title list stays empty, \
            `sudo \(k)-server diagnose` (or the MCP tool `diagnose`) names the folder it cannot read.
            - **Scanning:** the catalog fills in the background. Rescan: MCP `scan_source`; what is on the disk: \
            `list_source_content`; orphaned sidecars: `get_source_findings` and `clean_up_source`.
            - **Matching:** every title has the status confirmed, suggestion or open. To review: `open_matches`, \
            then `check_title`, `set_match`, `confirm_match` (only when the user wants it).
            """))

    static let companionAudio = Topic(
        name: "companion_audio",
        title: ("Begleitton (DTS und TrueHD fuer jedes Geraet)", "Companion audio (DTS and TrueHD for every device)"),   // language-check: german-data
        short: ("Tondatei in E-AC-3 neben Discs mit DTS oder TrueHD, einmal gerechnet vom Umwandler", "E-AC-3 audio file next to discs with DTS or TrueHD, computed once by the converter"),   // language-check: german-data
        text: (de: "# Begleitton\n"   // language-check: german-data
                + "\n"
                + "Viele Fernseher und das Apple TV spielen DTS, DTS-HD und TrueHD nicht. Hat eine Disc in einer Sprache nur "   // language-check: german-data
                + "solchen Ton, rechnet der **Umwandler** (`\(k)-converter`, braucht `ffmpeg`) einmal eine **Tondatei** in "   // language-check: german-data
                + "E-AC-3 (5.1 bleibt 5.1) und legt sie neben das Original. Das Bild wird nie kopiert, das Original bleibt "   // language-check: german-data
                + "unveraendert. Die App bekommt die Begleitton-Spur dann von selbst angeboten.\n"   // language-check: german-data
                + "\n"
                + "- **Fuer einen Titel:** MCP `create_job` mit `kind: convert_audio` und `parameter.companion_audio: true`.\n"   // language-check: german-data
                + "- **Fuer alle betroffenen Titel:** Einstellung `companion_audio_automatic` (MCP `set_settings`, Vorgabe "   // language-check: german-data
                + "aus). Der Server reiht dann je Fassung einen Auftrag ein, nicht waehrend ein Film laeuft.\n"   // language-check: german-data
                + "- **Stand:** `jobs_overview` (Abschnitt companion_audio: with, affected, waiting, running, error) oder "   // language-check: german-data
                + "`status`.\n"   // language-check: german-data
                + "- **Pruefung:** der Umwandler prueft jede Tondatei selbst (Anfang, Mitte, Ende, jeder Clip-Wechsel) und "   // language-check: german-data
                + "liefert nur ab, was besteht; daneben liegt `<Tondatei>.check.json`.\n"   // language-check: german-data
                + "- Aendert sich das Original, gilt die Tondatei als verwaist und bleibt liegen; mit `companion_audio_automatic` "   // language-check: german-data
                + "rechnet der Server neu.",   // language-check: german-data
               en: """
            # Companion audio

            Many TVs and the Apple TV do not play DTS, DTS-HD or TrueHD. When a disc carries only such audio in a \
            language, the **converter** (`\(k)-converter`, needs `ffmpeg`) computes an **audio file** in E-AC-3 once \
            (5.1 stays 5.1) and puts it next to the original. The picture is never copied and the original stays \
            untouched. The app is then offered the companion track automatically.

            - **For one title:** MCP `create_job` with `kind: convert_audio` and `parameter.companion_audio: true`.
            - **For all affected titles:** setting `companion_audio_automatic` (MCP `set_settings`, off by default). \
            The server then queues one job per variant, never while a film is playing.
            - **Status:** `jobs_overview` (section companion_audio: with, affected, waiting, running, error) or `status`.
            - **Check:** the converter checks every audio file itself (start, middle, end, every clip change) and only \
            delivers what passes; next to it lies `<audio file>.check.json`.
            - If the original changes, the audio file counts as orphaned and stays; with `companion_audio_automatic` the \
            server computes it again.
            """))

    static let backup = Topic(
        name: "backup",
        title: ("Sicherung und Wiederherstellen", "Backup and restore"),   // language-check: german-data
        short: ("Taegliche Sicherung auf die Platte, sichern und wiederherstellen von Hand", "Daily backup to the disk, manual backup and restore"),   // language-check: german-data
        text: (de: "# Sicherung\n"   // language-check: german-data
                + "\n"
                + "Der Server sichert sich **jede Nacht um 03:30** selbst auf die Platte (Ordner `.\(k)-backup`, versteckt; aeltere Installationen behalten ihren Ordner), "   // language-check: german-data
                + "sieben Staende bleiben. Darin: Katalog, Zugaenge (Tokens nur als Pruefsumme), gekoppelte Geraete, "   // language-check: german-data
                + "Fortschritt und Merkliste, Einstellungen, die gewaehlten Ordner und das Zertifikat (damit gekoppelte Geraete "   // language-check: german-data
                + "nach einer Wiederherstellung nicht neu koppeln muessen). Die Filme selbst sichert Cinevia nicht.\n"   // language-check: german-data
                + "\n"
                + "- **Uhrzeit** aendern oder ausschalten: im Browser unter Einstellungen, \"Sicherung taeglich\" (leer = aus), oder MCP `set_settings` mit `backup_daily` (null = aus).\n"   // language-check: german-data
                + "- **Von Hand:** `sudo -u \(k) \(k)-server backup --data /var/lib/\(k) --after <ordner> --keep 7`.\n"   // language-check: german-data
                + "- **Wiederherstellen:** Dienst anhalten (`sudo systemctl stop \(k)-server`), erst mit `--probe` pruefen, dann "   // language-check: german-data
                + "`sudo -u \(k) \(k)-server restore --data /var/lib/\(k) --from <ordner>`, Dienst starten. Jede "   // language-check: german-data
                + "Pruefsumme wird vorher geprueft; stimmt eine nicht, wird nichts eingespielt.\n"   // language-check: german-data
                + "- **Neuer Rechner oder neue Karte:** `sudo ./install-server.sh --restore` sucht die neueste Sicherung auf der "   // language-check: german-data
                + "angesteckten Platte und spielt sie ein.\n"   // language-check: german-data
                + "- Gegen den Ausfall der Platte hilft keine Sicherung auf ihr: den Sicherungsordner ab und zu auf eine "   // language-check: german-data
                + "zweite Platte kopieren. Die Sicherung wie einen Schluessel behandeln (sie enthaelt das Zertifikat).",   // language-check: german-data
               en: """
            # Backup

            The server backs itself up **every night at 03:30** to the disk (hidden folder `.\(k)-backup`; older installations keep their folder) and keeps \
            seven snapshots. They contain the catalog, access grants (tokens only as a checksum), paired devices, \
            progress and watchlist, settings, the chosen folders and the certificate (so paired devices need not pair \
            again after a restore). Cinevia does not back up the films themselves.

            - **Change the time** or switch it off: in the browser under Settings, "Daily backup" (empty = off), or MCP \
            `set_settings` with `backup_daily` (null = off).
            - **Manually:** `sudo -u \(k) \(k)-server backup --data /var/lib/\(k) --after <folder> --keep 7`.
            - **Restore:** stop the service (`sudo systemctl stop \(k)-server`), check with `--probe` first, then \
            `sudo -u \(k) \(k)-server restore --data /var/lib/\(k) --from <folder>`, start the service. Every \
            checksum is verified first; if one does not match, nothing is restored.
            - **New machine or new SD card:** `sudo ./install-server.sh --restore` looks for the newest backup on the attached disk \
            and restores it.
            - A backup on the same disk does not help if that disk fails: copy the backup folder to a second \
            disk now and then. Treat the backup like a key (it contains the certificate).
            """))

    static let update = Topic(
        name: "update",
        title: ("Aktualisieren", "Updating"),   // language-check: german-data
        short: ("Neue Fassungen pruefen und einspielen, signiert und mit Rueckfall", "Checking for and installing new releases, signed and with rollback"),   // language-check: german-data
        text: (de: "# Aktualisieren\n"   // language-check: german-data
                + "\n"
                + "Der Server sieht **einmal am Tag** (nachts) in seinem Kanal nach, ob es eine neuere Fassung gibt, und meldet "   // language-check: german-data
                + "sie: im Browser unter Server, Abschnitt Aktualisierung, und per MCP `check_update` (`now: true` "   // language-check: german-data
                + "sieht sofort nach). **Eingespielt wird nur auf Anfrage** mit dem Recht manage: Knopf im Browser oder MCP "   // language-check: german-data
                + "`install_update` (nur nach Ja des Nutzers; laeuft ein Film, wartet der Server oder fragt nach).\n"   // language-check: german-data
                + "\n"
                + "- Jede Fassung ist mit Ed25519 **signiert**; der Server prueft Signatur, Groesse und SHA-256, bevor er etwas "   // language-check: german-data
                + "einspielt. Antwortet die neue Fassung nicht, kommt die alte zurueck.\n"   // language-check: german-data
                + "- **Von Hand:** neues Archiv entpacken und `sudo ./update.sh`, oder das neuere `.deb` installieren. "   // language-check: german-data
                + "Zurueck: `sudo ./update.sh --rollback`.\n"   // language-check: german-data
                + "- **Kanal:** `updateChannel` in `/etc/\(k)/configuration.json`; `\"\"` schaltet die Pruefung ab.\n"   // language-check: german-data
                + "- Ein Server, der noch **Filmhort** heisst, aktualisiert sich nicht selbst auf Cinevia: einmal `install.sh` "   // language-check: german-data
                + "oder das `.deb`; Zugaenge, Kopplungen und Daten ziehen mit.",   // language-check: german-data
               en: """
            # Updating

            Once **a day** (at night) the server checks its channel for a newer release and reports it: in the browser \
            under Server, section Update, and via MCP `check_update` (`now: true` checks right away). \
            **Installing happens only on request** with the permission manage: button in the browser or MCP \
            `install_update` (only after the user says yes; while a film is playing the server waits or asks).

            - Every release is **signed** with Ed25519; the server checks signature, size and SHA-256 before installing \
            anything. If the new release does not answer, the old one comes back.
            - **Manually:** unpack the new archive and run `sudo ./update.sh`, or install the newer `.deb`. Back: \
            `sudo ./update.sh --rollback`.
            - **Channel:** `updateChannel` in `/etc/\(k)/configuration.json`; `""` switches the check off.
            - A server from before the rename to **Cinevia** does not update itself to it: run `install.sh` or the `.deb` once; \
            access grants, pairings and data move over.
            """))

    static let privacy = Topic(
        name: "privacy",
        title: ("Datenschutz: was den Rechner verlaesst", "Privacy: what leaves the machine"),   // language-check: german-data
        short: ("Alles bleibt im Heimnetz; die wenigen Verbindungen nach aussen und wie man sie abschaltet", "Everything stays at home; the few outgoing connections and how to switch them off"),   // language-check: german-data
        text: (de: "# Datenschutz\n"   // language-check: german-data
                + "\n"
                + "Cinevia laeuft auf deinem Rechner im Heimnetz. Katalog, Fortschritt, Merkliste, Zugaenge und Geraete liegen "   // language-check: german-data
                + "nur dort. **Keine Telemetrie**, kein Konto, keine Lizenzpruefung, kein Nach-Hause-Telefonieren.\n"   // language-check: german-data
                + "\n"
                + "Verbindungen nach aussen gibt es nur diese:\n"   // language-check: german-data
                + "\n"
                + "- **Abgleich** der Titel mit Wikidata (und TMDB, wenn du einen eigenen Schluessel eintraegst). Gesendet werden "   // language-check: german-data
                + "Suchbegriffe wie Titel und Jahr, keine Dateien. Abschalten: `\"lookup\": false` in "   // language-check: german-data
                + "`/etc/\(k)/configuration.json`.\n"   // language-check: german-data
                + "- **Aktualisierung:** einmal am Tag liest der Server die Freigabeliste seines Kanals "   // language-check: german-data
                + "(`updateChannel`; `\"\"` schaltet ab). Eingespielt wird nur auf Anfrage.\n"   // language-check: german-data
                + "- **Zugriff testen** (nur, wenn du den Zugriff aus dem Internet einrichtest und den Knopf drueckst): ein Dienst der "   // language-check: german-data
                + "Cinevia-Macher prueft von aussen die Verbindung und erfaehrt Adresse, Port und oeffentlichen Schluessel. "   // language-check: german-data
                + "Abschalten: `\"awayCheck\": \"\"`.\n"   // language-check: german-data
                + "\n"
                + "Von aussen erreichbar ist der Server nur, wenn du den Zugriff aus dem Internet einschaltest (Thema remote_access, ab Werk aus).\n"   // language-check: german-data
                + "\n"
                + "Fuer KI-Assistenten (MCP): Werkzeuge sehen nur, was das Token darf (read, maintain, manage). `status`, "   // language-check: german-data
                + "`diagnose` und `create_report` geben keine Tokens, Schluessel oder Kopplungscodes heraus; der "   // language-check: german-data
                + "Fehlerbericht kuerzt ausserdem Nutzernamen in Pfaden, den Rechnernamen und IP-Adressen. Einen Bericht "   // language-check: german-data
                + "reichst nur du selbst ein. Kopplungscodes per MCP sind ab Werk aus (`mcpPairing`). Was ueber MCP geaendert "   // language-check: german-data
                + "wird, steht im Audit des Servers.\n"   // language-check: german-data
                + "\n"
                + "Was dein KI-Assistent mit den Antworten macht, entscheidet sein Anbieter; die Daten verlassen den Server nur "   // language-check: german-data
                + "ueber die Verbindung, die du ihm gibst.",   // language-check: german-data
               en: """
            # Privacy

            Cinevia runs on your machine in your home network. Catalog, progress, watchlist, access grants and devices \
            are stored only there. **No telemetry**, no account, no license check, no phoning home.

            These are the only outgoing connections:

            - **Lookup** of titles with Wikidata (and TMDB if you enter your own key). It sends search terms such as title \
            and year, never files. Switch off: `"lookup": false` in `/etc/\(k)/configuration.json`.
            - **Updates:** once a day the server reads the release list of its channel (`updateChannel`; `""` \
            switches it off). Installing happens only on request.
            - **Test access** (only when you set up access from the internet and press the button): a service run by the \
            makers of Cinevia checks the connection from outside and learns address, port and public key. Switch off: \
            `"awayCheck": ""`.

            The server can only be reached from outside if you switch on access from the internet (topic remote_access, \
            off by default).

            For AI assistants (MCP): tools only see what the token allows (read, maintain, manage). `status`, \
            `diagnose` and `create_report` never return tokens, keys or pairing codes; the bug report also shortens \
            user names in paths, the host name and IP addresses. Only you submit a report. Pairing codes via MCP are off \
            by default (`mcpPairing`). Changes made via MCP are recorded in the server's audit log.

            What your AI assistant does with the answers is up to its provider; the data only leaves the server through \
            the connection you give it.
            """))
}
