import Foundation
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Zwischenspeicher mit Grenzen, Freigabe nach Leerlauf und `filmhort_speicher_*` (Server-Sitzung 29).
@Suite("Speicher", .serialized, .timeLimit(.minutes(3)))
struct SpeicherTests {
    static func spur(_ n: Int, bytes: Int) -> Untertitel.Spur {
        Untertitel.Spur(codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil,
                        eintraege: (0..<n).map { Untertitel.Eintrag(start: Int64($0), ende: Int64($0 + 1), daten: [UInt8](repeating: 1, count: bytes)) })
    }

    @Test func untertitelspurenNachLeerlaufLeer() async throws {
        let a = Untertitel.Ablage(lesen: { _, _, _ in Self.spur(100, bytes: 1000) })
        let leer = await a.speicherstaende(jetzt: Anfragegrenze.uhr())
        #expect(leer == [Speicherstand(name: "untertitel_spuren", eintraege: 0, bytes: 0, grenzeEintraege: 8, grenzeBytes: 48 << 20, leerlauf: nil)])
        _ = try await a.spur("/x.mkv", groesse: 1, geaendert: 1, nummer: 3)
        let jetzt = Anfragegrenze.uhr()
        let s = try #require(await a.speicherstaende(jetzt: jetzt).first)
        #expect(s.eintraege == 1 && (s.bytes ?? 0) >= 100_000 && (s.bytes ?? 0) < 120_000)
        #expect(await a.leeren(nachLeerlauf: 300, jetzt: jetzt + 299) == 0)
        #expect(await a.speicherstaende(jetzt: jetzt).first?.eintraege == 1)
        #expect(await a.leeren(nachLeerlauf: 300, jetzt: jetzt + 301) == s.bytes)
        #expect(await a.speicherstaende(jetzt: jetzt).first?.eintraege == 0)
        // ein Abruf setzt den Leerlauf zurueck
        _ = try await a.spur("/x.mkv", groesse: 1, geaendert: 1, nummer: 3)
        #expect(await a.leeren(nachLeerlauf: 300, jetzt: Anfragegrenze.uhr() + 10) == 0)
    }

    @Test func untertitelspurenGrenzen() async throws {
        let a = Untertitel.Ablage(lesen: { _, n, _ in Self.spur(10, bytes: n == 99 ? 3 << 20 : 100) })
        for n in 0..<10 { _ = try await a.spur("/x.mkv", groesse: 1, geaendert: 1, nummer: n) }
        #expect(await a.speicherstaende(jetzt: Anfragegrenze.uhr()).first?.eintraege == 8)
        // zwei grosse Spuren ueber 48 MB: die aeltere geht
        _ = try await a.spur("/a.mkv", groesse: 1, geaendert: 1, nummer: 99)
        _ = try await a.spur("/b.mkv", groesse: 1, geaendert: 1, nummer: 99)
        let s = try #require(await a.speicherstaende(jetzt: Anfragegrenze.uhr()).first)
        #expect((s.bytes ?? 0) <= 48 << 20 && (s.bytes ?? 0) > 30 << 20)
    }

