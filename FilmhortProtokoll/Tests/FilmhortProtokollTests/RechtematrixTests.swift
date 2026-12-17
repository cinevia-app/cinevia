#if canImport(Foundation)
import FilmhortProtokoll
import Foundation
import Testing

/// protokoll/rechte.md ist die Ausgabe von `Rechtematrix.markdown()`.
@Suite struct RechtematrixSeiteTests {
    @Test func seiteAktuell() throws {
        let pfad = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../protokoll/rechte.md")
        let soll = Rechtematrix.markdown()
        if ProcessInfo.processInfo.environment["FILMHORT_GOLDEN"] == "schreiben" { try soll.write(to: pfad, atomically: true, encoding: .utf8) }
        #expect((try? String(contentsOf: pfad, encoding: .utf8)) == soll, "rechte.md veraltet: FILMHORT_GOLDEN=schreiben swift test --filter Rechtematrix")
    }

    @Test func erwartungen() {
        let z = Rechtematrix.Zeile("DELETE", "/geraete/{geraet_id}", .eigenesOderVerwalten(.lesen))
        #expect(z.erwartet(nil) == .status(401) && z.erwartet([.abspielen]) == .status(403))
        #expect(z.erwartet([.lesen]) == .status(403) && z.erwartet([.lesen, .verwalten]) == .durch)
        #expect(z.beispiel(geraet: "ger-9") == "/geraete/ger-9")
        // jede Operation genau einmal
        let schluessel = Rechtematrix.zeilen.map { $0.methode + " " + $0.pfad }
        #expect(Set(schluessel).count == schluessel.count)
    }
}
#endif
