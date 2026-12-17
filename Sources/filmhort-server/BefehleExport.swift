import ArgumentParser
import FilmhortProtokoll

/// `exportieren` / `importieren`: Katalogzustand sichern und auf einem neuen Rechner wieder
/// einspielen (docs/betrieb.md, Abschnitt Sicherung und Umzug).
struct ExportBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "exportieren",
        abstract: "Zuordnungen, Bestaetigungen, Pruefberichte, Fortschritt und Versatz als JSON sichern (laeuft auch neben dem Server).",
        aliases: ["export"])
    @OptionGroup var ort: TokenBefehl.Ort
    @Option(help: "Zieldatei; - fuer die Standardausgabe (Standard <produkt>-export-<datum>.json).") var datei: String?
    @Flag(help: "Geraete und Tokens (als Hash) mitnehmen; die Datei ist dann wie ein Passwort zu behandeln.") var mitTokens = false
    @Option(help: "Nur diese Quelle (qu-<name>, wie in GET /quellen): Teilexport fuer einen zweiten Server.") var quelle: String?

    func run() async throws {
        let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
        Umzug.melden(v)
        guard Posix.info(v + "/katalog.sqlite") != nil else { throw ValidationError("Kein Katalog in \(v)") }
        let katalog = try Katalog(pfad: v + "/katalog.sqlite")
        var nur: Katalog.Quelle?
        if let quelle {
            let alle = try katalog.db.mitSperre { try katalog.quellenNamen() }
            guard let (pfad, name) = alle.first(where: { "qu-" + $0.value == quelle }) else {
                throw ValidationError("Keine Quelle \(quelle) im Katalog (da: \(alle.values.map { "qu-" + $0 }.sorted().joined(separator: ", ")))")
            }
            nur = Katalog.Quelle(name: name, pfad: pfad)
        }
        let zugang = mitTokens ? try ort.zugang().exportieren() : nil
        let e = try katalog.exportieren(zugang: zugang, quelle: nur)
        let text = try e.text()
        let ziel = datei ?? Katalogexport.dateiname(Posix.jetzt)
        if ziel == "-" { print(text, terminator: ""); return }
        try Zertifikat.schreibe(text, nach: Posix.absolut(ziel), rechte: 0o600)
        print("\(e.zusammenfassung), \(e.titel.filter { $0.fortschritt != nil || $0.fortschritte?.isEmpty == false }.count) mit Fortschritt, \(e.titel.reduce(0) { $0 + $1.pruefberichte.count }) Pruefberichte"
              + (zugang.map { ", \($0.geraete.count) Geraete, \($0.tokens.count) Tokens" } ?? "") + " -> \(ziel)")
    }
}

