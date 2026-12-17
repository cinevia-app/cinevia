/// Hilfetexte fuer MCP (Auftrag 87): Ressourcen `cinevia://hilfe/{thema}` und die Prompts `cinevia_einfuehrung` und
/// `cinevia_fehlersuche`. Kurzfassungen aus docs/installation.md (de) bzw. installation.en.md (en) und docs/betrieb.md;
/// `HilfeTests` prueft, dass die genannten Befehle und Einstellungen dort auch stehen. Ohne Geheimnisse.
enum Hilfe {
    struct Thema: Sendable {
        var name: String
        var titel: (de: String, en: String)
        var kurz: (de: String, en: String)
        var text: (de: String, en: String)

        func titel(_ sprache: String) -> String { sprache == "en" ? titel.en : titel.de }
        func kurz(_ sprache: String) -> String { sprache == "en" ? kurz.en : kurz.de }
        func text(_ sprache: String) -> String { sprache == "en" ? text.en : text.de }
    }

    static let praefix = "cinevia://hilfe/"
    static let k = Produkt.kennung

    static func uri(_ thema: String) -> String { praefix + thema }

    static func thema(_ name: String) -> Thema? { themen.first { $0.name == name } }

    /// `cinevia://hilfe/koppeln`, `cinevia://hilfe/koppeln?sprache=en` (auch `lang=`); nil bei fremder URI.
    static func zerlege(_ uri: String) -> (thema: Thema, sprache: String?)? {
        guard uri.hasPrefix(praefix) else { return nil }
        let rest = uri.dropFirst(praefix.count)
        let teile = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = teile.first, let t = thema(String(name)) else { return nil }
        var sprache: String?
        if teile.count == 2 {
            for paar in teile[1].split(separator: "&") {
                let kv = paar.split(separator: "=", maxSplits: 1)
                guard kv.count == 2, kv[0] == "sprache" || kv[0] == "lang" else { continue }
                sprache = kv[1].lowercased().hasPrefix("en") ? "en" : "de"
            }
        }
        return (t, sprache)
    }

    static let themen: [Thema] = [koppeln, quellen, begleitton, sicherung, aktualisierung, datenschutz]

    static let koppeln = Thema(
        name: "koppeln",
        titel: ("Geraet koppeln", "Pairing a device"),
        kurz: ("Wo der sechsstellige Code steht und wie man ein Geraet freigibt", "Where the six-digit code appears and how to approve a device"),
        text: ("""
            # Geraet koppeln

            Die Cinevia-App (Apple TV, iPhone, iPad, Mac) fragt nach einem **sechsstelligen Code**. Den zeigt der Server, \
            nicht die App, fuenf Minuten lang mit dem Namen des Geraets. Drei Wege dorthin:

            1. **Im Browser:** `https://<rechner>.local:8443/web/#/kopplung`. Der Code steht gross da, dazu eine Kennung \
            und der Knopf "Freigeben" (dann koppelt sich eine neuere App selbst). Die Seite braucht einen Browser mit \
            Verwaltungsrecht; ist er nicht angemeldet: am Server `sudo \(k)-server web-link` und den Link (15 Minuten, \
            einmal) oeffnen.
            2. **Am Server im Terminal:** `sudo \(k)-server kopplung` zeigt Geraet, Code und Restzeit; \
            `sudo \(k)-server kopplung --warten` wartet auf ein Geraet; `sudo \(k)-server kopplung bestaetigen <code>` \
            gibt frei, statt den Code einzutippen.
            3. **Per KI (MCP):** das Werkzeug `kopplungen_wartend` nennt Code und Kennung. Es ist ab Werk aus, weil der \
            Code zum Koppeln reicht; einschalten mit `"mcpKopplung": true` in `/etc/\(k)/konfiguration.json` und \
            `sudo systemctl restart \(k)-server`. Das Werkzeug `zustand` nennt ohne Code, ob ein Geraet wartet.

            Vor dem Eintippen die **Kennung** am Geraet mit der am Server vergleichen. Ein Geraet, das du nicht kennst: \
            nichts tun, die Anfrage verfaellt nach fuenf Minuten.

            Findet die App den Server nicht: gleiches Netz? Im Container findet Bonjour ihn nur mit \
            `network_mode: host`; sonst die Adresse in der App eingeben.
            """, """
            # Pairing a device

            The Cinevia app (Apple TV, iPhone, iPad, Mac) asks for a **six-digit code**. The server shows it, not the \
            app, for five minutes together with the device name. Three ways to get there:

            1. **In the browser:** `https://<host>.local:8443/web/#/kopplung`. The code is shown in large digits, with an \
            identifier and an "Approve" button (a newer app then pairs by itself). The page needs a browser with \
            administration rights; if it is not signed in, run `sudo \(k)-server web-link` on the server and open the \
            link (15 minutes, once).
            2. **On the server, in a terminal:** `sudo \(k)-server kopplung` shows device, code and remaining time; \
            `sudo \(k)-server kopplung --warten` waits for a device; `sudo \(k)-server kopplung bestaetigen <code>` \
            approves instead of typing the code.
            3. **Via AI (MCP):** the tool `kopplungen_wartend` returns code and identifier. It is off by default because \
            the code is enough to pair; switch it on with `"mcpKopplung": true` in `/etc/\(k)/konfiguration.json` and \
            `sudo systemctl restart \(k)-server`. The tool `zustand` tells, without the code, whether a device is waiting.

            Before typing the code, compare the **identifier** on the device with the one on the server. A device you do \
            not know: do nothing, the request expires after five minutes.

            If the app does not find the server: same network? In a container Bonjour only works with \
            `network_mode: host`; otherwise enter the address in the app.
            """))

