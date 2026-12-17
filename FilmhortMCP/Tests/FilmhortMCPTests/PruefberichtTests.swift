@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// `GET`/`PUT /titel/{id}/pruefberichte` im Beispielkatalog: Ersetzen nach Schluessel, Regeln fuer
/// `ergebnis` und `menues`, `letzte_pruefung` im Titel, Ereignis `titel.geaendert`.
@Suite("Pruefberichte")
struct PruefberichtTests {
    static func code(_ f: () async throws -> Void) async -> String? {
        do { try await f(); return nil } catch let e as WerkzeugFehler { return e.daten?["code"]?.text ?? "ohne code" } catch { return "\(error)" }
    }

    static func bericht(_ ergebnis: Pruefergebnis = .bestanden, version: String = "1.2.0 (412)",
                        am: Zeitpunkt = "2026-11-08T21:00:00Z") -> Pruefbericht {
        Pruefbericht(dateiId: "dat-0001", geprueftAm: am, geraet: .init(modell: "Shield TV Pro", art: .tv),
                     software: .init(name: "Filmhort", version: version, system: "Android TV 12", engine: "ExoPlayer"),
                     ebenen: [.innen], ergebnis: ergebnis)
    }

    @Test func beispielberichtUndFilter() async throws {
        let k = Katalog(scanSchritt: .zero)
        let alle = try await k.pruefberichte("tit-0001")
        #expect(alle.map(\.id) == ["pb-0001"])
        #expect(try await k.pruefberichte("tit-0001", modell: "Shield TV Pro").isEmpty)
        #expect(try await k.pruefberichte("tit-0001", dateiId: "dat-0001").count == 1)
        #expect(await k.titel("tit-0001")?.letztePruefung?.berichtId == "pb-0001")
        #expect(await k.titel("tit-0004")?.letztePruefung == nil)
        #expect(await Self.code { _ = try await k.pruefberichte("tit-9999") } == "nicht_gefunden")
    }

    @Test func meldenErsetztNachSchluessel() async throws {
        let k = Katalog(scanSchritt: .zero)
        let vorher = await k.letzteEreignisID
        let (a, neu) = try await k.meldePruefbericht("tit-0001", Self.bericht())
        #expect(neu && a.id != nil && a.titelId == "tit-0001")
        #expect(await k.titel("tit-0001")?.letztePruefung?.berichtId == a.id)
        #expect(await k.ereignisse(nach: vorher)?.map(\.typ).contains(.titelGeaendert) == true)

        var spaeter = Self.bericht(am: "2026-11-08T22:00:00Z")
        spaeter.ebenen = [.innen, .aussen]
        let (b, neu2) = try await k.meldePruefbericht("tit-0001", spaeter)
        #expect(!neu2 && b.id == a.id && b.ebenen == [.innen, .aussen])

        let (c, neu3) = try await k.meldePruefbericht("tit-0001", Self.bericht(version: "1.2.1 (420)"))
        #expect(neu3 && c.id != a.id)
        #expect(try await k.pruefberichte("tit-0001").count == 3)
        #expect(try await k.pruefberichte("tit-0001").first?.id == b.id)
    }

    @Test func regelnFuerErgebnisMenuesUndFassung() async throws {
        let k = Katalog(scanSchritt: .zero)
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-0001", Self.bericht(.abweichungen)) } == "ungueltige_anfrage")
        var b = Self.bericht()
        b.abweichungen = [.init(merkmal: "dauer", soll: .zahl(6721), ist: .zahl(6719))]
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-0001", b) } == "ungueltige_anfrage")
        var m = Self.bericht()
        m.menues = .bestanden
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-0001", m) } == "ungueltige_anfrage")
        var f = Self.bericht()
        f.dateiId = "dat-0004"
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-0001", f) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-9999", Self.bericht()) } == "nicht_gefunden")
        // nicht_geprueft darf ohne Abweichungen stehen
        var n = Self.bericht(.nichtGeprueft)
        n.nichtGeprueft = [.init(merkmal: "wiedergabe", grund: "Geraet nicht erreichbar")]
        #expect(await Self.code { _ = try await k.meldePruefbericht("tit-0001", n) } == nil)
    }
}
