#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import NIOCore
import Testing
@testable import filmhort_server

/// Leerlauf-Zeitlimit und Verbindungsgrenzen je Client (docs/offen.md 12, Sitzung 4).
@Suite("Verbindungen: Grenzen und Leerlauf", .timeLimit(.minutes(3)))
struct VerbindungenTests {
    /// Rohe TCP-Verbindung; `zu` wartet, bis der Server schliesst (recv liefert 0), hoechstens `sekunden`.
    final class Roh {
        let fd: Int32
        init(port: Int) throws {
            fd = socket(AF_INET, tcpSocketTyp, 0)
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(port).bigEndian)
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard r == 0 else { throw POSIXError(.ECONNREFUSED) }
            var t = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        }
        func zu(sekunden: Double) -> Bool {
            let ende = Date().addingTimeInterval(sekunden)
            var b = [UInt8](repeating: 0, count: 64)
            while Date() < ende {
                let n = recv(fd, &b, b.count, 0)
                if n == 0 { return true }
                if n < 0, errno != EAGAIN, errno != EWOULDBLOCK { return true }
            }
            return false
        }
        deinit { close(fd) }
    }

    /// true, sobald `bedingung` gilt, false nach `sekunden`.
    static func warte(sekunden: Double, _ bedingung: () -> Bool) async throws -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while !bedingung() {
            guard Date() < ende else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func zaehler() {
        let v = Verbindungen(jeClient: 2, gesamt: 3, leerlauf: nil)
        #expect(v.betreten("a").0 && v.betreten("a").0 && !v.betreten("a").0)
        #expect(v.zaehler.angenommen == 2 && v.zaehler.abgewiesen == 1)
        #expect(v.betreten("b").0 && !v.betreten("c").0)
        v.verlassen("a")
        #expect(v.offen("a") == 1 && v.offen == 2 && v.betreten("c").0)
    }

    @Test func grenzeUndLeerlauf() async throws {
        // Die Grenze ohne Leerlauf: sonst schloss der Leerlauf von 1 s unter Last (CI 29421) die erste
        // Verbindung, bevor die dritte ankam, und alle drei passten unter die Grenze
        try await HTTPTests.mitServer(anpassen: { d, _ in
            d.verbindungen = Verbindungen(jeClient: 2, gesamt: 10, leerlauf: nil)
        }) { u in
            let port = try #require(u.kanal.localAddress?.port)
            let v = u.dienste.verbindungen
            let vorher = v.zaehler
            // drei vom selben Client: zwei nimmt der Server an, eine weist er sofort ab
            let roh = try (0..<3).map { _ in try Roh(port: port) }
            #expect(try await Self.warte(sekunden: 10) { v.zaehler.angenommen - vorher.angenommen == 2 && v.zaehler.abgewiesen - vorher.abgewiesen == 1 },
                    "angenommen \(v.zaehler.angenommen - vorher.angenommen), abgewiesen \(v.zaehler.abgewiesen - vorher.abgewiesen)")
            #expect(roh.filter { $0.zu(sekunden: 2) }.count == 1, "genau die abgewiesene ist zu")
            #expect(v.offen == 2, "offen: \(v.offen)")
        }
        // Leerlauf: der Server schliesst Verbindungen ohne Anfrage, danach ist die Grenze wieder frei
        try await HTTPTests.mitServer(anpassen: { d, _ in
            d.verbindungen = Verbindungen(jeClient: 2, gesamt: 10, leerlauf: .seconds(1))
        }) { u in
            let port = try #require(u.kanal.localAddress?.port)
            let v = u.dienste.verbindungen
            // Gewartet wird auf Zaehler, die nur steigen, und auf das Schliessen, nie auf einen Zeitpunkt:
            // im vollen Lauf kamen und gingen Verbindungen zwischen zwei Abfragen von `offen`, und der
            // Leerlauf von 1 s schloss auch eine curl-Verbindung, die noch im Aufbau hing (curl 55).
            let vorher = v.zaehler
            let roh = try (0..<2).map { _ in try Roh(port: port) }
            #expect(try await Self.warte(sekunden: 10) { v.zaehler.angenommen - vorher.angenommen == 2 },
                    "angenommen \(v.zaehler.angenommen - vorher.angenommen)")
            #expect(roh.allSatisfy { $0.zu(sekunden: 10) })
            #expect(try await Self.warte(sekunden: 10) { v.offen == 0 }, "offen: \(v.offen)")
            // die Grenze ist wieder frei: zwei neue vom selben Client nimmt der Server an, keine abgewiesen
            let mitte = v.zaehler
            let neu = try (0..<2).map { _ in try Roh(port: port) }
            #expect(try await Self.warte(sekunden: 10) { v.zaehler.angenommen - mitte.angenommen == 2 },
                    "angenommen \(v.zaehler.angenommen - mitte.angenommen)")
            #expect(v.zaehler.abgewiesen == vorher.abgewiesen)
            #expect(neu.allSatisfy { $0.zu(sekunden: 10) })
            #expect(try await Self.warte(sekunden: 10) { v.offen == 0 }, "offen: \(v.offen)")
        }
    }
}
