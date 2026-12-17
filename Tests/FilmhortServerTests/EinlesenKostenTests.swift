import Foundation
import Testing
import FilmhortKern
import NIOConcurrencyHelpers
@testable import filmhort_server

/// Messung, was ein voller Durchlauf kostet (Server-Sitzung 36, Auftrag 30 Punkt 3, docs/server.md "Einlesen
/// schonen"). Laeuft nur mit `FILMHORT_MESSEN=1` und liest die Testmedien (`pruefen/testmedien.sh`) und, wenn
/// vorhanden, Abbilder aus `~/Testdaten` (als APFS-Klon in einer eigenen Quelle, nichts wird veraendert).
///
///     FILMHORT_MESSEN=1 scripts/zeitgrenze 1800 swift test -c release -Xswiftc -enable-testing --filter EinlesenKostenTests
@Suite("Einlesen: Kosten messen", .serialized, .timeLimit(.minutes(10)),
       .enabled(if: ProcessInfo.processInfo.environment["FILMHORT_MESSEN"] != nil))
struct EinlesenKostenTests {
    static let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    static let abbilder = ["gattaca.img", "the-loved-ones.img"]

    /// Quelle aus Klonen (`cp -c`): Testmedien-Dateien und die Abbilder.
    func quelleAnlegen(_ v: String) throws -> String {
        let q = v + "/quelle"
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        let tm = Self.wurzel + "/pruefen/testmedien"
        var quellen = ((try? FileManager.default.contentsOfDirectory(atPath: tm)) ?? [])
            .filter { ["mkv", "m2ts", "mp4", "iso", "img"].contains(($0 as NSString).pathExtension) }.map { tm + "/" + $0 }
        let td = NSHomeDirectory() + "/Testdaten"
        quellen += Self.abbilder.map { td + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
        for p in quellen {
            let ziel = q + "/" + (p as NSString).lastPathComponent
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: "/bin/cp")
            pr.arguments = ["-c", p, ziel]
            try pr.run(); pr.waitUntilExit()
            #expect(pr.terminationStatus == 0, "cp -c \(p)")
        }
        return q
    }

    @Test func technikPruefsummenUndLeerlauf() async throws {
        try await mitTempVerzeichnis { v in
            let q = try quelleAnlegen(v)
            let dateien = try FileManager.default.contentsOfDirectory(atPath: q).sorted()
            try #require(!dateien.isEmpty, "keine Testmedien: pruefen/testmedien.sh")
            var zeilen = ["| Datei | Groesse | Zugriffe | gelesen | Zeit | Wartezeit bei Stream (gerechnet) |", "|---|---|---|---|---|---|"]
            for d in dateien {
                let pfad = q + "/" + d
                let g = UInt64((try FileManager.default.attributesOfItem(atPath: pfad)[.size] as? NSNumber)?.int64Value ?? 0)
                // Zaehlen ohne Stream, dazu dieselben Zugriffe gegen eine Bremse mit Stream und Uhr ohne Schlaf
                let zaehler = Lesebremse(streamLaeuft: { false })
                let uhr = NIOLockedValueBox(0.0)
                let mitStream = Lesebremse(streamLaeuft: { true }, uhr: { uhr.withLockedValue { $0 } },
                                           schlafen: { s in uhr.withLockedValue { $0 += s } })
                let start = Date()
                _ = try? await Technikleser.lies(pfad: pfad, groesse: g) { p in
                    MessLeser(GebremsterLeser(try LokaleDatei(pfad: p), bremse: zaehler, art: .technik), mitStream)
                }
                let zeit = Date().timeIntervalSince(start)
                let s = zaehler.momentaufnahme()
                let zeile = "| \(d) | \(mb(g)) | \(s.zugriffe[.technik] ?? 0) | \(mb(s.bytes[.technik] ?? 0)) | "
                              + "\(String(format: "%.3f s", zeit)) | \(String(format: "%.2f s", mitStream.momentaufnahme().gewartet)) |"
                zeilen.append(zeile)
                print(zeile)
            }
            // Ganzer Lauf: erst mit Technik, dann ohne Aenderung (das, was der Beobachter nach 60 s Ruhe ausloest)
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            katalog.sidecarsAn = false
            katalog.lesebremse = Lesebremse(streamLaeuft: { false })
            var t0 = Date()
            let e1 = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            let voll = Date().timeIntervalSince(t0)
            t0 = Date()
            let e2 = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            let leer = Date().timeIntervalSince(t0)
            let h = katalog.lesebremse!.momentaufnahme()
            zeilen.append("")
            zeilen.append("Einlesen voll: \(e1.gesamt) Dateien, Technik von \(e1.technikGelesen), \(String(format: "%.2f s", voll)); "
                          + "Kopfsummen \(mb(h.bytes[.kopfsumme] ?? 0)) in \(h.zugriffe[.kopfsumme] ?? 0) Zugriffen")
            zeilen.append("Einlesen ohne Aenderung: \(e2.gesamt) Dateien, Technik von \(e2.technikGelesen), \(String(format: "%.3f s", leer))")
            print(zeilen.suffix(3).joined(separator: "\n"))
            // Pruefsummen: SHA-256 ueber jede Datei bis 5 GB am Stueck (die grossen Abbilder dauern im Debug-Bau zu lange)
            var bytes: UInt64 = 0
            t0 = Date()
            for d in dateien {
                let pfad = q + "/" + d
                guard let i = Posix.info(pfad), i.groesse < 5_000_000_000 else { continue }
                let s = await Katalog.pruefsumme(pfad, groesse: i.groesse, geaendert: i.geaendert) { _ in true }
                if s != nil { bytes += i.groesse }
            }
            let pz = Date().timeIntervalSince(t0)
            zeilen.append("Pruefsummen: \(mb(bytes)) in \(String(format: "%.1f s", pz)) (\(mb(UInt64(Double(bytes) / max(pz, 0.001))))/s)")
            print(zeilen.last!)
            #expect(e1.technikGelesen == dateien.count && e2.technikGelesen == 0)
        }
    }

    func mb(_ b: UInt64) -> String { b >= 1 << 20 ? String(format: "%.1f MiB", Double(b) / 1_048_576) : String(format: "%.0f KiB", Double(b) / 1024) }
}

/// Reicht die Zugriffe zusaetzlich an eine zweite Bremse weiter (Rechnung "mit Stream" ohne zu warten).
final class MessLeser: Bereichsleser {
    let basis: GebremsterLeser
    let zweite: Lesebremse
    private let ende = NIOLockedValueBox<UInt64?>(nil)
    var groesse: UInt64 { basis.groesse }
    init(_ basis: GebremsterLeser, _ zweite: Lesebremse) { self.basis = basis; self.zweite = zweite }
    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        let d = try await basis.lies(bereich)
        let folgt = ende.withLockedValue { e in defer { e = bereich.upperBound }; return e == bereich.lowerBound }
        await zweite.gelesen(d.count, .technik, folgt: folgt)
        return d
    }
}
