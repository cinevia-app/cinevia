import FilmhortProtokoll
import ArgumentParser
import FilmhortKern
import Dispatch
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

@main
struct Hauptbefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "\(Produkt.kennung)-server",
        abstract: "\(Produkt.name): offener Mediathek-Server (Katalog, API, Auslieferung per HTTP Range).",
        version: Produkt.version,
        subcommands: [Starten.self, TokenBefehl.self, ExportBefehl.self, ImportBefehl.self, NachzugBefehl.self, SichernBefehl.self, WiederherstellenBefehl.self,
                      AbbildBefehl.self, Messen.self, HLSMessen.self, GesundheitBefehl.self, AktualisierungBefehl.self, UntertitelBefehl.self, DiagnoseBefehl.self,
                      KopplungBefehl.self, WebLinkBefehl.self],
        defaultSubcommand: Starten.self
    )
}

struct Starten: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "starten", abstract: "Server starten (Standard).")

    @Option(name: .customLong("quelle"), help: "Ordner mit Filmen; mehrfach angebbar. Ersetzt die Quellen aus der Datei.")
    var quellen: [String] = []
    @Option(help: "Adresse, an die der Server bindet (Standard :: = alle).") var adresse: String?
    @Option(help: "TCP-Port (Standard 8443).") var port: Int?
    @Option(help: "Datenverzeichnis (Katalog, Zertifikat, konfiguration.json).") var daten: String?
    @Option(help: "Konfigurationsdatei (Standard <daten>/konfiguration.json).") var konfiguration: String?
    @Flag(help: "Ohne TLS (nur zum Testen im eigenen Netz).") var ohneTls = false
    @Flag(help: "Nicht per Bonjour ankuendigen.") var ohneBonjour = false
    @Option(help: "Eigenes Zertifikat (PEM) statt des selbst signierten.") var zertifikat: String?
    @Option(help: "Schluessel zum eigenen Zertifikat (PEM).") var schluessel: String?
    @Option(help: "Vorauslesen je Stream in MiB.") var vorauslesenMib: Int?
    @Option(help: "Log-Stufe: trace, debug, info, notice, warning, error.") var logStufe: String?
    @Option(help: "Anzeigename in /server (Standard: Rechnername).") var name: String?

    func run() async throws {
        // Zeilenweise ausgeben, auch in eine Datei oder an journald (sonst haengt der Fingerabdruck im Puffer).
        Standardausgabe.zeilenweise()
        let datenverzeichnis = Posix.absolut(daten ?? Konfiguration.standardDatenverzeichnis())
        // Vor dem Anlegen: der alte Stand (/var/lib/filmhort, ~/.filmhort) zieht in den neuen Standardordner (Umzug.swift)
        let umzug = Umzug.vorStart(datenverzeichnis)
        try Zertifikat.legeVerzeichnisAn(datenverzeichnis)
        // Ein Server je Datenverzeichnis; `wiederherstellen` prueft dieselbe Sperre. Der Deskriptor bleibt
        // bis zum Prozessende offen.
        guard Sicherung.sperren(datenverzeichnis) != nil else {
            throw Sicherung.Fehler.kein("Ein anderer Server laeuft schon mit \(datenverzeichnis) (Sperre \(Sicherung.sperrdatei))")
        }
        let dateipfad = Konfiguration.mitAltemOrt(konfiguration.map(Posix.absolut) ?? datenverzeichnis + "/" + Konfiguration.dateiname)
        var k = try Konfiguration.lesen(dateipfad) ?? Konfiguration()
        if !quellen.isEmpty { k.quellen = quellen }
        k.quellen = k.quellen.map(Posix.absolut)
        if let adresse { k.adresse = adresse }
        if let port { k.port = port }
        if ohneTls { k.tls = false }
        if ohneBonjour { k.bonjour = false }
        if let zertifikat { k.zertifikat = Posix.absolut(zertifikat) }
        if let schluessel { k.schluessel = Posix.absolut(schluessel) }
        if let vorauslesenMib { k.vorauslesenMiB = vorauslesenMib }
        if let logStufe { k.logStufe = logStufe }
        if let name { k.name = name }
        try k.pruefen()

        let stufe = Logger.Level(rawValue: k.logStufe) ?? .info
        let journal = JournalLogHandler.aktiv
        LoggingSystem.bootstrap { name in
            if journal { return JournalLogHandler(label: name, logLevel: stufe) }
            var h = StreamLogHandler.standardError(label: name)
            h.logLevel = stufe
            return ZaehlenderLogHandler(h, label: name)   // zaehlt nur die Bytes (filmhort_schreib_bytes_total{ziel="log"})
        }
        let logger = Logger(label: Produkt.kennung)
        logger.info("\(Produkt.name) \(Produkt.version), Daten in \(datenverzeichnis)")
        if let umzug { logger.notice("\(umzug)") }
        if Probe.aktiv { logger.warning("Probe-Bau (FREIGABE_PROBE): Schluessel, Plattform und Version koennen aus der Umgebung kommen; nie ausliefern") }
        // Quellen aus der Konfiguration und aus `POST /quellen` (quellen.json im Datenverzeichnis)
        let quellenverwaltung = Quellenverwaltung(konfiguriert: k.quellen, datenverzeichnis: datenverzeichnis)
        if quellenverwaltung.pfade.isEmpty {
            logger.notice("Noch keine Quelle: im Browser unter /web/ einrichten (oder --quelle <ordner>)")
        }

        let katalog = try Katalog(pfad: datenverzeichnis + "/katalog.sqlite")
        katalog.logger = logger
        katalog.sidecarsAn = k.sidecars
        katalog.zweiterBlickSekunden = 2
        katalog.doppelReparaturAn = k.doppelReparatur
        katalog.doppelReparaturProbe = k.doppelReparaturProbe
        // Reparatur schon mit dem alten Stand gelaufen: fremde Technik weg (nur der Katalog; die Sidecars neben den
        // fehlenden Dateien bleiben, bis sich ihre Titel aendern, sonst gingen die Laufzeiten der alten verloren)
        do { try katalog.fremdeTechnikNachziehen() } catch { logger.warning("Reparatur falscher Doppel nachziehen: \(error)") }
        katalog.linksNachAussen = k.linksNachAussen
        katalog.linkGesperrt = quellenverwaltung.gesperrt
        katalog.umwandlungNachtfenster = k.umwandlungNachtfenster.flatMap(Nachtfenster.init)
        katalog.untertitelSprachen = k.untertitelSprachen.compactMap(Sprachcode.normalisiere)
        katalog.umwandlungReihenfolge = k.umwandlungReihenfolge
        if let b = Teilkonfiguration.bestandsliste(k) {
            do {
                katalog.bestand = try Zuordnung.Bestand.lesen(text: try Zertifikat.liesText(b))
                logger.info("Bestandsliste \(b): \(katalog.bestand?.eintraege.count ?? 0) Eintraege")
            } catch { logger.warning("Bestandsliste \(b) nicht gelesen: \(error)") }
        }
        let ereignisse = Ereignisse()
        katalog.ereignisse = ereignisse
        let quellen = quellenverwaltung.quellen
        // Erstes Einlesen: mit leerem Katalog vor dem Lauschen (sonst saehen Clients einen leeren
        // Server), sonst danach im Hintergrund. Befund am Pi (Server-Sitzung 17): unter Last und mit
        // Neulesen der Technik dauerte das Einlesen vor dem Lauschen 60 s, so lange war der Server weg.
        katalog.quellenSetzen(quellen)
        // Lesen im Hintergrund zaehlen ab dem ersten Einlesen; bremsen erst, wenn es Streams gibt (unten). Gelesen wird
        // auf Threads mit niedriger Prioritaet (Server-Sitzung 43, Hintergrund.swift)
        let hintergrund = Hintergrund.gemeinsam
        logger.info("Hintergrund: \(hintergrund.beschreibung)")
        katalog.lesebremse = Lesebremse(hintergrund: hintergrund)
        // Scans aus einem frueheren Lauf sind mit ihm geendet
        try katalog.offeneScansBeenden(jetzt: Posix.jetzt)
        // Umwandler-Ergebnisse, die vor einem Ausfall umbenannt, aber nicht eingetragen wurden (vor dem Einlesen)
        await katalog.ergebnisseNachholen(jetzt: Posix.jetzt)
        let spaeterEinlesen = try katalog.dateienAnzahl() > 0
        // Selbstschutz: Platz im Datenordner und bei den Sicherungen (docs/server.md "Selbstschutz")
        let sicherungOrdner = k.sicherungOrdner.map(Posix.absolut) ?? datenverzeichnis + "/sicherungen"
        let platzwache = Platzwache(ordner: [.init(pfad: datenverzeichnis, grund: .platzKnapp), .init(pfad: sicherungOrdner, grund: .sicherungPlatzKnapp)],
                                    mindestens: Int64(k.platzMindestensMb) << 20)
        for w in platzwache.pruefen() { logger.error("\(platzwache.meldung(w))") }
        let erstesEinlesen: @Sendable () async -> Void = {
            guard !platzwache.istKnapp(.platzKnapp) else { logger.error("Einlesen ausgelassen: Platz knapp im Datenordner"); return }
            let start = Anfragegrenze.uhr()
            do {
                let e = try await katalog.einlesen(quellenverwaltung.quellen)
                logger.info("Katalog: \(e.gesamt) Dateien (\(e.neu) neu, \(e.geaendert) geaendert, \(e.entfernt) entfernt, Technik von \(e.technikGelesen) gelesen), \(e.titelNeu) Titel neu, \(e.titelEntfernt) entfernt, davon \(e.zusammengefuehrt) in gleichen Filmen aufgegangen, \(Int(Anfragegrenze.uhr() - start)) s")
            } catch { logger.error("Einlesen: \(error)") }
            do { try await katalog.zuordnungNachziehen() } catch { logger.error("Zuordnung: \(error)") }
        }
        if !spaeterEinlesen { await erstesEinlesen() }

        let zugang = try Zugang(pfad: datenverzeichnis + "/zugang.sqlite")
        // Listen gehoeren Profilen; Eintraege von Profilen, die es nicht mehr gibt, entfernen
        let konten = Set(try katalog.profile().map(\.konto))
        if let n = try? katalog.listenBehalten(konten: konten), n > 0 { logger.info("Listen: \(n) Eintraege entfernter Profile entfernt") }
        let offen = try !zugang.eingerichtet(jetzt: Posix.jetzt)

        var tls: NIOSSLContextBox?
        var fingerabdruck: String?, schluesselFingerabdruck: String?
        if k.tls {
            let m = try Zertifikat.laden(verzeichnis: datenverzeichnis + "/tls", zertifikat: k.zertifikat,
                                         schluessel: k.schluessel, rechnername: Posix.rechnername)
            if m.neuErzeugt { logger.notice("Neues selbst signiertes Zertifikat erzeugt") }
            // Auf stdout, damit es auch ohne Log beim Koppeln sichtbar ist.
            print("TLS-Fingerabdruck (SHA-256): \(m.fingerabdruck)")
            print("Schluessel-Kennung (SPKI SHA-256): \(m.schluesselKennung)")
            fingerabdruck = m.fingerabdruck
            schluesselFingerabdruck = m.schluesselKennung
            tls = NIOSSLContextBox(kontext: try Server.tlsKontext(m))
            let eigenes = k.zertifikat != nil && k.schluessel != nil
            logger.info("TLS-Zertifikat gueltig bis \(Zeitformat.iso(m.gueltigBis))\(eigenes ? " (eigenes)" : "")")
            if let h = Zertifikat.ablaufHinweis(m, eigenes: eigenes) { h.fehler ? logger.error("\(h.text)") : logger.warning("\(h.text)") }
        }

        let gruppe = MultiThreadedEventLoopGroup.singleton
        let pool = NIOThreadPool(numberOfThreads: max(4, NIOCore.System.coreCount * 2))
        pool.start()
        let kopplungen = Kopplungen()
        var dienste = Dienste(katalog: katalog, zugang: zugang, kopplungen: kopplungen, pool: pool, logger: logger,
                              blockgroesse: k.blockKiB * 1024, vorauslesen: k.vorauslesenMiB * 1024 * 1024,
                              name: k.name ?? Posix.rechnername, fingerabdruck: fingerabdruck,
                              schluesselFingerabdruck: schluesselFingerabdruck, pairingOffen: k.pairingOffen,
                              ereignisse: ereignisse)
        dienste.cors = Cors(urspruenge: k.corsUrspruenge)
        // Fuer `kopplung` und `web-link` an der Kommandozeile (Ortsschluessel.swift), bei jedem Start neu
        do {
            dienste.ortsschluessel = try Ortsschluessel.anlegen(datenverzeichnis, adresse: Ortsschluessel.adresse(tls: k.tls, rechner: k.adresse, port: k.port))
        } catch {
            logger.warning("Schluessel fuer die Kommandozeile nicht geschrieben (\(error)); kopplung und web-link gehen dann nicht")
        }
        // Bilduntertitel aus Abbildern und Transportstroemen (Durchlauf einmal, dann von der Platte)
        dienste.untertitel = Untertitel.Ablage(ordner: datenverzeichnis + "/untertitel")
        let messwerte = dienste.messwerte
        if !spaeterEinlesen { messwerte.katalogIstBereit() }
        // Nach den Argumenten: einstellungen.json (PATCH /einstellungen) geht vor konfiguration.json
        let einstellungen = Einstellungsablage(konfiguration: k, ausDatei: Konfiguration.schluessel(dateipfad),
                                               pfad: datenverzeichnis + "/einstellungen.json", katalog: katalog,
                                               daten: datenverzeichnis)
        dienste.einstellungen = einstellungen
        if let o = einstellungen.sicherungZiel.ordner { platzwache.umlenken(.sicherungPlatzKnapp, nach: o) }
        if let w = Sicherung.vermerk(daten: datenverzeichnis) {
            einstellungen.sicherungWiederhergestellt.withLockedValue { $0 = w }
            logger.info("Wiederhergestellt am \(w.am) aus der Sicherung vom \(w.stand) (\(w.version))")
        }
        if let g = Sicherung.geprueftLesen(daten: datenverzeichnis) {
            einstellungen.sicherungGeprueft.withLockedValue { $0 = g }
            if g.ergebnis != SicherungGeprueft.ok { logger.warning("Letzte Pruefung der Sicherung (\(g.am), Stand \(g.stand)): \(g.befund ?? g.ergebnis)") }
        }
        dienste.quellenverwaltung = quellenverwaltung
        dienste.einrichtungSuchorte = k.einrichtungSuchorte
        let eAktuell = einstellungen.lesen()
        if eAktuell.herkunft.values.contains("api") {
            let text = AnfrageHandler.einstellungenText(eAktuell, eAktuell.herkunft.filter { $0.value == "api" }.keys.sorted())
            logger.info("Einstellungen aus einstellungen.json (gehen vor konfiguration.json): \(text)")
        }
        let streams = dienste
        katalog.lesebremse?.streamLaeuft { streams.streamLaeuft() }
        // Laeuft ein HLS-Stream an, ruht das Lesen im Hintergrund ganz (HLS/HLS+Anlauf.swift)
        let anlauf = dienste.anlauf
        katalog.lesebremse?.anlaufAktiv { anlauf.aktiv() }
        // Hohe Last durch andere Programme: Hintergrund staerker bremsen, Sicherung warten lassen
        dienste.lastdruck = Lastdruck.linux(kerne: NIOCore.System.coreCount) { s in
            let wie = Lastdruck.text(s, kerne: NIOCore.System.coreCount)
            if s.hoch { logger.notice("Last hoch durch andere Programme (\(wie)): Lesen im Hintergrund gebremst (ohne Stream 16 MiB/s, mit 2 MiB/s), Sicherung wartet") }
            else { logger.notice("Last wieder normal (\(wie)) nach \(Int(s.sekundenHoch)) s mit hoher Last seit dem Start") }
        }
        if let druck = dienste.lastdruck { katalog.lesebremse?.lastHoch { druck.hoch() } }
        let druckSicherung = dienste.lastdruck
        let lastHochSicherung: (@Sendable () -> Bool)? = if let druckSicherung { { druckSicherung.hoch() } } else { nil }
        Schreibzaehler.gemeinsam.datenverzeichnis(datenverzeichnis)
        dienste.audit = Audit(pfad: datenverzeichnis + "/audit.jsonl",
                              grenzen: Audit.Grenzen(tage: k.auditTage, bytes: Int64(k.auditMegabyte) << 20))
        katalog.audit = dienste.audit
        dienste.platzwache = platzwache
        // Lag die Marke noch da, endete der vorige Lauf ohne sauberes Ende (Absturz, Watchdog, Strom)
        if let alt = Absturzmarke.setzen(datenverzeichnis, jetzt: Posix.jetzt) {
            logger.warning("Der vorige Lauf (\(alt)) endete ohne sauberes Herunterfahren; Neustart")
            dienste.audit.schreiben("neustart_nach_absturz", von: "server", "voriger Lauf \(alt) ohne sauberes Ende")
            dienste.absturzVorher = true
        }
        dienste.tokenLaufzeit = k.tokenLaufzeitTage.map { Int64($0) * 86400 }
        if k.anfragenJeSekunde > 0 {
            dienste.anfragegrenze = Anfragegrenze(jeSekunde: k.anfragenJeSekunde, spitze: k.anfragenSpitze)
        }
        dienste.verbindungen = Verbindungen(jeClient: k.verbindungenJeClient, gesamt: k.verbindungenGesamt,
                                            leerlauf: k.leerlaufSekunden > 0 ? .seconds(Int64(k.leerlaufSekunden)) : nil)
        dienste.webOrdner = Web.ordner(konfiguriert: k.webOrdner, datenverzeichnis: datenverzeichnis,
                                       programm: CommandLine.arguments.first ?? "")
        if let w = dienste.webOrdner { logger.info("Web-Client unter /web/ aus \(w)") }
        else if let w = k.webOrdner { logger.warning("webOrdner \(w) ist kein Ordner, /web/ aus") }
        var abgleich: Abgleich?
        if k.abgleich {
            do {
                let ablage = try Ablage(verzeichnis: datenverzeichnis)
                if let kontakt = k.abgleichKontakt?.ohneRand(" "), !kontakt.isEmpty { Abruf.kontakt = kontakt }
                let a = Abgleich(ablage: ablage, tmdbSchluessel: einstellungen.tmdbSchluessel)
                abgleich = a
                dienste.ablage = ablage
                dienste.abgleich = a
                logger.info("Abgleich mit Wikidata\(a.tmdbSchluessel == nil ? "" : " und TMDB") an, User-Agent \(Abruf.kennung)")
                // TMDB ueber PATCH /einstellungen an oder aus (Server-Sitzung 65): gilt ab dem naechsten Abgleich
                einstellungen.beiTmdb.withLockedValue {
                    $0 = { s in
                        let vorher = a.tmdbSchluessel != nil
                        a.tmdbSetzen(s)
                        if vorher != (s != nil) { logger.notice("TMDB im Abgleich \(s == nil ? "aus" : "an"); gilt ab dem naechsten Einlesen") }
                    }
                }
            } catch { logger.warning("Abgleich aus: \(error)") }
        }
        // Selbstaktualisierung: Freigabeliste im Nachtfenster, Einspielen auf Anfrage (docs/betrieb.md)
        let auditAktualisierung = dienste.audit
        var umgebungAktualisierung = Aktualisierer.Umgebung(
            kanal: k.aktualisierungKanal, ordner: datenverzeichnis + "/aktualisierung",
            programm: Posix.absolut(Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""), webOrdner: dienste.webOrdner)
        umgebungAktualisierung.kanalFingerabdruck = k.aktualisierungKanalFingerabdruck
        umgebungAktualisierung.kanalCA = k.aktualisierungKanalCA
        // Zuschauer zuerst: Einspielen wartet auf das Ende der Streams und kuendigt den Neustart allen an
        umgebungAktualisierung.streamLaeuft = { streams.streamLaeuft() }
        umgebungAktualisierung.ankuendigen = { a in ereignisse.ankuendigen(a) }
        umgebungAktualisierung.absagen = { ereignisse.absagen() }
        // Geplanter Neustart nach dem Tausch (Weg selbst unter systemd, Ende mit 75): wie bei SIGTERM vorher die
        // ausstehenden Wiedergabestaende sichern und die Absturzmarke wegnehmen, sonst meldet die neue Fassung
        // "nach Absturz neu gestartet" (gesehen in der Freigabe-Probe, Server-Sitzung 42)
        let katalogVorNeustart = katalog
        umgebungAktualisierung.neustarten = {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                _ = try? katalogVorNeustart.fortschrittSichern()
                Absturzmarke.entfernen(datenverzeichnis)
                Posix.ende(75)
            }
        }
        let aktualisierer = Aktualisierer(
            umgebungAktualisierung,
            logger: logger,
            melden: { s in if case let .objekt(o)? = try? JSONWert.aus(s) { _ = ereignisse.senden(.aktualisierungGeaendert, o) } },
            protokoll: { art, von, text in auditAktualisierung.schreiben(art, von: von, text) })
        dienste.aktualisierer = aktualisierer
        if k.aktualisierungKanal.isEmpty { logger.info("Aktualisierungskanal aus") }
        else { logger.info("Aktualisierungskanal \(k.aktualisierungKanal), Weg \(aktualisierer.weg.rawValue), Stand \(aktualisierer.stand.zustand.rawValue)") }
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(90), delay: .seconds(60)) { _ in
            Task { await aktualisierer.takt() }
        }
        // diagnose / bericht_erstellen (Auftrag 77): Lage zum Zeitpunkt des Aufrufs
        let gestartet = Posix.jetzt, diagnoseK = k, diagnoseKonf = dateipfad, diagnoseDaten = datenverzeichnis
        let diagnoseSicherung = sicherungOrdner
        let diagnoseLage: @Sendable () async -> Diagnose.Lage = {
            Diagnose.Lage(datenverzeichnis: diagnoseDaten, konfiguration: diagnoseK, konfigurationsdatei: diagnoseKonf,
                          quellen: quellenverwaltung.quellen.map(\.pfad),
                          sicherungOrdner: einstellungen.sicherungOrdner.withLockedValue { $0 } ?? diagnoseSicherung,
                          laeuftSeit: gestartet, eingerichtet: (try? zugang.eingerichtet(jetzt: Posix.jetzt)) ?? nil,
                          kopplungen: kopplungen.wartend(jetzt: Posix.jetzt).map {
                              Diagnose.WartendeKopplung(geraet: "\"\($0.geraetName)\" (\($0.geraetArt))", rest: max(0, $0.gueltigBis - Posix.jetzt))
                          })
        }
        dienste.mcp = MCPAnbindung.transport(katalog: katalog, zugang: zugang, pool: pool, ereignisse: ereignisse, logger: logger,
                                             einstellungen: einstellungen, audit: dienste.audit, aktualisierer: aktualisierer,
                                             diagnoseLage: diagnoseLage, kopplungen: k.mcpKopplung ? kopplungen : nil,
                                             fingerabdruck: fingerabdruck)
        Sicherung.taeglichStarten(daten: datenverzeichnis, ordner: sicherungOrdner, konfiguration: dateipfad, behalten: k.sicherungBehalten, einstellungen: einstellungen,
                                  katalog: katalog, audit: dienste.audit, logger: logger, platz: platzwache,
                                  streamLaeuft: { streams.streamLaeuft() }, lastHoch: lastHochSicherung,
                                  hintergrund: hintergrund, streamWer: { streams.streamWer() })
        let auditPlatz = dienste.audit
        // Untertitel nachts von selbst erkennen (Server-Sitzung 59): alle 5 Minuten, im Fenster und mit Umwandler
        let planKatalog = katalog
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(120), delay: .seconds(300)) { _ in
            pool.submit { _ in
                do {
                    let (neu, fehler) = try planKatalog.untertitelPlanen(jetzt: Posix.jetzt)
                    if !neu.isEmpty {
                        logger.info("Untertitel nachts: \(neu.count) Auftraege angelegt (\(neu.map { "\($0.id) \($0.dateiId ?? "?") Spur \($0.parameter?["spur"]?.ganz ?? 0) \($0.parameter?["sprache"]?.text ?? "")" }.joined(separator: ", ")))")
                        auditPlatz.schreiben("untertitel_automatisch", von: "server", "\(neu.count) angelegt: \(neu.map(\.id).joined(separator: ", "))")
                    }
                    for f in fehler { logger.warning("Untertitel nachts: \(f)") }
                } catch { logger.warning("Untertitel nachts: \(error)") }
            }
        }
        // Begleitton-Schlange (Auftrag Server 70): jede Minute, immer nur ein Auftrag, nicht waehrend einer Wiedergabe
        katalog.wiedergabeLaeuft = { streams.streamLaeuft() }
        let begleittonGrund = NIOLockedValueBox<String?>(nil)
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(100), delay: .seconds(60)) { _ in
            Task {
                let (neu, grund) = await planKatalog.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: streams.streamLaeuft())
                if let neu {
                    logger.info("Begleitton: \(neu.id) fuer \(neu.dateiId ?? "?") angelegt (Spuren \(neu.parameter?["spuren"]?.liste?.compactMap(\.ganz).map(String.init).joined(separator: ", ") ?? "?"))")
                    auditPlatz.schreiben("begleitton_automatisch", von: "server", "\(neu.id) \(neu.dateiId ?? "?")")
                }
                // jeden Grund nur einmal ins Log, nicht jede Minute
                if begleittonGrund.withLockedValue({ alt in defer { alt = grund }; return alt != grund }), let grund {
                    logger.notice("Begleitton-Schlange steht: \(grund)")
                }
            }
        }
        // Standbilder als Hintergrund (Server-Sitzung 73): im selben Fenster, je Schritt nach den Untertiteln
        let hintergrundOhne = NIOLockedValueBox<Set<Int64>>([])
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(150), delay: .seconds(300)) { _ in
            Task {
                do {
                    let (neu, fehler) = try await planKatalog.hintergrundPlanen(jetzt: Posix.jetzt, ohne: hintergrundOhne.withLockedValue { $0 })
                    if !neu.isEmpty {
                        logger.info("Standbilder nachts: \(neu.count) Auftraege angelegt (\(neu.map { "\($0.id) \($0.titelId ?? "?") \($0.dateiId ?? "?")" }.joined(separator: ", ")))")
                        auditPlatz.schreiben("hintergrund_automatisch", von: "server", "\(neu.count) angelegt: \(neu.map(\.id).joined(separator: ", "))")
                    }
                    hintergrundOhne.withLockedValue { o in for f in fehler { o.insert(f.titel) } }
                    for f in fehler { logger.notice("Standbild fuer \(Katalog.titelKennung(f.titel)) nicht moeglich: \(f.grund)") }
                } catch { logger.warning("Standbilder nachts: \(error)") }
            }
        }
        logger.info("Untertitel nachts: \(katalog.db.mitSperre { katalog.untertitelAutomatisch } ? "an" : "aus"), Sprachen \(katalog.untertitelSprachen.joined(separator: ", ")), Fenster \(katalog.umwandlungNachtfenster?.text ?? Katalog.untertitelFensterStandard)")
        // Schonung der Karte (Server-Sitzung 42): Wiedergabestaende gebuendelt schreiben, Audit-Log in Grenzen halten
        katalog.fortschrittSichernSekunden = Double(k.fortschrittSichernSekunden)
        let sichernKatalog = katalog
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(15), delay: .seconds(15)) { _ in
            pool.submit { _ in
                do { try sichernKatalog.fortschrittSichern(wennFaellig: true) } catch { logger.warning("Wiedergabestaende sichern: \(error)") }
            }
        }
        gruppe.next().scheduleRepeatedTask(initialDelay: .hours(1), delay: .hours(1)) { _ in pool.submit { _ in auditPlatz.aufraeumen() } }
        // WAL der drei Datenbanken stuendlich uebernehmen (Datenbank.walUebernehmen): haelt es klein, auch wenn eine
        // Schreibstelle den automatischen Checkpoint verpasst
        let walDatenbanken = [katalog.db, zugang.db] + (dienste.ablage.map { [$0.db] } ?? [])
        gruppe.next().scheduleRepeatedTask(initialDelay: .minutes(10), delay: .hours(1)) { _ in
            pool.submit { _ in for d in walDatenbanken { d.walUebernehmen() } }
        }
        logger.info("Audit-Log hoechstens \(k.auditTage) Tage und \(k.auditMegabyte) MB; Wiedergabestaende alle \(k.fortschrittSichernSekunden) s gebuendelt")
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(60), delay: .seconds(60)) { _ in
            for w in platzwache.pruefen() {
                if w.knapp { logger.error("\(platzwache.meldung(w))") } else { logger.notice("\(platzwache.meldung(w))") }
                auditPlatz.schreiben(w.knapp ? "platz_knapp" : "platz_wieder_da", von: "server", platzwache.meldung(w))
            }
        }
        if let z = eAktuell.sicherungTaeglich {
            logger.info("Sicherung taeglich um \(z) nach \(eAktuell.sicherungOrdner ?? sicherungOrdner), \(eAktuell.sicherungBehalten ?? k.sicherungBehalten) Staende")
        }
        let tlsAktuell = tls.map { TLSKontext($0.kontext) }
        // Zwischenspeicher nach 5 min ohne Abruf leeren (docs/server.md "Speicher")
        let speicherDienste = dienste
        gruppe.next().scheduleRepeatedTask(initialDelay: .seconds(Speicher.pruefTakt), delay: .seconds(Speicher.pruefTakt)) { _ in
            Task {
                let frei = await speicherDienste.leerlaufFreigeben()
                if frei > 0 { logger.info("Speicher: Zwischenspeicher nach Leerlauf geleert, \(frei / 1024) KiB") }
            }
        }
        let kanal = try await Server.starten(adresse: k.adresse, port: k.port, dienste: dienste, tls: tls?.kontext, gruppe: gruppe,
                                             tlsAktuell: tlsAktuell)
        // Zertifikat im Betrieb: zweimal am Tag pruefen, das eigene mit demselben Schluessel erneuern
        // (30 Tage vor Ablauf), bei eigenen Zertifikaten nur warnen
        if let tlsAktuell {
            let tlsVerzeichnis = datenverzeichnis + "/tls", zPfad = k.zertifikat, sPfad = k.schluessel
            gruppe.next().scheduleRepeatedTask(initialDelay: .hours(12), delay: .hours(12)) { _ in
                do {
                    let m = try Zertifikat.laden(verzeichnis: tlsVerzeichnis, zertifikat: zPfad, schluessel: sPfad, rechnername: Posix.rechnername)
                    if m.neuErzeugt {
                        tlsAktuell.tauschen(try Server.tlsKontext(m))
                        logger.notice("TLS-Zertifikat erneuert, gueltig bis \(Zeitformat.iso(m.gueltigBis)); Schluessel-Kennung unveraendert \(m.schluesselKennung)")
                    }
                    if let h = Zertifikat.ablaufHinweis(m, eigenes: zPfad != nil && sPfad != nil) { h.fehler ? logger.error("\(h.text)") : logger.warning("\(h.text)") }
                } catch {
                    logger.error("TLS-Zertifikat pruefen: \(error)")
                }
            }
        }
        let schema = k.tls ? "https" : "http"
        print("\(Produkt.name) laeuft: \(schema)://\(Posix.rechnername):\(kanal.localAddress?.port ?? k.port)/api/\(Produkt.apiVersion)/server")
        if offen {
            logger.notice("Noch nicht eingerichtet: im Browser \(schema)://\(Posix.rechnername).local:\(kanal.localAddress?.port ?? k.port)/web/ oeffnen (aus dem eigenen Netz). Oder am Rechner: sudo \(Produkt.kennung)-server web-link (Einmal-Link fuer den Browser); Codes wartender Geraete: sudo \(Produkt.kennung)-server kopplung")
        }

        var bonjour: MDNSResponder?
        if k.bonjour {
            let txt = Ankuendigung.txt(name: dienste.name, tls: k.tls, fingerabdruck: schluesselFingerabdruck,
                                       serverId: dienste.zugang.serverId)
            let r = MDNSResponder(ankuendigung: Ankuendigung(name: dienste.name, rechner: Posix.rechnername,
                                                             port: UInt16(kanal.localAddress?.port ?? k.port), txt: txt), logger: logger)
            do { try await r.starten(gruppe: gruppe); bonjour = r } catch {
                logger.warning("Bonjour nicht gestartet (\(error)); der Server ist ueber die Adresse erreichbar")
            }
        }
        // SIGTERM (systemd, launchd) und SIGINT: Bonjour-Abschied senden, dann Ende. Die Datenbank
        // braucht kein Aufraeumen (SQLite im WAL-Modus).
        let signale = Posix.beiEndeSignal { [bonjour] s in
            logger.notice("Signal \(s), Ende")
            Systemd.melden("STOPPING=1")
            // was an Wiedergabestaenden noch aussteht, kommt vor dem Ende in die Datenbank
            if let n = try? sichernKatalog.fortschrittSichern(), n > 0 { logger.info("\(n) Wiedergabestaende gesichert") }
            Absturzmarke.entfernen(datenverzeichnis)
            let fertig = DispatchSemaphore(value: 0)
            Task { await bonjour?.beenden(); fertig.signal() }
            _ = fertig.wait(timeout: .now() + 2)
        }
        defer { signale.forEach { $0.cancel() } }

        // systemd (Type=notify): bereit, dann Watchdog im Takt, solange Event-Loops und Datenbank antworten
        Systemd.melden("READY=1\n" + Systemd.bereit)
        if let w = Systemd.watchdogSekunden() {
            let takt = max(1, w / 3)
            let schleifen: [@Sendable (@escaping @Sendable () -> Void) -> Void] = gruppe.makeIterator().map { el in { f in el.execute(f) } }
            logger.info("Watchdog: alle \(Int(takt)) s ein Lebenszeichen an systemd (WatchdogSec \(Int(w)) s)")
            Task.detached {
                var gemeldet = false
                while true {
                    try? await Task.sleep(nanoseconds: UInt64(takt * 1e9))
                    let l = await Lebenszeichen.pruefen(schleifen: schleifen, datenbank: { _ = katalog.quellenPfade() }, zeitgrenze: takt)
                    if l.ok { Systemd.melden("WATCHDOG=1"); gemeldet = false }
                    else if !gemeldet { logger.critical("Watchdog: \(l.haengt.joined(separator: ", ")) antwortet nicht; kein Lebenszeichen, systemd startet neu"); gemeldet = true }
                }
            }
        }

        // Einlesen nach Zeitplan und bei Aenderungen in den Quellen (Beobachter), danach der Abgleich,
        // alles nacheinander in einer Aufgabe
        var abstand = k.einlesenAlleSekunden
        let anstoss = Anstoss()
        // Neue oder entfernte Quelle (POST/DELETE /quellen): Katalog sofort, Einlesen ueber den Anstoss
        // (neue Quelle: nur sie; entfernte: alle, damit ihre Dateien verschwinden)
        quellenverwaltung.beiAenderung { alle, pfad in
            katalog.quellenSetzen(alle)
            Task { await anstoss.melden(Set(pfad.map { [$0] } ?? [])) }
        }
        var beobachter: Beobachter?
        if k.einlesenNachRuheSekunden > 0 {
            if let b = Beobachter(ruhe: Int64(k.einlesenNachRuheSekunden), logger: logger) {
                b.gefolgt = { katalog.gefolgteOrdner }
                b.nichtBeobachtbar = { l in katalog.db.mitSperre { katalog.nichtBeobachtbar = l } }
                b.angleichen(quellen)
                b.starten(melden: { q in katalog.angestossen(q); Task { await anstoss.melden(q) } }, wachsend: { pfade in
                    do { try katalog.wachsendGemeldet(pfade) } catch { logger.warning("Kopie laeuft: \(error)") }
                })
                logger.info("Beobachter: \(b.anzahl) Ordner, Einlesen nach \(k.einlesenNachRuheSekunden) s Ruhe")
                katalog.ausstehend = { [weak b] q, d in b?.ausstehend(quelle: q, datei: d) }
                beobachter = b
            } else { logger.warning("Beobachter nicht verfuegbar (\(errno)), Einlesen nur nach Zeitplan") }
        }
        // Ohne Zeitplan wuerde ein Netzlaufwerk nie neu gelesen: dann gilt dort der Standardabstand
        let netz = beobachter?.netz ?? quellen.compactMap { q in Laufwerk.Pruefer().netz(q.pfad).map { (pfad: q.pfad, typ: $0) } }
        if abstand <= 0, !netz.isEmpty {
            abstand = Konfiguration().einlesenAlleSekunden
            logger.warning("einlesenAlleSekunden ist 0, aber \(netz.map(\.pfad).joined(separator: ", ")) liegt auf einem Netzlaufwerk: Einlesen alle \(abstand) s")
        }
        _ = Task.detached { [abgleich, beobachter] in
            if spaeterEinlesen {
                logger.info("Lese die Quellen im Hintergrund ein; bis dahin gilt der Katalog vom letzten Lauf")
                await erstesEinlesen()
                messwerte.katalogIstBereit()
            }
            if let abgleich { await katalog.abgleichen(abgleich); await katalog.logosNachholen(abgleich) }
            // Ohne Zeitplan und Beobachter wartet die Schleife nur auf neue Quellen (POST /quellen)
            while true {
                let geaendert = await anstoss.warten(sekunden: abstand)
                // Platte voll: nicht einlesen (der Katalog schreibt), bis wieder Platz ist; der Zeitplan versucht es weiter
                if platzwache.istKnapp(.platzKnapp) { logger.warning("Einlesen ausgelassen: Platz knapp im Datenordner"); continue }
                let quellen = quellenverwaltung.quellen
                let nur = geaendert.map { g in quellen.filter { g.contains($0.pfad) } } ?? []
                do {
                    var e = Katalog.Einlesen()
                    if nur.isEmpty { e = try await katalog.einlesen(quellen) }
                    else {
                        logger.info("Aenderung in \(nur.map(\.name).joined(separator: ", ")), lese ein")
                        for q in nur { e = e + (try await katalog.einlesen(quellen, nur: q)) }
                    }
                    if e.neu + e.geaendert + e.entfernt > 0 {
                        let wo = nur.isEmpty ? "" : " (" + nur.map(\.name).joined(separator: ", ") + ")"
                        logger.info("Katalog\(wo): \(e.gesamt) Dateien (\(e.neu) neu, \(e.geaendert) geaendert, \(e.entfernt) entfernt, Technik von \(e.technikGelesen) gelesen), \(e.titelNeu) Titel neu, \(e.titelEntfernt) entfernt")
                    }
                } catch { logger.error("Einlesen: \(error)") }
                beobachter?.angleichen(quellen)
                if let abgleich { await katalog.abgleichen(abgleich); await katalog.logosNachholen(abgleich) }
            }
        }
        try await kanal.closeFuture.get()
        await bonjour?.beenden()
    }
}

