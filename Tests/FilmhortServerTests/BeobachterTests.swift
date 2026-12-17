import Foundation
import Logging
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

/// Einlesen bei Aenderungen: der Beobachter meldet die Quelle erst nach der Ruhezeit, und nur fuer
/// Medien (nicht fuer Sidecars, die der Server selbst schreibt).
@Suite(.timeLimit(.minutes(3))) struct BeobachterTests {
    static func quelle() throws -> Katalog.Quelle {
        let p = NSTemporaryDirectory() + "beobachter-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: p + "/Serie", withIntermediateDirectories: true)
        return Katalog.Quelle(name: "q", pfad: p)
    }

    /// Wartet bis zu `sekunden` auf eine Meldung.
    static func meldung(_ b: Beobachter, sekunden: Double, _ tun: () throws -> Void) async throws -> Set<String>? {
        let box = NIOLockedValueBox<Set<String>?>(nil)
        b.starten { q in box.withLockedValue { $0 = ($0 ?? []).union(q) } }
        defer { b.beenden() }
        try tun()
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if let r = box.withLockedValue({ $0 }) { return r }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Deterministisch (Server-Sitzung 30): eine eigene Uhr steht still, bis das Ereignis des Kerns gemerkt
    /// ist; erst dann laeuft die Ruhezeit ab. Gewartet wird nur auf Ereignisse (Kern, Meldung), nie auf eine
    /// feste Zeit (vorher Wanduhr: unter CI-Last reichten 8, 20 und einmal 60 s nicht).
    /// Server-Sitzung 71 (Pi 25.11.: "38 Ordner nicht beobachtbar", ohne Pfade, je Aenderung eine Warnung):
    /// beim ersten Mal die Pfade, neue mit Warnung, weniger nur als Hinweis; die Zahl je Quelle fuer `GET /quellen`.
    @Test func nichtBeobachtbareOrdnerMitPfaden() throws {
        guard getuid() != 0 else { return }   // als root greift chmod nicht
        let q = try Self.quelle()
        defer { try? FileManager.default.removeItem(atPath: q.pfad) }
        let a = q.pfad + "/Film A", b = q.pfad + "/Film B"
        try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
        chmod(a, 0)
        defer { chmod(a, 0o755); chmod(b, 0o755) }
        let mitschrift = Mitschrift()
        let logger = Logger(label: "test.beobachter") { _ in MitschriftHandler(mitschrift: mitschrift) }
        let b0 = try #require(Beobachter(ruhe: 30, logger: logger))
        let stand = NIOLockedValueBox<[String: [String]]>([:])
        b0.nichtBeobachtbar = { l in stand.withLockedValue { $0 = l } }
        func zeilen() -> [String] { mitschrift.alle.filter { $0.contains("beobachtbar") } }

        b0.angleichen([q])
        #expect(zeilen().count == 1)
        #expect(zeilen().last?.hasPrefix("warning: Beobachter: 1 Ordner nicht beobachtbar (") == true)
        #expect(zeilen().last?.contains(": \(a) (Ordner brauchen r und x") == true)
        #expect(stand.withLockedValue { $0 } == [q.pfad: [a]])
        // gleiche Lage: nichts Neues im Log
        b0.angleichen([q])
        #expect(zeilen().count == 1)
        // ein neuer Platzhalter ohne Rechte (wie am Pi beim Archivieren): Warnung mit dem neuen
        try FileManager.default.createDirectory(atPath: b, withIntermediateDirectories: true)
        chmod(b, 0)
        b0.angleichen([q])
        #expect(zeilen().count == 2 && zeilen().last?.hasPrefix("warning: Beobachter: 2 Ordner") == true && zeilen().last?.hasSuffix("neu: \(b)") == true)
        // einer wieder lesbar: nur ein Hinweis
        chmod(a, 0o755)
        b0.angleichen([q])
        #expect(zeilen().last == "notice: Beobachter: noch 1 Ordner nicht beobachtbar (1 wieder lesbar)")
        #expect(stand.withLockedValue { $0 } == [q.pfad: [b]])
        chmod(b, 0o755)
        b0.angleichen([q])
        #expect(zeilen().last == "notice: Beobachter: alle Ordner wieder beobachtbar" && zeilen().count == 4)
        #expect(stand.withLockedValue { $0 }.isEmpty)
    }

    @Test func hoechstensFuenfPfadeImLog() throws {
        let mitschrift = Mitschrift()
        let b0 = try #require(Beobachter(ruhe: 30, logger: Logger(label: "test.beobachter5") { _ in MitschriftHandler(mitschrift: mitschrift) }))
        b0.meldeNichtBeobachtbar((1...7).map { "/q/o\($0)" }, fehler: EACCES)
        let z = try #require(mitschrift.alle.last)
        #expect(z.contains("7 Ordner nicht beobachtbar") && z.contains("/q/o5, ...") && !z.contains("/q/o6"))
    }

    @Test func neuesMediumWirdNachDerRuheGemeldet() async throws {
        let q = try Self.quelle()
        defer { try? FileManager.default.removeItem(atPath: q.pfad) }
        let zeit = NIOLockedValueBox<Int64>(1_000)
        let uhr: @Sendable () -> Int64 = { zeit.withLockedValue { $0 } }
        let b = try #require(Beobachter(ruhe: 30, logger: Logger(label: "test"), uhr: uhr))
        b.angleichen([q])
        #expect(b.anzahl == 2)
        let box = NIOLockedValueBox<Set<String>?>(nil)
        b.starten { q in box.withLockedValue { $0 = ($0 ?? []).union(q) } }
        defer { b.beenden() }
        try Data(count: 10).write(to: URL(fileURLWithPath: q.pfad + "/Serie/S01E01.mkv"))
        while !b.gemerktFuerTest { try await Task.sleep(for: .milliseconds(20)) }
        // die Uhr steht: vor der Ruhezeit meldet er nichts, egal wie oft die Schleife laeuft
        try await Task.sleep(for: .milliseconds(1500))   // mindestens ein Takt der Schleife (1 s)
        #expect(box.withLockedValue { $0 } == nil)
        zeit.withLockedValue { $0 += 30 }
        while box.withLockedValue({ $0 }) == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(box.withLockedValue { $0 } == [q.pfad])
    }

    @Test func sidecarAlleinMeldetNichts() async throws {
        let q = try Self.quelle()
        defer { try? FileManager.default.removeItem(atPath: q.pfad) }
        let b = try #require(Beobachter(ruhe: 1, logger: Logger(label: "test")))
        b.angleichen([q])
        let r = try await Self.meldung(b, sekunden: 3) {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: q.pfad + "/Serie/S01E01.mkv.mediathek.json"))
        }
        #expect(r == nil)
    }

    @Test func ruhezeitWirdAbgewartet() async throws {
        let q = try Self.quelle()
        defer { try? FileManager.default.removeItem(atPath: q.pfad) }
        // Eigene Uhr, die steht (Server-Sitzung 30): mit der Wanduhr holte die Schleife die Meldung im vollen
        // Lauf nach 30 echten Sekunden selbst ab, bevor der Test nachsah
        let zeit = NIOLockedValueBox<Int64>(1_000)
        let uhr: @Sendable () -> Int64 = { zeit.withLockedValue { $0 } }
        let b = try #require(Beobachter(ruhe: 30, logger: Logger(label: "test"), uhr: uhr))
        b.angleichen([q])
        try Data(count: 10).write(to: URL(fileURLWithPath: q.pfad + "/film.mp4"))
        b.starten { _ in }
        defer { b.beenden() }
        // bis das Ereignis da ist (nur Ereignis, keine feste Frist; die Suite hat ihre Zeitgrenze)
        while !b.gemerktFuerTest { try await Task.sleep(for: .milliseconds(20)) }
        #expect(b.faelligFuerTest(nach: 0) == nil)
        #expect(b.faelligFuerTest(nach: 31) == [q.pfad])
    }

    @Test func anstossSammeltMeldungen() async {
        let a = Anstoss()
        await a.melden(["/a"])
        await a.melden(["/b"])
        #expect(await a.warten(sekunden: 5) == ["/a", "/b"])
        #expect(await a.warten(sekunden: 1) == nil)
    }

    /// Netzlaufwerke (offen.md 50): Typ aus mountinfo (Linux), laengster Einhaengepunkt gewinnt.
    @Test func netzlaufwerkAusMountinfo() {
        let text = """
        22 1 179:2 / / rw,noatime shared:1 - ext4 /dev/root rw
        30 22 0:26 / /media rw,relatime shared:5 - ext4 /dev/sda1 rw
        41 30 0:44 / /media/nas rw,relatime shared:9 - nfs4 192.168.178.10:/filme rw,vers=4.2
        42 30 0:45 / /media/mit\\040leer rw,relatime - cifs //nas/filme rw
        43 22 0:46 / /home/pi/fern rw - fuse.sshfs pi@nas: rw
        """
        let e = Laufwerk.mountinfo(text)
        #expect(e.map(\.punkt) == ["/", "/media", "/media/nas", "/media/mit leer", "/home/pi/fern"])
        #expect(Laufwerk.typ("/media/nas/Filme/x.mkv", e) == "nfs4")
        #expect(Laufwerk.typ("/media/nasa", e) == "ext4")
        #expect(Laufwerk.typ("/media/mit leer", e) == "cifs")
        #expect(Laufwerk.typ("/srv", e) == "ext4")
        #expect(Laufwerk.typ("/home/pi/fern/a", e).map(Laufwerk.netzTypen.contains) == true)
        #expect(Laufwerk.netzTypen.isDisjoint(with: ["ext4", "btrfs", "xfs", "apfs", "hfs", "fuseblk", "zfs"]))
        // lokal: das temporaere Verzeichnis
        #expect(Laufwerk.Pruefer().netz(FileManager.default.temporaryDirectory.path) == nil)
    }

    @Test func netzordnerWerdenNichtBeobachtet() throws {
        let o = try Self.quelle().pfad
        defer { try? FileManager.default.removeItem(atPath: o) }
        for u in ["lokal/a", "nas/b/c"] { try FileManager.default.createDirectory(atPath: o + "/" + u, withIntermediateDirectories: true) }
        let q = Katalog.Quelle(name: "t", pfad: o)
        let (ordner, netz) = Beobachter.ordnerUnter([q], hoechstens: 100, netz: { $0.hasSuffix("/nas") ? "nfs4" : nil })
        #expect(Set(ordner.map(\.pfad)) == [o, o + "/Serie", o + "/lokal", o + "/lokal/a"])
        #expect(netz.map(\.pfad) == [o + "/nas"] && netz.first?.typ == "nfs4")
    }

    @Test func grenzeAusMaxUserWatches() {
        #expect(Beobachter.ausWatches("8192\n") == 6144)
        #expect(Beobachter.ausWatches("1048576\n") == 65536)
        #expect(Beobachter.ausWatches("10") == 16)
        #expect(Beobachter.ausWatches(nil) == 8192 && Beobachter.ausWatches("x") == 8192)
    }
}
