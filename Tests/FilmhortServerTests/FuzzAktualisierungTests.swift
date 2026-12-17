import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias F = FuzzLeserTests
private typealias T = AktualisierungTests

/// Mutations-Tests der Selbstaktualisierung (Auftrag 29 Punkt 3), wie `FuzzLeserTests` (fester Keim,
/// `FILMHORT_FUZZ=1` lang, `FILMHORT_FUZZ_KEIM`, `FILMHORT_FUZZ_FALL`): Freigabeliste aus dem Kanal (Bytes und
/// Felder), Versionen, `auftrag.json` mit Signaturpruefung (Helfer als root) und das Archiv beim Entpacken im
/// Weg `selbst`. Erwartet: kein Absturz, hoechstens 5 s je Fall, was angezeigt wird bleibt kurz, und ein
/// kaputtes Archiv tauscht nichts.
@Suite("Mutations-Tests der Selbstaktualisierung", .serialized, .timeLimit(.minutes(30)))
struct FuzzAktualisierungTests {
    static let x = [UInt8](repeating: 7, count: 1000)
    static let basisListe: [UInt8] = T.liste([
        .init(version: "0.4.0", datum: "2026-12-01", hinweis: "Neu: Befunde", archive: [T.archiv("0.4.0", "https://a.example/0.4.0.tar.gz", x),
                                                                                           T.archiv("0.4.0", "https://a.example/x.tar.gz", x, plattform: "linux-x86_64")]),
        .init(version: "0.3.1-rc.2", archive: [T.archiv("0.3.1-rc.2", "http://b/1", x)]),
    ])

    /// Bytes der Liste: Erzeugt wird die Laenge des Hinweises (Grenze 500). Nur das Lesen; die Ed25519-Pruefung
    /// mit kaputten Feldern fuzzt `auftragMitSignatur` (im Debug-Bau unter CI-Last dauert eine Pruefung Sekunden).
    @Test func listeAlsBytes() async throws {
        try await F.pruefe("freigabeliste", Self.basisListe, grenze: Freigabeliste.hinweisHoechstens) { m in
            guard let n = try Freigabeliste.neueste(m, aktuell: "0.3.0", plattform: T.pl) else { return 1 }
            #expect(Version.gueltig(n.0.version) && Freigabeliste.urlGueltig(n.1.url))
            return max(1, n.0.hinweis?.count ?? 0)
        }
    }

    nonisolated(unsafe) static let boeseWerte: [Any] = [
        "", " ", "0.3.0", "9.9.9", "0.4.0-rc.01", "+1.0.0", "1.0.0\n", String(repeating: "9", count: 400), "\u{0}", "\u{1B}[2J",
        String(repeating: "Ä", count: 5000), "https://", "http://a b", "javascript:alert(1)", "../../../etc/passwd",
        "linux-aarch64", "macos-aarch64", T.pl, String(repeating: "f", count: 64), String(repeating: "\u{FF10}", count: 64),
        "AAAA", String(repeating: "A", count: 88), -1, 0, 1, Int.max, Int.min, 512 << 20, (512 << 20) + 1, 1.5, true, NSNull(),
        [String](), ["a": 1],
    ]

    /// Felder der Liste: ein Feld (Version, Datum, Hinweis, Plattform, Adresse, Summe, Groesse, Signatur, Format)
    /// bekommt einen boesen Wert oder faellt weg.
    @Test func listeAlsFelder() async throws {
        var z = F.Zufall(s: F.keim ^ 0xF0E1)
        let faelle = F.lang ? 20000 : 600
        var arten: [String: Int] = [:]
        var funde: [String] = []
        for fall in 0..<faelle {
            var j = try #require(try JSONSerialization.jsonObject(with: Data(Self.basisListe)) as? [String: Any])
            var freigaben = j["freigaben"] as! [[String: Any]]
            let fi = Int.random(in: 0..<freigaben.count, using: &z)
            var archive = freigaben[fi]["archive"] as! [[String: Any]]
            let ai = Int.random(in: 0..<archive.count, using: &z)
            let wert = Self.boeseWerte.randomElement(using: &z)!
            let weg = Int.random(in: 0..<8, using: &z) == 0
            switch Int.random(in: 0..<9, using: &z) {
            case 0: freigaben[fi]["version"] = weg ? nil : wert
            case 1: freigaben[fi]["datum"] = weg ? nil : wert
            case 2: freigaben[fi]["hinweis"] = weg ? nil : wert
            case 3: archive[ai]["plattform"] = weg ? nil : wert
            case 4: archive[ai]["url"] = weg ? nil : wert
            case 5: archive[ai]["sha256"] = weg ? nil : wert
            case 6: archive[ai]["groesse"] = weg ? nil : wert
            case 7: archive[ai]["signatur"] = weg ? nil : wert
            default: j["format"] = weg ? nil : wert
            }
            freigaben[fi]["archive"] = archive
            j["freigaben"] = freigaben
            let b = Array(try JSONSerialization.data(withJSONObject: j))
            if let n = F.nurFall, n != fall { continue }
            let start = Date()
            do {
                if let n = try Freigabeliste.neueste(b, aktuell: "0.3.0", plattform: T.pl) {
                    arten["neu", default: 0] += 1
                    if !Version.gueltig(n.0.version) || !Freigabeliste.urlGueltig(n.1.url) || (n.0.hinweis?.count ?? 0) > Freigabeliste.hinweisHoechstens
                        || n.0.datum.map(Freigabeliste.datumGueltig) == false || !(1...Freigabeliste.archivHoechstens).contains(n.1.groesse) {
                        funde.append("Fall \(fall): \(n.0.version) \(n.1.url.prefix(40)) \(n.1.groesse)")
                    }
                    // Ed25519 nur, wenn ein signiertes Feld anders ist (im Debug-Bau der CI kostet eine Pruefung Sekunden)
                    let original = n.1.groesse == Self.x.count && n.1.sha256 == hex(SHA256.hash(Self.x)).lowercased()
                        && ["0.4.0", "0.3.1-rc.2"].contains(n.0.version) && [T.pl, "linux-x86_64"].contains(n.1.plattform)
                    if !original, Freigabeliste.signaturGueltig(n.1, version: n.0.version, schluessel: [T.schluessel]) {
                        funde.append("Fall \(fall): Signatur gilt fuer veraenderte Felder")
                    }
                } else { arten["keine", default: 0] += 1 }
            } catch { arten[String(describing: type(of: error)), default: 0] += 1 }
            if Date().timeIntervalSince(start) > 60 { funde.append("Fall \(fall): zu langsam") }
        }
        print("Fuzz freigabeliste-felder: \(faelle) Faelle, \(arten.sorted { $0.key < $1.key })")
        #expect(funde.isEmpty, "\(funde.prefix(20).joined(separator: "\n"))")
    }

