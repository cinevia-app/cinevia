import Testing
@testable import FilmhortKern

/// Kleines ISO von Hand: eine Datei aus drei Extents (wie ISO Level 3 fuer Dateien > 4 GB),
/// Verzeichnissaetze ueber eine Sektorgrenze.
@Suite("ISO 9660 (synthetisch)")
struct ISO9660Tests {
    static func both32(_ v: UInt32) -> [UInt8] { le32(v) + [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func both16(_ v: UInt16) -> [UInt8] { le16(v) + [UInt8(v >> 8), UInt8(v & 0xFF)] }

    static func satz(_ name: [UInt8], lage: UInt32, laenge: UInt32, flags: UInt8) -> [UInt8] {
        var s: [UInt8] = [0, 0] + both32(lage) + both32(laenge) + [UInt8](repeating: 0, count: 7)
        s += [flags, 0, 0] + both16(1) + [UInt8(name.count)] + name
        if s.count % 2 == 1 { s.append(0) }
        s[0] = UInt8(s.count)
        return s
    }

    static func abbild() -> (Speicherleser, [UInt8]) {
        var d = [UInt8](repeating: 0, count: 2048 * 64)
        let teil = 2048 * 3
        let inhalt = (0..<(3 * teil)).map { UInt8(($0 * 7) % 256) }
        // Wurzel bei Sektor 20 (2 Sektoren), Daten der Teile bei 30, 40, 50.
        var wurzel = satz([0], lage: 20, laenge: 4096, flags: 2) + satz([1], lage: 20, laenge: 4096, flags: 2)
        for i in 0..<20 { wurzel += satz(Array("DATEI\(i < 10 ? "0" : "")\(i).TXT;1".utf8), lage: 60, laenge: 5, flags: 0) }
        // Sektorgrenze: auffuellen, Rest in Sektor 21.
        let ersterSektor = wurzel.count
        wurzel += [UInt8](repeating: 0, count: 2048 - ersterSektor)
        for (k, lage) in [UInt32(30), 40, 50].enumerated() {
            wurzel += satz(Array("GROSS.M2TS;1".utf8), lage: lage, laenge: UInt32(teil), flags: k < 2 ? 0x80 : 0)
        }
        d.setze(20 * 2048, wurzel)
        for (k, lage) in [30, 40, 50].enumerated() { d.setze(lage * 2048, Array(inhalt[(k * teil)..<((k + 1) * teil)])) }
        d.setze(60 * 2048, Array("hallo".utf8))
        var pvd: [UInt8] = [1] + Array("CD001".utf8) + [1]
        pvd += [UInt8](repeating: 0, count: 2048 - pvd.count)
        pvd.setze(40, Array("SYNTH".utf8) + [UInt8](repeating: 0x20, count: 27))
        pvd.setze(80, both32(64)); pvd.setze(128, both16(2048))
        pvd.setze(156, satz([0], lage: 20, laenge: 4096, flags: 2))
        d.setze(16 * 2048, pvd)
        d.setze(17 * 2048, [255] + Array("CD001".utf8) + [1])
        return (Speicherleser(d), inhalt)
    }

    @Test func mehrfachExtentUndSektorgrenze() async throws {
        let (leser, inhalt) = Self.abbild()
        let iso = try await ISO9660.oeffnen(leser)
        #expect(iso.bezeichnung == "SYNTH")
        let kinder = try await iso.inhalt(von: iso.wurzel)
        #expect(kinder.count == 21)
        #expect(kinder[0].name == "DATEI00.TXT")
        let gross = try #require(kinder.first { $0.name == "GROSS.M2TS" })
        #expect(gross.groesse == UInt64(inhalt.count))
        #expect(gross.abschnitte.count == 3)
        #expect(try await iso.datei(gross).lies(0..<gross.groesse) == inhalt)
        let klein = try await iso.eintrag(pfad: "/datei05.txt")
        #expect(try await iso.datei(klein).lies(0..<5) == Array("hallo".utf8))
    }
}