    static let quellen = Thema(
        name: "quellen",
        titel: ("Quellen (Ordner mit Filmen)", "Sources (folders with films)"),
        kurz: ("Ordner mit Filmen waehlen, Rechte, Platten und Netzlaufwerke", "Choosing film folders, permissions, disks and network shares"),
        text: ("""
            # Quellen

            Eine **Quelle** ist ein Ordner mit Filmen und Serien als Dateien: `.mkv`, `.mp4`, `.m2ts`, `.ts`, \
            Disc-Abbilder `.iso`/`.img`, DVD- und Blu-ray-Ordner. Cinevia liest sie nur und aendert die Filme nie; neben \
            die Dateien legt es kleine Sidecar-Dateien mit der Zuordnung.

            - **Waehlen:** im Browser `https://<rechner>.local:8443/web/`, Abschnitt Quellen, Ordner waehlen. Bei der \
            Installation geht auch `install.sh --quelle /srv/filme`. Angesteckte Platten haengt install.sh unter \
            `/srv/\(k)/<Name>` ein.
            - **Netzlaufwerke** (NAS, SMB, NFS): am Rechner einhaengen (z. B. unter `/srv`), dann wie einen Ordner waehlen.
            - **Rechte:** der Dienstnutzer `\(k)` muss lesen koennen. Bleibt die Titelliste leer, nennt \
            `sudo \(k)-server diagnose` (oder das MCP-Werkzeug `diagnose`) den Ordner, der nicht lesbar ist.
            - **Einlesen:** der Katalog fuellt sich im Hintergrund. Neu einlesen: MCP `quelle_scannen`; was auf der \
            Platte liegt: `quelle_inhalt`; verwaiste Sidecars: `quelle_befunde` und `quelle_aufraeumen`.
            - **Zuordnung:** jeder Titel hat den Status bestaetigt, vorschlag oder offen. Zu pruefen: \
            `offene_zuordnungen`, dann `titel_pruefen`, `zuordnung_setzen`, `zuordnung_bestaetigen` (nur, wenn der Nutzer \
            es will).
            """, """
            # Sources

            A **source** is a folder with films and series as files: `.mkv`, `.mp4`, `.m2ts`, `.ts`, disc images \
            `.iso`/`.img`, DVD and Blu-ray folders. Cinevia only reads them and never changes the films; next to the \
            files it writes small sidecar files with the match.

            - **Choosing:** in the browser at `https://<host>.local:8443/web/`, section Sources, pick a folder. At \
            installation `install.sh --quelle /srv/films` works too. install.sh mounts attached disks under \
            `/srv/\(k)/<name>`.
            - **Network shares** (NAS, SMB, NFS): mount them on the machine (e.g. below `/srv`), then choose them like \
            any folder.
            - **Permissions:** the service user `\(k)` must be able to read. If the title list stays empty, \
            `sudo \(k)-server diagnose` (or the MCP tool `diagnose`) names the folder it cannot read.
            - **Scanning:** the catalogue fills in the background. Rescan: MCP `quelle_scannen`; what is on the disk: \
            `quelle_inhalt`; orphaned sidecars: `quelle_befunde` and `quelle_aufraeumen`.
            - **Matching:** every title has the status bestaetigt (confirmed), vorschlag (proposal) or offen (open). To \
            review: `offene_zuordnungen`, then `titel_pruefen`, `zuordnung_setzen`, `zuordnung_bestaetigen` (only when \
            the user wants it).
            """))