/// Tokens am Rechner verwalten (ohne laufenden Server; schreibt direkt in zugang.sqlite).
/// Damit entsteht das erste Token mit `verwalten`: Kopplung vergibt nur lesen, abspielen, steuern.
struct TokenBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "token", abstract: "Tokens anlegen, auflisten, widerrufen.",
        subcommands: [Anlegen.self, Liste.self, Widerrufen.self], defaultSubcommand: Liste.self)

    struct Ort: ParsableArguments {
        @Option(help: "Datenverzeichnis des Servers.") var daten: String?
        func zugang() throws -> Zugang {
            let v = Posix.absolut(daten ?? Konfiguration.standardDatenverzeichnis())
            Umzug.melden(v)
            try Zertifikat.legeVerzeichnisAn(v)
            return try Zugang(pfad: v + "/zugang.sqlite")
        }
    }

    struct Anlegen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "anlegen", abstract: "Token anlegen; das Geheimnis erscheint nur hier.")
        @OptionGroup var ort: Ort
        @Option(help: "Name, z. B. \"Claude Code\".") var name: String
        @Option(help: "Rechte, kommagetrennt: \(Recht.allCases.map(\.rawValue).joined(separator: ",")).") var rechte: String
        @Option(help: "Gueltig bis (RFC 3339), sonst unbefristet.") var gueltigBis: String?

        func run() async throws {
            guard let r = Recht.liste(rechte), !r.isEmpty else { throw ValidationError("Unbekanntes Recht in \"\(rechte)\"") }
            var bis: Int64?
            if let gueltigBis {
                guard let z = Zeitformat.ausISO(gueltigBis), z > Posix.jetzt else { throw ValidationError("--gueltig-bis: Zeitpunkt in der Zukunft nach RFC 3339") }
                bis = z
            }
            let (t, geheimnis) = try ort.zugang().anlegen(name: name, rechte: r, gueltigBis: bis, jetzt: Posix.jetzt)
            print("\(t.id) \(t.name): \(t.rechte.map(\.rawValue).joined(separator: ","))")
            print(geheimnis)
        }
    }

    struct Liste: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "liste", abstract: "Tokens ohne Geheimnis auflisten.")
        @OptionGroup var ort: Ort

        func run() async throws {
            for t in try ort.zugang().tokens() {
                let rest = [t.geraet.map { "ger-\($0)" }, t.zuletztBenutzt.map { "zuletzt " + Zeitformat.iso($0) },
                            t.gueltigBis.map { "bis " + Zeitformat.iso($0) }].compactMap { $0 }
                print("\(t.id)\t\(t.name)\t\(t.rechte.map(\.rawValue).joined(separator: ","))\t\(rest.joined(separator: ", "))")
            }
        }
    }

    struct Widerrufen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "widerrufen", abstract: "Token widerrufen.")
        @OptionGroup var ort: Ort
        @Argument(help: "Token-ID, z. B. tok-3.") var id: String

        func run() async throws {
            guard let n = Zugang.nummer(id, praefix: "tok-"), try ort.zugang().widerrufen(nummer: n) else {
                throw ValidationError("Token \(id) gibt es nicht")
            }
            print("\(id) widerrufen")
        }
    }
}

