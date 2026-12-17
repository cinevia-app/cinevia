import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Lauf 59 (Server-Sitzung 65): gescheiterte Sidecars nachholen, nicht lesbare Dateien melden.
@Suite("Sidecars nachholen und nicht lesbare Dateien", .timeLimit(.minutes(2)))
struct NachholenTests {
    /// Am Pi schrieb der erste Start unter systemd 364 Sidecars nicht (Gruppe fehlte) und holte sie nie nach.
    @Test func gescheiterteSidecarKommtNach() async throws {
        guard getuid() != 0 else { return }   // als root greift chmod nicht
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek"
            try schreibe(q + "/ordner/Arrival (2016).mkv", [1, 2, 3])
            try schreibe(q + "/Dune (2021).mkv", [4, 5, 6])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            _ = try await k.einlesen(quellen)
            let sc = q + "/ordner/Arrival (2016).mkv.mediathek.json", andere = q + "/Dune (2021).mkv.mediathek.json"
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 5, ab: 0, erreichbar: [:]).eintraege
            let t = try #require(alle.first { $0.titel.contains("Arrival") })
            let d = try #require(alle.first { $0.titel.contains("Dune") })
            let n = try #require(Zugang.nummer(t.id, praefix: "tit-"))
            #expect(k.sidecarsSchreiben(titel: try #require(Zugang.nummer(d.id, praefix: "tit-"))) == 1)
            #expect(FileManager.default.fileExists(atPath: andere))

            // Ordner ohne Schreibrecht: die Sidecar scheitert und der Titel steht als offen da
            try FileManager.default.removeItem(atPath: andere)
            chmod(q + "/ordner", 0o555)
            defer { chmod(q + "/ordner", 0o755) }
            #expect(k.sidecarsSchreiben(titel: n) == 0)
            #expect(k.db.mitSperre { k.sidecarOffen } == [n])

            // Noch kein Recht: das Einlesen versucht es leise und behaelt den Titel (auch in meta)
            _ = try await k.einlesen(quellen)
            #expect(!FileManager.default.fileExists(atPath: sc))
            #expect(try k.db.meta(Katalog.sidecarOffenMeta) == "[\(n)]")

            // Recht wieder da: das naechste volle Einlesen holt sie nach; die andere (nie gescheitert) bleibt weg
            chmod(q + "/ordner", 0o755)
            _ = try await k.einlesen(quellen)
            #expect(FileManager.default.fileExists(atPath: sc))
            #expect(!FileManager.default.fileExists(atPath: andere))
            #expect(k.db.mitSperre { k.sidecarOffen } == [])
            #expect(try k.db.meta(Katalog.sidecarOffenMeta) == "[]")
        }
    }

    /// Am Pi waren 143 Abbilder 0600 eines anderen Nutzers: das Einlesen merkte es nicht, Stream und HLS gaben 500.
    @Test func nichtLesbarJeQuelle() async throws {
        guard getuid() != 0 else { return }
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv", m = v + "/mediathek"
            try schreibe(q + "/alien/alien.img", [1, 2, 3])
            try schreibe(q + "/dune/dune.img", [4, 5])
            try schreibe(m + "/Arrival (2016).mkv", [6, 7])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [q, m])
            _ = try await k.einlesen(quellen)
            #expect(try k.quellenAuskunft().allSatisfy { $0.nichtLesbar == nil })

            chmod(q + "/alien/alien.img", 0o000)
            defer { chmod(q + "/alien/alien.img", 0o644) }
            _ = try await k.einlesen(quellen)
            let a = try k.quellenAuskunft()
            #expect(a.first { $0.name == "archiv" }?.nichtLesbar == 1)
            #expect(a.first { $0.name == "mediathek" }?.nichtLesbar == nil)
            #expect(k.db.mitSperre { k.nichtLesbar[q] } == ["alien/alien.img"])
            let json = String(decoding: try Protokoll.encoder.encode(a.first { $0.name == "archiv" }), as: UTF8.self)
            #expect(json.contains("\"nicht_lesbar\":1"))

            chmod(q + "/alien/alien.img", 0o644)
            _ = try await k.einlesen(quellen)
            #expect(try k.quellenAuskunft().allSatisfy { $0.nichtLesbar == nil })
        }
    }
}