    static let begleitton = Thema(
        name: "begleitton",
        titel: ("Begleitton (DTS und TrueHD fuer jedes Geraet)", "Companion audio (DTS and TrueHD for every device)"),
        kurz: ("Tondatei in E-AC-3 neben Discs mit DTS oder TrueHD, einmal gerechnet vom Umwandler", "E-AC-3 audio file next to discs with DTS or TrueHD, computed once by the converter"),
        text: ("""
            # Begleitton

            Viele Fernseher und das Apple TV spielen DTS, DTS-HD und TrueHD nicht. Hat eine Disc in einer Sprache nur \
            solchen Ton, rechnet der **Umwandler** (`\(k)-umwandler`, braucht `ffmpeg`) einmal eine **Tondatei** in \
            E-AC-3 (5.1 bleibt 5.1) und legt sie neben das Original. Das Bild wird nie kopiert, das Original bleibt \
            unveraendert. Die App bekommt die Begleitton-Spur dann von selbst angeboten.

            - **Fuer einen Titel:** MCP `auftrag_anlegen` mit `art: ton_umwandeln` und `parameter.begleitton`.
            - **Fuer alle betroffenen Titel:** Einstellung `begleitton_automatisch` (MCP `einstellungen_setzen`, Vorgabe \
            aus). Der Server reiht dann je Fassung einen Auftrag ein, nicht waehrend ein Film laeuft.
            - **Stand:** `auftraege_uebersicht` (Abschnitt begleitton: mit, betroffen, wartet, laeuft, fehler) oder \
            `zustand`.
            - **Pruefung:** der Umwandler prueft jede Tondatei selbst (Anfang, Mitte, Ende, jeder Clip-Wechsel) und \
            liefert nur ab, was besteht; daneben liegt `<Tondatei>.pruefung.json`.
            - Aendert sich das Original, gilt die Tondatei als verwaist und bleibt liegen; mit `begleitton_automatisch` \
            rechnet der Server neu.
            """, """
            # Companion audio (Begleitton)

            Many TVs and the Apple TV do not play DTS, DTS-HD or TrueHD. When a disc carries only such audio in a \
            language, the **converter** (`\(k)-umwandler`, needs `ffmpeg`) computes an **audio file** in E-AC-3 once \
            (5.1 stays 5.1) and puts it next to the original. The picture is never copied and the original stays \
            untouched. The app is then offered the companion track automatically.

            - **For one title:** MCP `auftrag_anlegen` with `art: ton_umwandeln` and `parameter.begleitton`.
            - **For all affected titles:** setting `begleitton_automatisch` (MCP `einstellungen_setzen`, off by default). \
            The server then queues one job per version, never while a film is playing.
            - **Status:** `auftraege_uebersicht` (section begleitton: mit, betroffen, wartet, laeuft, fehler) or `zustand`.
            - **Check:** the converter checks every audio file itself (start, middle, end, every clip change) and only \
            delivers what passes; next to it lies `<audio file>.pruefung.json`.
            - If the original changes, the audio file counts as orphaned and stays; with `begleitton_automatisch` the \
            server computes it again.
            """))