struct ImportBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "importieren",
        abstract: "Export einspielen: erst die Quellen einlesen, dann Titel ueber ihre Dateien wiedererkennen. Server vorher stoppen.",
        aliases: ["import"])
    @OptionGroup var ort: TokenBefehl.Ort
    @Option(help: "Exportdatei; - fuer die Standardeingabe.") var datei: String
    @Option(name: .customLong("quelle"), help: "Ordner mit Filmen; mehrfach angebbar. Ersetzt die Quellen aus der Konfiguration.")
    var quellen: [String] = []
    @Option(help: "Konfigurationsdatei (Standard <daten>/konfiguration.json).") var konfiguration: String?
    @Flag(help: "Geraete und Tokens uebernehmen (nur in einen Server ohne Tokens).") var mitTokens = false
    @Flag(help: "Nur zeigen, was uebernommen wuerde (eingelesen wird trotzdem).") var probe = false
    @Option(name: .customLong("quelle-von"), help: "qu-alt=/pfad/neu: die Dateien der Quelle qu-alt des alten Servers liegen hier unter /pfad/neu (eine Quelle oder ein Ordner darin); mehrfach angebbar.")
    var quelleVon: [String] = []
    @Flag(help: "Beim Teilexport einer Quelle auch Fortschritt, Merklisten und Profile uebernehmen (ein ganzer Export bringt sie immer mit).")
    var mitFortschritt = false

    func run() async throws {
        let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
        Umzug.melden(v)
        try Zertifikat.legeVerzeichnisAn(v)
        let text = datei == "-" ? (readLine(strippingNewline: false).map { erste in
            var s = erste
            while let z = readLine(strippingNewline: false) { s += z }
            return s
        } ?? "") : try Zertifikat.liesText(Posix.absolut(datei))
        let e = try Katalogexport.aus(text)
        if mitTokens, e.zugang == nil { throw ValidationError("Die Datei enthaelt keine Tokens (beim Export --mit-tokens angeben)") }

        let dateipfad = konfiguration.map(Posix.absolut) ?? v + "/" + Konfiguration.dateiname
        var k = try Konfiguration.lesen(dateipfad) ?? Konfiguration()
        if !quellen.isEmpty { k.quellen = quellen }
        k.quellen = k.quellen.map(Posix.absolut)
        guard !k.quellen.isEmpty else { throw ValidationError("Keine Quelle: --quelle <ordner> oder quellen in \(dateipfad)") }

        var zuordnung: [String: String] = [:]
        for z in quelleVon {
            guard let gleich = z.firstIndex(of: "="), z.hasPrefix("qu-") else { throw ValidationError("--quelle-von qu-alt=/pfad/neu, nicht \(z)") }
            zuordnung[String(z[..<gleich])] = Posix.absolut(String(z[z.index(after: gleich)...]))
        }
        let katalog = try Katalog(pfad: v + "/katalog.sqlite")
        katalog.sidecarsAn = k.sidecars
        let quellen = Katalog.quellen(aus: k.quellen)
        katalog.quellenSetzen(quellen)
        for (alt, ordner) in zuordnung.sorted(by: { $0.key < $1.key }) {
            guard quellen.contains(where: { ordner == $0.pfad || ordner.hasPrefix($0.pfad + "/") }) else {
                throw ValidationError("\(alt)=\(ordner): der Ordner liegt in keiner Quelle (\(quellen.map(\.pfad).joined(separator: ", ")))")
            }
        }
        // Technik aus dem Export statt den Kopf zu lesen; beim Probelauf nicht (er schreibt vom Export nichts)
        if !probe {
            let n = katalog.vorgabenSetzen(e, zuordnung: zuordnung)
            if n > 0 { print("Technik aus dem Export fuer \(n) Dateien") }
        }
        let eingelesen = try await katalog.einlesen(quellen)
        print("Eingelesen: \(eingelesen.gesamt) Dateien, \(eingelesen.titelNeu) Titel neu")
        // Zugang zuerst nur pruefen (leer?); uebernehmen nach dem Katalog, der die Profilnummern vergibt
        let zugang = mitTokens ? try ort.zugang() : nil
        if let zugang, let z = e.zugang { _ = try zugang.importieren(z, probe: true) }
        if let q = e.quelle { print("Teilexport der Quelle \(q)" + (zuordnung[q].map { " -> \($0)" } ?? "")) }
        let r = try katalog.importieren(e, probe: probe, mitGeraeten: mitTokens, zuordnung: zuordnung,
                                        mitFortschritt: e.quelle == nil ? true : mitFortschritt)
        if let zugang, let z = e.zugang {
            let (g, t) = try zugang.importieren(z, probe: probe, profile: r.profilNummern)
            print("Zugang: \(g) Geraete, \(t) Tokens" + (z.serverId.map { ", Server-ID \($0)" } ?? ""))
        }
        for z in r.zeilen { print(z) }
    }
}

/// `nachzug`: einmalig Fortschritt, Merkliste, Versatz und Bestaetigungen verschwundener Kennungen aus einem aelteren
/// Export desselben Servers an die heutigen Titel derselben Dateien uebertragen (Katalog+Nachzug; docs/betrieb.md,
/// "Platte voll", Abschnitt zum Nachzug). Liest die Quellen nicht ein und fragt niemanden im Netz.
struct NachzugBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "nachzug",
        abstract: "Einmalig: was an verschwundenen Kennungen hing (Fortschritt, Merkliste, Versatz, Bestaetigung), aus einem aelteren Export an die heutigen Titel derselben Dateien uebertragen. Erst mit --probe ansehen; zum Schreiben den Server stoppen.")
    @OptionGroup var ort: TokenBefehl.Ort
    @Option(help: "Aelterer Export dieses Servers (exportieren, oder export.json aus einer Sicherung von damals); - fuer die Standardeingabe.") var datei: String
    @Option(help: "Konfigurationsdatei (Standard <daten>/konfiguration.json); nur fuer den Schalter sidecars.") var konfiguration: String?
    @Flag(help: "Trockenlauf: nur zeigen, was uebertragen wuerde; schreibt nichts und laeuft auch neben dem Server.") var probe = false

    func run() async throws {
        let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
        Umzug.melden(v)
        guard Posix.info(v + "/katalog.sqlite") != nil else { throw ValidationError("Kein Katalog in \(v)") }
        let text = datei == "-" ? (readLine(strippingNewline: false).map { erste in
            var s = erste
            while let z = readLine(strippingNewline: false) { s += z }
            return s
        } ?? "") : try Zertifikat.liesText(Posix.absolut(datei))
        let e = try Katalogexport.aus(text)
        // Schreiben nur ohne laufenden Server (er haelt Titel im Speicher); die Sperre bleibt bis zum Prozessende
        if !probe, Sicherung.sperren(v) == nil {
            throw ValidationError("Der Server laeuft mit \(v) (Sperre \(Sicherung.sperrdatei)): erst stoppen, oder mit --probe nur ansehen")
        }
        let katalog = try Katalog(pfad: v + "/katalog.sqlite")
        let k = try Konfiguration.lesen(konfiguration.map(Posix.absolut) ?? v + "/" + Konfiguration.dateiname) ?? Konfiguration()
        katalog.sidecarsAn = k.sidecars
        print("Export vom \(e.erstellt) (\(e.programm)), \(e.titel.count) Titel")
        for z in try katalog.kennungenNachziehen(e, probe: probe).zeilen { print(z) }
    }
}