import NIOSSL
struct NIOSSLContextBox: Sendable { let kontext: NIOSSLContext }

/// Disc-Abbild untersuchen (Spike 2): Dateisystem, Verzeichnisbaum, Abschnitte.
struct AbbildBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "abbild", abstract: "Disc-Abbild (.iso/.img) untersuchen.")

    @Argument(help: "Pfad zum Abbild.") var datei: String
    @Option(help: "Nur diesen Pfad im Abbild zeigen, z. B. /BDMV/PLAYLIST.") var pfad: String = "/"
    @Flag(help: "Abschnitte (Extents) jeder Datei zeigen.") var abschnitte = false
    @Flag(help: "Strikt pruefen (Tag-Lagen, Partitionsgrenzen).") var strikt = false

    func run() async throws {
        let start = Uhr.jetzt
        let fs = try await Abbild.oeffnen(LokaleDatei(pfad: datei), strikt: strikt)
        if let u = fs as? UDF { print(u.beschreibung) } else { print(fs.art.rawValue) }
        print("Bezeichnung: \(fs.bezeichnung)")
        let wurzel = try await fs.eintrag(pfad: pfad)
        let alle = wurzel.istVerzeichnis ? try await fs.alle(ab: wurzel, pfad: pfad == "/" ? "" : pfad) : [(pfad, wurzel)]
        for (p, e) in alle {
            let groesse = e.istVerzeichnis ? "" : " \(e.groesse)"
            let teile = e.extents > 1 || e.abschnitte.count > 1 ? " [\(e.extents) Extents, \(e.abschnitte.count) Abschnitte]" : ""
            print("\(e.istVerzeichnis ? "d" : "-") \(p)\(groesse)\(teile)")
            if abschnitte && !e.istVerzeichnis {
                for a in e.abschnitte { print("    \(a.position.map(String.init) ?? "Luecke") +\(a.laenge)") }
            }
        }
        let dateien = alle.filter { !$0.1.istVerzeichnis }
        print("\(dateien.count) Dateien, \(alle.count - dateien.count) Verzeichnisse, \(dateien.reduce(UInt64(0)) { $0 + $1.1.groesse }) Bytes; \(Uhr.ms(seit: start)) ms")
        try await bluray(fs)
        try await dvd(fs)
    }

    /// Bei DVDs: Titel aus den IFO-Dateien, Hauptfilm (laengster Titel).
    func dvd(_ fs: any Dateisystem) async throws {
        let start = Uhr.jetzt
        let disc: DVDDisc
        do { disc = try await DVDDisc.open(try await AbbildDateien.oeffnen(fs)) } catch DVDFehler.keinVideoTS { return }
        print("DVD: \(disc.titel.count) Titel")
        for t in disc.titel {
            let v = t.video
            let ton = t.audio.map { "\($0.format.rawValue)/\($0.kanaele)ch:\($0.sprache ?? "?")@0x\(String($0.kennung, radix: 16))" }.joined(separator: " ")
            let ut = t.untertitel.map { "\($0.sprache ?? "?")@0x\(String($0.kennung, radix: 16))" }.joined(separator: " ")
            print("  \(t.name) VTS \(t.titelsatz).\(t.nummerImTitelsatz) \(Self.dauer(Nanoseconds(t.dauer * 1_000_000_000))) \(t.kapitel) Kapitel, \(t.winkel) Winkel, \(t.bytes) Bytes; MPEG-\(v.mpeg) \(v.breite)x\(v.hoehe) \(v.norm.rawValue) \(v.seitenverhaeltnis); Ton \(ton); UT \(ut)")
        }
        if let h = disc.hauptTitel {
            print("Hauptfilm: \(h.name), \(Self.dauer(Nanoseconds(h.dauer * 1_000_000_000))), \(h.kapitel) Kapitel")
            print("Kapitel: " + h.kapitelStarts.map { Self.dauer(Nanoseconds($0 * 1_000_000_000)) }.joined(separator: " "))
        }
        print("Titel in \(Uhr.ms(seit: start)) ms")
    }

    /// Bei Blu-rays: Playlists auswerten und den Hauptfilm nennen (laengste Playlist).
    func bluray(_ fs: any Dateisystem) async throws {
        let start = Uhr.jetzt
        let disc: BlurayDisc
        do { disc = try await BlurayDisc.open(try await AbbildDateien.oeffnen(fs)) } catch BlurayError.noBDMV { return }
        print("Blu-ray: \(disc.playlists.count) Playlists")
        for p in disc.playlists {
            let clips = p.items.map(\.clip).joined(separator: "+")
            let eindeutig = p.uniqueDuration == p.duration ? "" : " (ohne Wiederholungen \(Self.dauer(p.uniqueDuration)))"
            print("  \(p.name) \(Self.dauer(p.duration))\(eindeutig) \(p.chapters.count) Kapitel, \(p.items.count) PlayItems (\(clips))")
        }
        guard let h = disc.mainPlaylist else { return print("Hauptfilm: keine abspielbare Playlist") }
        print("Hauptfilm: \(h.name), \(Self.dauer(h.duration)), \(h.chapters.count) Kapitel")
        for i in h.items {
            let groesse = (try? disc.streamSource(i.clip).groesse).map { " \($0) Bytes" } ?? " (Stream fehlt)"
            let spuren = i.streams.map { s in s.kind.rawValue + (s.language.map { ":" + $0 } ?? "") }.joined(separator: " ")
            print("  Clip \(i.clip).m2ts\(groesse), \(Self.dauer(i.duration)), Winkel \(i.angles); \(spuren)")
        }
        print("Kapitel: " + h.chapters.map { Self.dauer($0.start) }.joined(separator: " "))
        print("Playlists in \(Uhr.ms(seit: start)) ms")
    }

    /// h:mm:ss.mmm
    static func dauer(_ n: Nanoseconds) -> String {
        let ms = n / 1_000_000
        let s = ms / 1000
        return "\(s / 3600):\(Zeitformat.z(Int(s / 60 % 60), 2)):\(Zeitformat.z(Int(s % 60), 2)).\(Zeitformat.z(Int(ms % 1000), 3))"
    }
}

