import ArgumentParser
import Foundation

/// `filmhort-server aktualisierung ...`: Pruefung fuer den Helfer (als root, mit dem installierten Binary)
/// und die Werkzeuge des Owners fuer Schluessel und Freigabeliste (docs/betrieb.md "Aktualisieren ohne Handarbeit").
struct AktualisierungBefehl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "aktualisierung", abstract: "Selbstaktualisierung: Archiv pruefen, Schluessel erzeugen, Freigabeliste schreiben.",
        subcommands: [Pruefen.self, Schluessel.self, Liste.self])

    /// Fuer `aktualisieren.sh --auftrag`: prueft Archiv und Auftrag gegen die Schluessel in diesem Binary.
    struct Pruefen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "pruefen", abstract: "Archiv eines Auftrags pruefen (Groesse, SHA-256, Signatur, Version neuer). Exit 0; 2 Signatur, 3 Pruefsumme, 1 sonst.")
        @Option(help: "auftrag.json des Servers.") var auftrag: String
        @Option(help: "Archiv (Standard: der Pfad im Auftrag).") var archiv: String?
        @Flag(help: "Nur den Auftrag pruefen (Version, Plattform, Signatur) und die Version ausgeben.") var nurVersion = false

        func run() async throws {
            guard let b = Posix.lesen(auftrag, hoechstens: 64 << 10), let a = try? JSONDecoder().decode(Aktualisierer.Auftrag.self, from: Data(b)) else {
                print("auftrag.json nicht lesbar: \(auftrag)")
                throw ExitCode(1)
            }
            let pfad = archiv ?? a.archiv
            guard Version.gueltig(a.version), Version.neuer(a.version, als: Produkt.version) else {
                print("Fassung \(a.version) ist nicht neuer als \(Produkt.version)")
                throw ExitCode(1)
            }
            guard a.plattform == Freigabeliste.plattform else {
                print("Plattform \(a.plattform) passt nicht zu \(Freigabeliste.plattform)")
                throw ExitCode(1)
            }
            let f = Freigabeliste.Archiv(plattform: a.plattform, url: "", sha256: a.sha256, groesse: a.groesse, signatur: a.signatur)
            guard Freigabeliste.signaturGueltig(f, version: a.version, schluessel: Freigabeliste.schluessel) else {
                print("Signatur passt zu keinem Schluessel dieses Binarys")
                throw ExitCode(2)
            }
            if nurVersion { return print(a.version) }
            let (groesse, summe) = try Self.summe(pfad)
            guard groesse == a.groesse, summe == a.sha256.lowercased() else {
                print("Archiv \(pfad): \(groesse) Bytes, SHA-256 \(summe); erwartet \(a.groesse), \(a.sha256)")
                throw ExitCode(3)
            }
            print("ok: \(a.version) \(a.plattform), \(groesse) Bytes")
        }

        static func summe(_ pfad: String) throws -> (Int, String) {
            guard let fh = FileHandle(forReadingAtPath: pfad) else { throw ValidationError("\(pfad) nicht lesbar") }
            defer { try? fh.close() }
            var s = SHA256()
            var n = 0
            while let d = try fh.read(upToCount: 1 << 20), !d.isEmpty {
                s.update(Array(d))
                n += d.count
            }
            return (n, hex(s.finalize()).lowercased())
        }
    }

    /// Neues Schluesselpaar: Seed (32 Bytes, base64) in eine Datei mit Modus 600, oeffentlicher Schluessel auf stdout.
    struct Schluessel: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "schluessel", abstract: "Ed25519-Schluesselpaar erzeugen (geheim in --ausgabe, oeffentlich auf stdout).")
        @Option(help: "Datei fuer den geheimen Schluessel (darf nicht existieren).") var ausgabe: String

        func run() async throws {
            guard Posix.info(ausgabe) == nil else { throw ValidationError("\(ausgabe) gibt es schon") }
            var seed = [UInt8](repeating: 0, count: 32)
            guard let z = FileHandle(forReadingAtPath: "/dev/urandom") else { throw ValidationError("/dev/urandom fehlt") }
            seed = Array(z.readData(ofLength: 32))
            try? z.close()
            guard seed.count == 32 else { throw ValidationError("zu wenig Zufall") }
            let fd = open(ausgabe, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw ValidationError("\(ausgabe): \(String(cString: strerror(errno)))") }
            let text = Array((Data(seed).base64EncodedString() + "\n").utf8)
            _ = text.withUnsafeBytes { write(fd, $0.baseAddress, text.count) }
            close(fd)
            print(Data(Ed25519.oeffentlich(seed: seed)).base64EncodedString())
        }
    }

    /// Schreibt die Freigabeliste: neue Version mit signierten Archiven vor die Eintraege einer alten Liste.
    struct Liste: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "liste", abstract: "Freigabeliste mit signierten Archiven schreiben (stdout).")
        @Option(help: "Datei mit dem geheimen Schluessel (aus `aktualisierung schluessel`).") var schluessel: String
        @Option(help: "Version, z. B. 0.3.1.") var version: String
        @Option(help: "Adresse, unter der die Archive liegen (ohne Dateiname).") var urlBasis: String
        @Option(help: "Kurzer Text zur Fassung.") var hinweis: String?
        @Option(help: "Tag der Freigabe (JJJJ-MM-TT), Standard heute.") var datum: String?
        @Option(help: "Bisherige Liste, deren Eintraege bleiben.") var alt: String?
        @Argument(help: "Archive filmhort-<version>-<plattform>.tar.gz") var archive: [String]

        func run() async throws {
            guard Version.gueltig(version) else { throw ValidationError("Version \(version) ungueltig") }
            guard let b = Posix.lesen(schluessel, hoechstens: 4096),
                  let seed = Freigabeliste.basis64(String(decoding: b, as: UTF8.self).ohneRand(" \t\n\r")), seed.count == 32 else {
                throw ValidationError("\(schluessel): kein Schluessel (32 Bytes base64)")
            }
            let oeffentlich = Ed25519.oeffentlich(seed: seed)
            if !Freigabeliste.schluessel.contains(oeffentlich) {
                FileHandle.standardError.write(Data("Warnung: dieser Schluessel steht nicht in Freigabeliste.schluessel; Server lehnen die Archive ab.\n".utf8))
            }
            var liste = Freigabeliste.Liste(format: 1, freigaben: [])
            if let alt, let a = Posix.lesen(alt, hoechstens: Freigabeliste.listeHoechstens) {
                liste = try JSONDecoder().decode(Freigabeliste.Liste.self, from: Data(a))
            }
            var eintrag = Freigabeliste.Eintrag(version: version, datum: datum ?? String(Zeitformat.iso(Posix.jetzt).prefix(10)), hinweis: hinweis, archive: [])
            for pfad in archive {
                let name = Posix.dateiname(pfad)
                let praefix = [Produkt.kennung, Produkt.alteKennung].map { "\($0)-\(version)-" }.first { name.hasPrefix($0) }
                    ?? "\(Produkt.kennung)-\(version)-"
                guard name.hasPrefix(praefix), name.hasSuffix(".tar.gz") else { throw ValidationError("\(name): erwartet \(praefix)<plattform>.tar.gz") }
                let plattform = String(name.dropFirst(praefix.count).dropLast(7))
                let (groesse, summe) = try Pruefen.summe(pfad)
                var a = Freigabeliste.Archiv(plattform: plattform, url: urlBasis.hasSuffix("/") ? urlBasis + name : urlBasis + "/" + name,
                                             sha256: summe, groesse: groesse, signatur: "")
                Freigabeliste.signieren(&a, version: version, seed: seed)
                guard Freigabeliste.signaturGueltig(a, version: version, schluessel: [oeffentlich]) else { throw ValidationError("Signatur misslungen") }
                eintrag.archive.append(a)
            }
            liste.freigaben.removeAll { $0.version == version }
            liste.freigaben.insert(eintrag, at: 0)
            let k = JSONEncoder()
            k.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try k.encode(liste), as: UTF8.self))
        }
    }
}