/// `sichern` / `wiederherstellen`: das ganze Datenverzeichnis (docs/betrieb.md, Sicherung des
/// Datenverzeichnisses). Sichern laeuft neben dem Server, Wiederherstellen nur bei gestopptem.
struct SichernBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sichern",
        abstract: "Datenverzeichnis sichern: Datenbanken konsistent, Einstellungen, Konfiguration, Zertifikat, Export als Beilage (laeuft auch neben dem Server).")
    @OptionGroup var ort: TokenBefehl.Ort
    @Option(help: "Ordner fuer die Staende; jeder Lauf legt darin sicherung-<UTC-Zeit>/ an.") var nach: String
    @Option(help: "Danach nur die neuesten so vielen Staende behalten (Standard: alle).") var behalten: Int?
    @Option(help: "Konfigurationsdatei, wenn nicht <daten>/konfiguration.json (systemd: /etc/filmhort/konfiguration.json).") var konfiguration: String?

    func run() async throws {
        let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
        Umzug.melden(v)
        if let behalten, behalten < 1 { throw ValidationError("--behalten mindestens 1") }
        let (ziel, stand) = try Sicherung.sichern(daten: v, nach: Posix.absolut(nach), konfiguration: konfiguration.map(Posix.absolut))
        let bytes = stand.dateien.reduce(Int64(0)) { $0 + $1.bytes }
        print("\(stand.dateien.count) Dateien, \(bytes / 1024) KiB, \(stand.titel ?? 0) Titel -> \(ziel)")
        for e in stand.dateien { print("  \(e.name)  \(e.bytes)  \(e.sha256.prefix(16))") }
        if let behalten {
            for n in try Sicherung.aufraeumen(Posix.absolut(nach), behalten: behalten) { print("entfernt: \(n)") }
        }
        // Trockenlauf wie nach der taeglichen Sicherung (Server-Sitzung 44); der Befund gilt fuer den naechsten Start
        let (g, inhalt) = Sicherung.trockenlauf(ziel)
        print("Geprueft: \(g.ergebnis), \(g.befund ?? "")\(inhalt.map { " (\($0.text))" } ?? "")")
        try? Sicherung.geprueftSchreiben(g, daten: v)
        if g.ergebnis != SicherungGeprueft.ok { throw ExitCode(1) }
    }
}

struct WiederherstellenBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wiederherstellen",
        abstract: "Sicherung zurueckspielen; der bisherige Stand wandert nach <daten>/vor-wiederherstellen-<zeit>/. Server vorher stoppen.")
    @OptionGroup var ort: TokenBefehl.Ort
    @Option(name: [.customLong("von"), .customLong("sicherung")],
            help: "Ordner eines Standes (sicherung-...) oder der Ordner mit den Staenden (dann der neueste); --sicherung ist derselbe Schalter.")
    var von: String
    @Flag(help: "konfiguration.json nicht zurueckspielen (anderer Rechner, andere Pfade).") var ohneKonfiguration = false
    @Flag(help: "Nur pruefen (Pruefsummen) und zeigen, was zurueckgespielt wuerde.") var probe = false

    func run() async throws {
        let v = Posix.absolut(ort.daten ?? Konfiguration.standardDatenverzeichnis())
        Umzug.melden(v)
        var quelle = Posix.absolut(von)
        if Posix.info(quelle + "/" + Sicherung.standDatei) == nil, let neu = Sicherung.staende(quelle).last { quelle += "/" + neu }
        let w = try Sicherung.wiederherstellen(von: quelle, daten: v, ohneKonfiguration: ohneKonfiguration, probe: probe)
        print("Stand \(w.stand.zeit) (\(w.stand.version), Schema \(w.stand.schema), \(w.stand.titel ?? 0) Titel), Pruefsummen in Ordnung")
        print((probe ? "wuerde zurueckspielen: " : "zurueckgespielt: ") + w.dateien.joined(separator: ", "))
        if let b = w.beiseite { print("bisheriger Stand: \(b)") }
    }
}