/// Lesedurchsatz und SHA-256 einer Datei messen (Spike 6, auf dem Pi).
/// Fragt `GET /api/v1/gesundheit` des laufenden Servers ab (Docker-Healthcheck, systemd, Skripte):
/// Exit 0 bei `200` mit `status: ok`, sonst 1. Das Zertifikat prueft er nicht (selbst signiert, eigener
/// Rechner); es geht nur darum, ob der Server antwortet.
struct GesundheitBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "gesundheit", abstract: "Laufenden Server fragen, ob er antwortet (Exit 0 oder 1).")

    @Option(help: "Adresse des Servers.") var adresse = "127.0.0.1"
    @Option(help: "TCP-Port.") var port = 8443
    @Flag(help: "Server laeuft ohne TLS.") var ohneTls = false
    @Option(help: "Hoechstens so viele Sekunden warten.") var sekunden = 5

    func run() async throws {
        // IPv6 ohne Klammern: `Abruf.zerlegen` trennt den Port am letzten Doppelpunkt ab
        let url = "\(ohneTls ? "http" : "https")://\(adresse):\(port)/api/\(Produkt.apiVersion)/gesundheit"
        do {
            let a = try await Abruf.holen(url, hoechstens: 4096, zeitlimit: .seconds(Int64(max(1, sekunden))), ohnePruefung: true)
            let text = String(decoding: a.koerper, as: UTF8.self)
            guard a.status == 200, let g = try? JSON.dekodieren(Gesundheit.self, a.koerper), g.status == "ok" else {
                print("\(url): \(a.status) \(text.prefix(200))")
                throw ExitCode(1)
            }
            print("ok: \(g.version), \(g.laufzeitSekunden) s, Katalog \(g.katalogBereit ? "bereit" : "wird eingelesen")")
        } catch let e as ExitCode {
            throw e
        } catch {
            print("\(url): \(error)")
            throw ExitCode(1)
        }
    }
}

