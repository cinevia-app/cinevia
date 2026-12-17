import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// `GET /quellen`, `GET /quellen/{id}` und die Fortsetzung `nach` statt `weiter` (Server-Sitzung 16).
@Suite("Quellen und Fortsetzung", .serialized, .timeLimit(.minutes(3)))
struct QuellenTests {
    @Test func quellenMitUndOhneWurzel() async throws {
        try await H.mitServer { u in
            let a = try await H.curl(u, "/api/v1/quellen")
            #expect(a.status == 200)
            let alle = try Protokoll.decoder.decode(Liste<Quelle>.self, from: Data(a.koerper)).eintraege
            let q = try #require(alle.first)
            #expect(alle.count == 1 && q.id.hasPrefix("qu-") && q.erreichbar && q.wurzel?.hasSuffix("/quelle") == true && (q.dateien ?? 0) >= 3)
            // dieselbe Kennung wie in Speicherort.quelle_id
            let datei = try await H.curl(u, "/api/v1/dateien/\(u.ids["klein.mkv"]!)")
            #expect(String(decoding: datei.koerper, as: UTF8.self).contains("\"quelle_id\":\"\(q.id)\""))
            let eine = try await H.curl(u, "/api/v1/quellen/\(q.id)")
            let gelesen = try Protokoll.decoder.decode(Quelle.self, from: Data(eine.koerper))
            #expect(eine.status == 200 && gelesen.id == q.id)
            let fehlt = try await H.curl(u, "/api/v1/quellen/qu-gibtesnicht")
            #expect(fehlt.status == 404 && String(decoding: fehlt.koerper, as: UTF8.self).contains("quelle_unbekannt"))
            // nur lesen: ohne Ordner des Servers
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            let b = try await H.curl(u, "/api/v1/quellen", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false)
            let ohne = try Protokoll.decoder.decode(Liste<Quelle>.self, from: Data(b.koerper)).eintraege
            #expect(b.status == 200 && ohne.first?.wurzel == nil && ohne.first?.erreichbar == true)
            let (_, abspielen) = try u.dienste.zugang.anlegen(name: "nur abspielen", rechte: [.abspielen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/quellen", ["-H", "Authorization: Bearer \(abspielen)"], anmelden: false).status == 403)
            #expect(try await H.curl(u, "/api/v1/quellen", anmelden: false).status == 401)
        }
    }

    @Test func weiterStattNach() async throws {
        try await H.mitServer { u in
            let erste = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?limit=1").koerper))
            let weiter = try #require(erste.weiter)
            let falsch = try await H.curl(u, "/api/v1/titel?limit=1&weiter=\(weiter)")
            let text = String(decoding: falsch.koerper, as: UTF8.self)
            #expect(falsch.status == 400 && text.contains("cursor_heisst_nach") && text.contains("\"feld\":\"weiter\""), "\(text)")
            let zweite = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?limit=1&nach=\(weiter)").koerper))
            #expect(zweite.eintraege.first?.id != erste.eintraege.first?.id)
            // beide: nach gilt
            #expect(try await H.curl(u, "/api/v1/titel?limit=1&nach=\(weiter)&weiter=x").status == 200)
            #expect(try await H.curl(u, "/api/v1/serien?weiter=s1").status == 400)
            #expect(try await H.curl(u, "/api/v1/titel?umwandlung=bald").status == 400)
            // ohne DVD: kein Titel, kein Feld
            let keine = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?umwandlung=moeglich").koerper))
            #expect(keine.eintraege.isEmpty && erste.eintraege.allSatisfy { $0.umwandlung == nil })
        }
    }

    @Test func umwandlungsstand() {
        var m = FassungsMerkmal()
        m.nimm(art: "mkv", rolle: "original", videoCodec: "mpeg2", bezeichnung: nil)
        #expect(!m.dvd)
        m.nimm(art: "iso", rolle: "original", videoCodec: "mpeg2", bezeichnung: nil)
        #expect(m.dvd && !m.umgewandelt)
        m.nimm(art: "mkv", rolle: "umwandlung", videoCodec: "hevc", bezeichnung: "60 fps")
        #expect(!m.umgewandelt)
        m.nimm(art: "mkv", rolle: "umwandlung", videoCodec: "h264", bezeichnung: "umgewandelt")
        #expect(m.umgewandelt)
        var z = TitelZeile(id: 1, art: .film, identitaet: Identitaet(titel: "x", status: .offen), sortierung: "x", ziel: Titelsuche.Suchform(titel: "x"), quellen: [])
        #expect(Katalog.umwandlung(z, auftrag: nil) == nil)
        z.dvd = true
        #expect(Katalog.umwandlung(z, auftrag: nil) == .moeglich && Katalog.umwandlung(z, auftrag: .wartet) == .wartet && Katalog.umwandlung(z, auftrag: .laeuft) == .laeuft)
        z.umgewandelt = true
        #expect(Katalog.umwandlung(z, auftrag: .laeuft) == .fertig)
    }
}