    /// Bildspuren aus MKV liegen nach dem ersten Lesen in der Ablage: nach dem Leeren (oder einem Neustart)
    /// liest der Server die Datei nicht noch einmal. Textspuren bleiben nur im Arbeitsspeicher.
    @Test func bildspurAusDerAblage() async throws {
        let ordner = NSTemporaryDirectory() + "filmhort-speicher-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: ordner) }
        final class Zaehler: @unchecked Sendable { let l = NSLock(); var n = 0; func eins() { l.lock(); n += 1; l.unlock() } }
        let z = Zaehler()
        let lesen: Untertitel.Ablage.Lesen = { _, nummer, _ in
            z.eins()
            var s = Self.spur(5, bytes: 300)
            s.codecID = nummer == 1 ? "S_TEXT/UTF8" : "S_HDMV/PGS"
            s.codecPrivate = [9, 8]
            s.sprache = "ger"
            s.eintraege[2].daten = [1, 2, 3]
            return s
        }
        let a = Untertitel.Ablage(ordner: ordner, lesen: lesen)
        let erste = try await a.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 4)
        _ = try await a.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 1)
        #expect(z.n == 2)
        #expect(await a.leeren(nachLeerlauf: 0, jetzt: Anfragegrenze.uhr() + 1) > 0)
        let zweite = try await a.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 4)
        #expect(z.n == 2, "Bildspur kam nicht aus der Ablage")
        #expect(zweite.codecID == "S_HDMV/PGS" && zweite.codecPrivate == [9, 8] && zweite.sprache == "ger")
        #expect(zweite.eintraege.map(\.daten) == erste.eintraege.map(\.daten))
        #expect(zweite.eintraege.map(\.start) == erste.eintraege.map(\.start) && zweite.eintraege.map(\.ende) == erste.eintraege.map(\.ende))
        // ein neuer Server mit derselben Ablage: auch nicht
        let b = Untertitel.Ablage(ordner: ordner, lesen: lesen)
        _ = try await b.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 4)
        #expect(z.n == 2)
        // Textspur und geaenderte Datei: neu gelesen
        _ = try await b.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 1)
        _ = try await b.spur("/x.mkv", groesse: 7, geaendert: 2, nummer: 4)
        #expect(z.n == 4)
        #expect(b.strom.belegt() > 0)
    }

    /// Befund 8 (Lauf 26): auch der allererste Abruf einer MKV-Bildspur wartet nicht bis zum Leseende, sondern
    /// bekommt nach `warten` `wirdGelesen` mit Fortschritt; das Lesen laeuft im Hintergrund in die Ablage.
    /// Deterministisch: der Leser meldet seinen Beginn und liest erst weiter, wenn der Test es freigibt.
    @Test func bildspurAusMKVErstAbrufWirdGelesen() async throws {
        let ordner = NSTemporaryDirectory() + "filmhort-speicher-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: ordner) }
        let (begonnen, beginn) = AsyncStream<Void>.makeStream()
        let (frei, freigeben) = AsyncStream<Void>.makeStream()
        final class Zaehler: @unchecked Sendable { let l = NSLock(); var n = 0; func eins() { l.lock(); n += 1; l.unlock() } }
        let z = Zaehler()
        let lesen: Untertitel.Ablage.Lesen = { _, nummer, stand in
            z.eins()
            stand?.setze(40, 100)
            beginn.yield()
            for await _ in frei { break }
            var s = Self.spur(3, bytes: 50)
            s.codecID = nummer == 1 ? "S_TEXT/UTF8" : "S_HDMV/PGS"
            return s
        }
        let a = Untertitel.Ablage(ordner: ordner, warten: .milliseconds(50), lesen: lesen)
        let technik = Technik(container: .mkv, untertitel: [UntertitelSpur(spur: 1, format: .srt), UntertitelSpur(spur: 2, format: .pgs)])
        func abruf() async throws -> Untertitel.Spur { try await a.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 2, technik: technik) }
        await #expect(throws: Stromuntertitel.Fehler.self) { try await abruf() }
        for await _ in begonnen { break }
        // jetzt laeuft das Lesen sicher: Fortschritt des Lesers, nichts davor
        await #expect(throws: Stromuntertitel.Fehler.wirdGelesen(anteil: 0.4, vor: 0)) { try await abruf() }
        #expect(z.n == 1, "zweiter Abruf hat ein zweites Lesen gestartet")
        freigeben.yield()
        var fertig: Untertitel.Spur?
        let ende = ContinuousClock.now + .seconds(60)
        while fertig == nil, ContinuousClock.now < ende {
            do { fertig = try await abruf() } catch Stromuntertitel.Fehler.wirdGelesen { continue }
        }
        let s = try #require(fertig)
        #expect(s.codecID == "S_HDMV/PGS" && s.eintraege.count == 3 && z.n == 1)
        #expect(a.strom.abgelegt("/x.mkv|7|1||2", kennung: 2) != nil, "Spur nicht in der Ablage")
        // Textspur derselben Datei: weiter direkt gelesen, ohne 503
        freigeben.yield()
        #expect(try await a.spur("/x.mkv", groesse: 7, geaendert: 1, nummer: 1, technik: technik).codecID == "S_TEXT/UTF8")
        #expect(z.n == 2)
    }

    @Test func bilderNachLeerlaufLeer() async {
        let b = Bilduntertitel.Bilder()
        _ = await b.png("a") { [UInt8](repeating: 0, count: 3000) }
        _ = await b.png("b") { [UInt8](repeating: 0, count: 2000) }
        let jetzt = Anfragegrenze.uhr()
        let s = await b.speicherstaende(jetzt: jetzt)
        #expect(s.first?.name == "untertitel_bilder" && s.first?.eintraege == 2 && s.first?.grenzeBytes == 4 << 20)
        #expect((s.first?.bytes ?? 0) >= 5000)
        #expect(await b.leeren(nachLeerlauf: 300, jetzt: jetzt + 1) == 0)
        #expect(await b.leeren(nachLeerlauf: 300, jetzt: jetzt + 300) >= 5000)
        #expect(await b.speicherstaende(jetzt: jetzt).first?.eintraege == 0)
    }

    @Test func leereAblagenMelden() async {
        let jetzt = Anfragegrenze.uhr()
        let h = await HLS.Ablage().speicherstaende(jetzt: jetzt)
        #expect(h == [Speicherstand(name: "hls_index", eintraege: 0, bytes: 0, grenzeEintraege: 8, leerlauf: nil)])
        let a = Abbildablage()
        #expect(a.speicherstaende(jetzt: jetzt).map(\.name) == ["abbilder", "titelstroeme"])
        #expect(a.leeren(nachLeerlauf: 300, jetzt: jetzt + 1000) == 0)
    }

    @Test func smapsLesen() {
        let t = "55d0 rw-p 00000000 00:00 0 [rollup]\nRss:              202320 kB\nAnonymous:        185600 kB\nLazyFree:          20480 kB\n"
        let r = Speicher.smaps(t)
        #expect(r.anonym == 185600 * 1024 && r.lazyFree == 20480 * 1024)
        #expect(Speicher.smaps(nil).anonym == nil && Speicher.smaps("kaputt").lazyFree == nil)
        #expect(Speicher.vmHWM("Name:\tx\nVmPeak:\t  900 kB\nVmHWM:\t  204000 kB\nVmRSS:\t 1 kB\n") == 204000 * 1024)
        #expect(Speicher.vmHWM("VmRSS: 5 kB") == nil)
        let p = Speicher.prozess()
        #if canImport(Darwin)
        #expect(p.heap ?? 0 > 0 && p.anonym == nil && p.rssSpitze == nil)
        #endif
        #expect(p.sqlite == nil || p.sqlite! > 0)
    }

    @Test func textformat() {
        var a = Messwerte.Abruf(version: "0.3.0", laufzeit: 1)
        a.speicher = [Speicherstand(name: "untertitel_spuren", eintraege: 2, bytes: 1000, grenzeEintraege: 8, grenzeBytes: 96 << 20, leerlauf: 12.7),
                      Speicherstand(name: "abbilder", eintraege: 1, grenzeEintraege: 8, leerlauf: nil)]
        a.prozess = Speicher.Prozess(anonym: 5, lazyFree: 6, heap: nil, sqlite: 7)
        a.untertitelAblage = (123, 512 << 20)
        let w = MetrikenTests.werte(Messwerte.text(Messwerte.Stand(), a))
        #expect(w["filmhort_speicher_zwischenspeicher_eintraege{speicher=\"untertitel_spuren\"}"] == 2)
        #expect(w["filmhort_speicher_zwischenspeicher_eintraege{speicher=\"abbilder\"}"] == 1)
        #expect(w["filmhort_speicher_zwischenspeicher_bytes{speicher=\"untertitel_spuren\"}"] == 1000)
        #expect(w["filmhort_speicher_zwischenspeicher_bytes{speicher=\"abbilder\"}"] == nil)
        #expect(w["filmhort_speicher_zwischenspeicher_grenze_bytes{speicher=\"untertitel_spuren\"}"] == Double(96 << 20))
        #expect(w["filmhort_speicher_zwischenspeicher_grenze_eintraege{speicher=\"abbilder\"}"] == 8)
        #expect(w["filmhort_speicher_zwischenspeicher_leerlauf_sekunden{speicher=\"untertitel_spuren\"}"] == 12)
        #expect(w["filmhort_speicher_zwischenspeicher_leerlauf_sekunden{speicher=\"abbilder\"}"] == nil)
        #expect(w["filmhort_speicher_anonym_bytes"] == 5 && w["filmhort_speicher_lazyfree_bytes"] == 6 && w["filmhort_speicher_sqlite_bytes"] == 7)
        #expect(w["filmhort_speicher_heap_bytes"] == nil)
        #expect(w["filmhort_speicher_ablage_bytes{ablage=\"untertitel\"}"] == 123)
        #expect(w["filmhort_speicher_ablage_grenze_bytes{ablage=\"untertitel\"}"] == Double(512 << 20))
    }

    /// Ueber HTTP: `/metrics` nennt alle Zwischenspeicher; nach Leerlauf leert der Server die Untertitelspur.
    @Test func ueberHTTP() async throws {
        try await HTTPTests.mitServer { u in
            let (_, messen) = try u.dienste.zugang.anlegen(name: "Prometheus", rechte: [.messen], jetzt: Posix.jetzt)
            func metriken() async throws -> [String: Double] {
                let m = try await HTTPTests.curl(u, "/api/v1/metrics", ["-H", "Authorization: Bearer \(messen)"], anmelden: false)
                #expect(m.status == 200)
                return MetrikenTests.werte(String(decoding: m.koerper, as: UTF8.self))
            }
            let w = try await metriken()
            for n in ["untertitel_spuren", "untertitel_bilder", "hls_index", "abbilder", "titelstroeme"] {
                #expect(w["filmhort_speicher_zwischenspeicher_eintraege{speicher=\"\(n)\"}"] == 0, "\(n)")
            }
            #expect(w["filmhort_speicher_ablage_grenze_bytes{ablage=\"untertitel\"}"] == Double(512 << 20))
            #expect(w["filmhort_speicher_zwischenspeicher_eintraege{speicher=\"titel\"}"] == w["filmhort_katalog_titel"])
            #if canImport(Darwin)
            #expect(w["filmhort_speicher_heap_bytes"] ?? 0 > 0)
            #endif
            #expect(await u.dienste.leerlaufFreigeben(jetzt: Anfragegrenze.uhr() + 1000) == 0)
        }
    }
}