/// `untertitel nachziehen` (Server-Sitzung 71): die Regel der Zwangsuntertitel auf schon erkannte Dateien anwenden
/// (Katalog+Untertitelnachzug.swift; docs/betrieb.md "Zwangsuntertitel").
struct UntertitelBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "untertitel", abstract: "Erkannte Untertitel pflegen.", subcommands: [Nachziehen.self])

    struct Nachziehen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "nachziehen",
            abstract: "Erkannte Untertitel mit weniger als 4 Eintraegen je zwei Minuten als erzwungen umbenennen (….forced.ocr.vtt). Ohne --ausfuehren nur die Liste (laeuft neben dem Server); zum Ausfuehren den Server stoppen.")
        @OptionGroup var ort: TokenBefehl.Ort
        @Flag(help: "Umbenennen und die Auftraege nachtragen (sonst nur ansehen).") var ausfuehren = false
        @Flag(help: "Auch die unveraenderten Dateien auflisten.") var alle = false

        func run() async throws {
            let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
            Umzug.melden(v)
            guard Posix.info(v + "/katalog.sqlite") != nil else { throw ValidationError("Kein Katalog in \(v)") }
            // Schreiben nur ohne laufenden Server (er haelt die Spuren im Zwischenspeicher); die Sperre bleibt bis zum Prozessende
            if ausfuehren, Sicherung.sperren(v) == nil {
                throw ValidationError("Der Server laeuft mit \(v) (Sperre \(Sicherung.sperrdatei)): erst stoppen, oder ohne --ausfuehren nur ansehen")
            }
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            let r = try katalog.untertitelNachziehen(ausfuehren: ausfuehren)
            for z in r where alle || z.art != .unveraendert { print(z.zeile) }
            let n = Dictionary(grouping: r, by: \.art).mapValues(\.count)
            let umb = n[.umbenennen] ?? 0
            print("\(ausfuehren ? "umbenannt" : "umzubenennen"): \(umb), unveraendert: \(n[.unveraendert] ?? 0), Datei fehlt: \(n[.fehlt] ?? 0), nicht lesbar: \(n[.ungueltig] ?? 0) (Auftraege ohne ergebnis: \(r.count))")
            if !ausfuehren && umb > 0 { print("Zum Ausfuehren: Server stoppen, dann derselbe Befehl mit --ausfuehren.") }
        }
    }
}