    static let sicherung = Thema(
        name: "sicherung",
        titel: ("Sicherung und Wiederherstellen", "Backup and restore"),
        kurz: ("Taegliche Sicherung auf die Platte, sichern und wiederherstellen von Hand", "Daily backup to the disk, manual backup and restore"),
        text: ("""
            # Sicherung

            Der Server sichert sich **jede Nacht um 03:30** selbst auf die Platte (Ordner `.\(k)-sicherung`, versteckt), \
            sieben Staende bleiben. Darin: Katalog, Zugaenge (Tokens nur als Pruefsumme), gekoppelte Geraete, \
            Fortschritt und Merkliste, Einstellungen, die gewaehlten Ordner und das Zertifikat (damit gekoppelte Geraete \
            nach einer Wiederherstellung nicht neu koppeln muessen). Die Filme selbst sichert Cinevia nicht.

            - **Uhrzeit** aendern oder ausschalten: im Browser unter Einstellungen, "Sicherung taeglich" (leer = aus).
            - **Von Hand:** `sudo -u \(k) \(k)-server sichern --daten /var/lib/\(k) --nach <ordner> --behalten 7`.
            - **Wiederherstellen:** Dienst anhalten (`sudo systemctl stop \(k)-server`), erst mit `--probe` pruefen, dann \
            `sudo -u \(k) \(k)-server wiederherstellen --daten /var/lib/\(k) --von <ordner>`, Dienst starten. Jede \
            Pruefsumme wird vorher geprueft; stimmt eine nicht, wird nichts eingespielt.
            - **Neuer Rechner oder neue Karte:** `sudo ./installieren.sh` sucht die neueste Sicherung auf der \
            angesteckten Platte und spielt sie ein.
            - Gegen den Ausfall der Platte hilft keine Sicherung auf ihr: den Ordner `.\(k)-sicherung` ab und zu auf eine \
            zweite Platte kopieren. Die Sicherung wie einen Schluessel behandeln (sie enthaelt das Zertifikat).
            """, """
            # Backup

            The server backs itself up **every night at 03:30** to the disk (hidden folder `.\(k)-sicherung`) and keeps \
            seven states. They contain the catalogue, accesses (tokens only as a checksum), paired devices, progress and \
            watchlist, settings, the chosen folders and the certificate (so paired devices need not pair again after a \
            restore). Cinevia does not back up the films themselves.

            - **Change the time** or switch it off: in the browser under Settings, "Sicherung taeglich" (empty = off).
            - **Manually:** `sudo -u \(k) \(k)-server sichern --daten /var/lib/\(k) --nach <folder> --behalten 7`.
            - **Restore:** stop the service (`sudo systemctl stop \(k)-server`), check with `--probe` first, then \
            `sudo -u \(k) \(k)-server wiederherstellen --daten /var/lib/\(k) --von <folder>`, start the service. Every \
            checksum is verified first; if one does not match, nothing is restored.
            - **New machine or new SD card:** `sudo ./installieren.sh` looks for the newest backup on the attached disk \
            and restores it.
            - A backup on the same disk does not help if that disk fails: copy the folder `.\(k)-sicherung` to a second \
            disk now and then. Treat the backup like a key (it contains the certificate).
            """))

    static let aktualisierung = Thema(
        name: "aktualisierung",
        titel: ("Aktualisieren", "Updating"),
        kurz: ("Neue Fassungen pruefen und einspielen, signiert und mit Rueckfall", "Checking for and installing new releases, signed and with rollback"),
        text: ("""
            # Aktualisieren

            Der Server sieht **einmal am Tag** (nachts) in seinem Kanal nach, ob es eine neuere Fassung gibt, und meldet \
            sie: im Browser unter Server, Abschnitt Aktualisierung, und per MCP `aktualisierung_pruefen` (`jetzt: true` \
            sieht sofort nach). **Eingespielt wird nur auf Anfrage** mit dem Recht verwalten: Knopf im Browser oder MCP \
            `aktualisierung_einspielen` (nur nach Ja des Nutzers; laeuft ein Film, wartet der Server oder fragt nach).

            - Jede Fassung ist mit Ed25519 **signiert**; der Server prueft Signatur, Groesse und SHA-256, bevor er etwas \
            einspielt. Antwortet die neue Fassung nicht, kommt die alte zurueck.
            - **Von Hand:** neues Archiv entpacken und `sudo ./aktualisieren.sh`, oder das neuere `.deb` installieren. \
            Zurueck: `sudo ./aktualisieren.sh --zurueck`.
            - **Kanal:** `aktualisierungKanal` in `/etc/\(k)/konfiguration.json`; `""` schaltet die Pruefung ab.
            - Ein Server, der noch **Filmhort** heisst, aktualisiert sich nicht selbst auf Cinevia: einmal `install.sh` \
            oder das `.deb`; Zugaenge, Kopplungen und Daten ziehen mit.
            """, """
            # Updating

            Once **a day** (at night) the server checks its channel for a newer release and reports it: in the browser \
            under Server, section Update, and via MCP `aktualisierung_pruefen` (`jetzt: true` checks right away). \
            **Installing happens only on request** with the right verwalten: button in the browser or MCP \
            `aktualisierung_einspielen` (only after the user says yes; while a film is playing the server waits or asks).

            - Every release is **signed** with Ed25519; the server checks signature, size and SHA-256 before installing \
            anything. If the new release does not answer, the old one comes back.
            - **Manually:** unpack the new archive and run `sudo ./aktualisieren.sh`, or install the newer `.deb`. Back: \
            `sudo ./aktualisieren.sh --zurueck`.
            - **Channel:** `aktualisierungKanal` in `/etc/\(k)/konfiguration.json`; `""` switches the check off.
            - A server still called **Filmhort** does not update itself to Cinevia: run `install.sh` or the `.deb` once; \
            accesses, pairings and data move over.
            """))