    /// Versionen: kein Absturz; gueltige sind ASCII, `neuer` ist nie in beide Richtungen wahr.
    @Test func versionen() async throws {
        try await F.pruefe("versionen", Array("0.10.2-rc.3".utf8), grenze: 64) { m in
            let v = String(decoding: m, as: UTF8.self)
            for b in ["0.3.0", "0.10.2", "0.10.2-rc.4", v] {
                #expect(!(Version.neuer(v, als: b) && Version.neuer(b, als: v)), "\(v) / \(b)")
            }
            if Version.gueltig(v) {
                #expect(v.utf8.allSatisfy { $0 < 128 } && v.utf8.count <= 64, "\(v)")
                return v.utf8.count
            }
            return 1
        }
    }

    /// `auftrag.json` fuer den Helfer (root): Dekodieren und Ed25519-Pruefung mit kaputten Signaturen,
    /// Schluesseln und Summen stuerzen nicht ab; nur das Original besteht.
    @Test func auftragMitSignatur() async throws {
        let a = T.archiv("0.4.0", "", Self.x)
        let auftrag = Aktualisierer.Auftrag(version: "0.4.0", plattform: T.pl, archiv: "/var/lib/filmhort/aktualisierung/a.tar.gz",
                                            sha256: a.sha256, groesse: a.groesse, signatur: a.signatur)
        let basis = Array(try JSONEncoder().encode(auftrag))
        // Ed25519 kostet je Pruefung gleich viel (im Debug-Bau der CI bis etwa 5 s); 60 s faengt trotzdem jedes Haengen.
        try await F.pruefe("auftrag", basis, grenze: 1, sekunden: 60) { m in
            let b = try JSONDecoder().decode(Aktualisierer.Auftrag.self, from: Data(m))
            let f = Freigabeliste.Archiv(plattform: b.plattform, url: "", sha256: b.sha256, groesse: b.groesse, signatur: b.signatur)
            let gut = Freigabeliste.signaturGueltig(f, version: b.version, schluessel: [T.schluessel])
            if gut && (b.version != "0.4.0" || b.plattform != T.pl || b.sha256.lowercased() != a.sha256 || b.groesse != a.groesse) { return 2 }
            return 1
        }
    }

    /// Das Archiv im Weg `selbst` (ohne Signatur, die schuetzt davor; hier zaehlt, dass Entpacken und Pruefen
    /// mit jedem Archiv zurechtkommen): kaputtes gzip, abgeschnittene oder veraenderte tar-Koepfe. Erzeugt wird
    /// 2, wenn getauscht wurde, obwohl das Archiv veraendert war und die neue Fassung nicht startet, sonst 1.
    @Test func archivBeimEntpacken() async throws {
        try await mitTempVerzeichnis { v in
            let basis = try T.baueArchiv("0.9.0", in: v)
            let faelle = F.lang ? 2000 : 60
            try await F.pruefe("archiv", basis, faelle: faelle, grenze: 1) { m in
                let fall = v + "/fall-\(UUID().uuidString)"
                defer { try? FileManager.default.removeItem(atPath: fall) }
                let (programm, web) = try T.installation(fall + "/inst")
                try Posix.ordnerAnlegen(fall + "/daten")
                try Posix.schreibeAtomar(fall + "/archiv.tar.gz", m)
                var u = Aktualisierer.Umgebung(kanal: "", ordner: fall + "/daten", version: "0.3.0", schluessel: [], programm: programm, webOrdner: web)
                u.unterSystemd = false
                do {
                    try Selbsttausch(umgebung: u, ziel: "0.9.0", plattform: T.pl, archiv: fall + "/archiv.tar.gz").ausfuehren()
                } catch is Selbsttausch.Fehler {
                    // nichts getauscht, nichts liegen geblieben
                    guard T.text(programm).contains("echo 0.3.0"), Posix.info(programm + ".alt") == nil,
                          Posix.info(fall + "/daten/entpackt") == nil else { return 2 }
                    throw Abbruch()
                }
                return T.text(programm).contains("echo 0.9.0") ? 1 : 2
            }
        }
    }

    struct Abbruch: Error {}
}