struct Messen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "messen", abstract: "Lesedurchsatz und SHA-256-Dauer einer Datei messen.")

    @Argument(help: "Datei.") var datei: String
    @Option(help: "Blockgroesse in KiB.") var blockKib: Int = 1024
    @Option(help: "Hoechstens so viele MiB lesen (0 = alles).") var hoechstensMib: Int = 0
    @Flag(help: "Ohne SHA-256 (nur Lesen).") var ohneHash = false

    func run() async throws {
        let d = try LokaleDatei(pfad: datei)
        let gesamt = hoechstensMib > 0 ? min(d.groesse, UInt64(hoechstensMib) << 20) : d.groesse
        let block = UInt64(blockKib * 1024)
        var hash = SHA256()
        var pos: UInt64 = 0
        let start = Uhr.jetzt
        while pos < gesamt {
            let b = try d.liesSynchron(pos..<min(gesamt, pos + block))
            if !ohneHash { hash.update(b) }
            pos += UInt64(b.count)
        }
        let ms = max(1, Uhr.ms(seit: start))
        let mbs = Double(gesamt) / 1_048_576 / (Double(ms) / 1000)
        print("\(gesamt) Bytes in \(ms) ms: \(Int(mbs)) MiB/s\(ohneHash ? " (nur Lesen)" : " (Lesen + SHA-256)")")
        if !ohneHash { print("SHA-256: \(hex(hash.finalize()).lowercased())") }
    }
}

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

enum Uhr {
    static var jetzt: UInt64 {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
    }
    static func ms(seit start: UInt64) -> UInt64 { (jetzt - start) / 1_000_000 }
}