    static let datenschutz = Thema(
        name: "datenschutz",
        titel: ("Datenschutz: was den Rechner verlaesst", "Privacy: what leaves the machine"),
        kurz: ("Alles bleibt im Heimnetz; die wenigen Verbindungen nach aussen und wie man sie abschaltet", "Everything stays at home; the few outgoing connections and how to switch them off"),
        text: ("""
            # Datenschutz

            Cinevia laeuft auf deinem Rechner im Heimnetz. Katalog, Fortschritt, Merkliste, Zugaenge und Geraete liegen \
            nur dort. **Keine Telemetrie**, kein Konto, keine Lizenzpruefung, kein Nach-Hause-Telefonieren.

            Verbindungen nach aussen gibt es nur diese:

            - **Abgleich** der Titel mit Wikidata (und TMDB, wenn du einen eigenen Schluessel eintraegst). Gesendet werden \
            Suchbegriffe wie Titel und Jahr, keine Dateien. Abschalten: `"abgleich": false` in \
            `/etc/\(k)/konfiguration.json`.
            - **Aktualisierung:** einmal am Tag liest der Server die Freigabeliste seines Kanals \
            (`aktualisierungKanal`; `""` schaltet ab). Eingespielt wird nur auf Anfrage.

            Fuer KI-Assistenten (MCP): Werkzeuge sehen nur, was das Token darf (lesen, pflegen, verwalten). `zustand`, \
            `diagnose` und `bericht_erstellen` geben keine Tokens, Schluessel oder Kopplungscodes heraus; der \
            Fehlerbericht kuerzt ausserdem Nutzernamen in Pfaden, den Rechnernamen und IP-Adressen. Einen Bericht \
            reichst nur du selbst ein. Kopplungscodes per MCP sind ab Werk aus (`mcpKopplung`). Was ueber MCP geaendert \
            wird, steht im Audit des Servers.

            Was dein KI-Assistent mit den Antworten macht, entscheidet sein Anbieter; die Daten verlassen den Server nur \
            ueber die Verbindung, die du ihm gibst.
            """, """
            # Privacy

            Cinevia runs on your machine in your home network. Catalogue, progress, watchlist, accesses and devices are \
            stored only there. **No telemetry**, no account, no licence check, no phoning home.

            These are the only outgoing connections:

            - **Matching** titles with Wikidata (and TMDB if you enter your own key). It sends search terms such as title \
            and year, never files. Switch off: `"abgleich": false` in `/etc/\(k)/konfiguration.json`.
            - **Updates:** once a day the server reads the release list of its channel (`aktualisierungKanal`; `""` \
            switches it off). Installing happens only on request.

            For AI assistants (MCP): tools only see what the token allows (lesen, pflegen, verwalten). `zustand`, \
            `diagnose` and `bericht_erstellen` never return tokens, keys or pairing codes; the bug report also shortens \
            user names in paths, the host name and IP addresses. Only you submit a report. Pairing codes via MCP are off \
            by default (`mcpKopplung`). Changes made via MCP are recorded in the server's audit log.

            What your AI assistant does with the answers is up to its provider; the data only leaves the server through \
            the connection you give it.
            """))
}
