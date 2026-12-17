import Foundation
import Testing
@testable import filmhort_server

/// Umbenennung Filmhort -> Cinevia (Server-Sitzung 77): der alte Stand zieht beim ersten Start in den neuen Ordner.
@Suite("Umzug aus dem alten Datenordner")
struct DatenordnerUmzugTests {
    let fm = FileManager.default

    func ordner() throws -> String {
        let o = NSTemporaryDirectory() + "umzug-\(UUID().uuidString)"
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        return o
    }

    func schreibe(_ pfad: String, _ text: String = "x") throws {
        try fm.createDirectory(atPath: (pfad as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: pfad))
    }

    @Test func alterStandZiehtUm() throws {
        let basis = try ordner(); defer { try? fm.removeItem(atPath: basis) }
        let alt = basis + "/filmhort", neu = basis + "/cinevia"
        try schreibe(alt + "/katalog.sqlite", "katalog")
        try schreibe(alt + "/zugang.sqlite", "zugang")
        try schreibe(alt + "/tls/schluessel.pem", "geheim")
        try schreibe(alt + "/einstellungen.json", "{}")
        let e = Umzug.uebernehmen(von: alt, nach: neu)
        #expect(e == .uebernommen(von: alt, eintraege: ["einstellungen.json", "katalog.sqlite", "tls", "zugang.sqlite"]))
        #expect(try String(contentsOfFile: neu + "/katalog.sqlite", encoding: .utf8) == "katalog")
        #expect(try String(contentsOfFile: neu + "/tls/schluessel.pem", encoding: .utf8) == "geheim")
        #expect(!fm.fileExists(atPath: alt + "/katalog.sqlite"))
        #expect(try String(contentsOfFile: alt + "/" + Umzug.hinweisdatei, encoding: .utf8).contains(neu))
        // Zweiter Start: nichts mehr zu tun
        #expect(Umzug.uebernehmen(von: alt, nach: neu) == .nichts)
    }

    @Test func neuerStandBleibt() throws {
        let basis = try ordner(); defer { try? fm.removeItem(atPath: basis) }
        let alt = basis + "/filmhort", neu = basis + "/cinevia"
        try schreibe(alt + "/katalog.sqlite", "alt")
        try schreibe(neu + "/zugang.sqlite", "neu")
        #expect(Umzug.uebernehmen(von: alt, nach: neu) == .nichts)
        #expect(try String(contentsOfFile: alt + "/katalog.sqlite", encoding: .utf8) == "alt")
        #expect(!fm.fileExists(atPath: neu + "/katalog.sqlite"))
    }

    @Test func ohneAltenStandNichts() throws {
        let basis = try ordner(); defer { try? fm.removeItem(atPath: basis) }
        #expect(Umzug.uebernehmen(von: basis + "/fehlt", nach: basis + "/cinevia") == .nichts)
        try schreibe(basis + "/filmhort/web/index.html")   // nur web/, kein Stand
        #expect(Umzug.uebernehmen(von: basis + "/filmhort", nach: basis + "/cinevia") == .nichts)
        #expect(!fm.fileExists(atPath: basis + "/cinevia"))
    }

    /// Was im neuen Ordner schon liegt (web/ aus dem Paket), bleibt; der Rest zieht um.
    @Test func vorhandeneEintraegeBleiben() throws {
        let basis = try ordner(); defer { try? fm.removeItem(atPath: basis) }
        let alt = basis + "/filmhort", neu = basis + "/cinevia"
        try schreibe(alt + "/katalog.sqlite")
        try schreibe(alt + "/web/index.html", "alt")
        try schreibe(neu + "/web/index.html", "neu")
        #expect(Umzug.uebernehmen(von: alt, nach: neu) == .uebernommen(von: alt, eintraege: ["katalog.sqlite"]))
        #expect(try String(contentsOfFile: neu + "/web/index.html", encoding: .utf8) == "neu")
        #expect(fm.fileExists(atPath: alt + "/web/index.html"))
    }

    /// Ein alter Server laeuft noch (haelt die Sperre): nichts verschieben.
    @Test func laufenderAlterServer() throws {
        let basis = try ordner(); defer { try? fm.removeItem(atPath: basis) }
        let alt = basis + "/filmhort", neu = basis + "/cinevia"
        try schreibe(alt + "/katalog.sqlite")
        let fd = try #require(Sicherung.sperren(alt)); defer { close(fd) }
        guard case let .nichtMoeglich(von, grund) = Umzug.uebernehmen(von: alt, nach: neu) else { Issue.record("erwartet nichtMoeglich"); return }
        #expect(von == alt && grund.contains("laeuft noch"))
        #expect(fm.fileExists(atPath: alt + "/katalog.sqlite"))
    }

    @Test func nurStandardordnerZiehenUm() {
        #expect(Umzug.alterOrdner(fuer: Konfiguration.systemverzeichnis) == "/var/lib/filmhort")
        #expect(Konfiguration.systemverzeichnis == "/var/lib/cinevia")
        #expect(Umzug.alterOrdner(fuer: Konfiguration.benutzerverzeichnis)?.hasSuffix("/.filmhort") == true)
        #expect(Umzug.alterOrdner(fuer: "/tmp/eigene-daten") == nil)
        #expect(Konfiguration.mitAltemOrt("/tmp/x/konfiguration.json") == "/tmp/x/konfiguration.json")
    }
}
