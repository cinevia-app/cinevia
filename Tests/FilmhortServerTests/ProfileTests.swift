import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private func mit(_ token: String) -> [String] { ["-H", "Authorization: Bearer \(token)"] }

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String, token: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text] + mit(token), anmelden: false)
}

private func lies<T: Decodable>(_ t: T.Type, _ a: H.Antwort) throws -> T { try Protokoll.decoder.decode(t, from: Data(a.koerper)) }

/// Profile je Server: Anlegen, Wahl mit PIN, Altersfreigabe, Daten je Profil, Loeschen.
@Suite("Profile") struct ProfileTests {
    /// FSK eines Titels setzen (wie der Abgleich: Metadaten).
    static func fsk(_ k: Katalog, _ titel: String, _ wert: Int?) throws {
        let n = try #require(Zugang.nummer(titel, praefix: "tit-"))
        var m = Metadatensatz()
        m.fsk = wert
        try k.db.mitSperre {
            let s = try k.db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, ?, ?, ?)")
            s.binde(1, n); s.binde(2, "test"); s.binde(3, try Katalog.json(m)); s.binde(4, Posix.jetzt)
            try s.fertig()
        }
        k.vergessen()
    }

    @Test func profileUndAltersfreigabe() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang, k = u.dienste.katalog
            let tv = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
            let (_, tvToken, _) = try z.anlegenNachKopplung(name: "TV", geraet: tv.nummer, jetzt: Posix.jetzt)
            let alle = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege
            try #require(alle.count >= 3)
            let ab18 = alle[0].id, ab6 = alle[1].id, ohne = alle[2].id
            try Self.fsk(k, ab18, 18)
            try Self.fsk(k, ab6, 6)

            // Am Anfang nur das Standardprofil
            let start = try lies(Liste<Profil>.self, try await H.curl(u, "/api/v1/profile")).eintraege
            #expect(start.count == 1 && start[0].standard && start[0].name == Katalog.standardProfilName)
            let std = start[0]
            #expect(try lies(Ich.self, try await H.curl(u, "/api/v1/ich", mit(tvToken), anmelden: false)).profilId == std.id)

            // Anlegen mit Pruefung der Felder; die PIN steht nie in der Antwort
            let falsch = try await json(u, "POST", "/api/v1/profile", #"{"name": "Kinder", "farbe": "rot"}"#, token: u.token)
            #expect(try falsch.status == 400 && (lies(Fehler.self, falsch)).detailWerte?["feld"]?.text == "farbe")
            #expect(try await json(u, "POST", "/api/v1/profile", #"{"name": "Kinder", "pin": "12"}"#, token: u.token).status == 400)
            #expect(try await json(u, "POST", "/api/v1/profile", #"{"name": "Kinder", "fsk": 7}"#, token: u.token).status == 400)
            #expect(try await json(u, "POST", "/api/v1/profile", #"{"name": "Kinder"}"#, token: tvToken).status == 403)   // pflegen fehlt
            let a = try await json(u, "POST", "/api/v1/profile", ##"{"name": "Kinder", "farbe": "#33AA55", "symbol": "stern", "fsk": 12, "pin": "1234"}"##, token: u.token)
            #expect(a.status == 201 && !String(decoding: a.koerper, as: UTF8.self).contains("1234"))
            let kinder = try lies(Profil.self, a)
            #expect(kinder.pinGesetzt && kinder.fsk == 12 && !kinder.standard)

            // Wechseln: ohne oder mit falscher PIN 403, mit PIN 200
            let ohnePin = try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "\#(kinder.id)"}"#, token: tvToken)
            #expect(try ohnePin.status == 403 && (lies(Fehler.self, ohnePin)).code == "pin_falsch")
            #expect(try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "pro-999"}"#, token: tvToken).status == 400)
            let gewechselt = try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "\#(kinder.id)", "pin": "1234"}"#, token: tvToken)
            #expect(try gewechselt.status == 200 && (lies(Ich.self, gewechselt)).profilId == kinder.id)
            #expect(try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)")).profilId == kinder.id)

            // Altersfreigabe: Liste, Detail, Fassungen, Aushandeln, Medien
            let sicht = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?limit=200", mit(tvToken), anmelden: false)).eintraege.map(\.id)
            #expect(sicht.contains(ab6) && !sicht.contains(ab18) && !sicht.contains(ohne))
            #expect(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?limit=200")).eintraege.contains { $0.id == ab18 })
            let detail = try await H.curl(u, "/api/v1/titel/\(ab18)", mit(tvToken), anmelden: false)
            #expect(try detail.status == 403 && (lies(Fehler.self, detail)).code == "altersfreigabe")
            #expect(try await H.curl(u, "/api/v1/titel/\(ab18)/fassungen", mit(tvToken), anmelden: false).status == 403)
            #expect(try await H.curl(u, "/api/v1/titel/\(ab6)", mit(tvToken), anmelden: false).status == 200)
            let fassungen = try JSONSerialization.jsonObject(with: Data(try await H.curl(u, "/api/v1/titel/\(ab18)/fassungen").koerper)) as? [String: Any]
            let datei = try #require(((fassungen?["eintraege"] as? [[String: Any]])?.first)?["id"] as? String)
            let strom = try await H.curl(u, "/api/v1/dateien/\(datei)/stream", ["-r", "0-15"] + mit(tvToken), anmelden: false)
            #expect(try strom.status == 403 && (lies(Fehler.self, strom)).code == "altersfreigabe")
            #expect(try await H.curl(u, "/api/v1/dateien/\(datei)/stream", ["-r", "0-15"]).status == 206)
            let aushandeln = try await json(u, "POST", "/api/v1/wiedergabe/aushandeln",
                                            #"{"titel_id": "\#(ab18)", "faehigkeiten": {"container": ["mkv"], "video": ["h264"], "audio": ["aac"]}}"#, token: tvToken)
            #expect(try aushandeln.status == 403 && (lies(Fehler.self, aushandeln)).detailCode == "altersfreigabe_titel")
            let pruefliste = String(decoding: try await H.curl(u, "/api/v1/pruefen?limit=200", mit(tvToken), anmelden: false).koerper, as: UTF8.self)
            #expect(!pruefliste.contains("\"\(ab18)\""))

            // Fortschritt und Merkliste je Profil
            #expect(try await json(u, "PUT", "/api/v1/fortschritt/\(ab6)", #"{"position": 60, "geaendert_am": "2026-11-09T10:00:00Z"}"#, token: tvToken).status == 200)
            #expect(try await H.curl(u, "/api/v1/fortschritt/\(ab6)", mit(tvToken), anmelden: false).status == 200)
            #expect(try await H.curl(u, "/api/v1/fortschritt/\(ab6)").status == 404)
            #expect(try await json(u, "PUT", "/api/v1/listen/merkliste/\(ab6)", "", token: tvToken).status == 201)
            #expect(try lies(Liste<ListenEintrag>.self, try await H.curl(u, "/api/v1/listen/merkliste")).eintraege.isEmpty)
            #expect(try k.listenTitel("merkliste", konto: kinder.id).count == 1)

            // Aendern: Freigabe hoch, PIN weg; standard false geht nicht
            let geaendert = try await json(u, "PATCH", "/api/v1/profile/\(kinder.id)", #"{"fsk": 18, "pin": null}"#, token: u.token)
            #expect(try geaendert.status == 200 && (lies(Profil.self, geaendert)).fsk == 18 && !(lies(Profil.self, geaendert)).pinGesetzt)
            #expect(try await H.curl(u, "/api/v1/titel/\(ab18)", mit(tvToken), anmelden: false).status == 200)
            #expect(try await json(u, "PATCH", "/api/v1/profile/\(kinder.id)", #"{"standard": false}"#, token: u.token).status == 400)

            // Loeschen: Standard nicht, sonst mit seinen Daten; das Geraet nutzt dann das Standardprofil
            let stdLoeschen = try await H.curl(u, "/api/v1/profile/\(std.id)", ["-X", "DELETE"])
            #expect(try stdLoeschen.status == 409 && (lies(Fehler.self, stdLoeschen)).code == "profil_standard")
            #expect(try await H.curl(u, "/api/v1/profile/\(kinder.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v1/profile/\(kinder.id)").status == 404)
            #expect(try lies(Ich.self, try await H.curl(u, "/api/v1/ich", mit(tvToken), anmelden: false)).profilId == std.id)
            #expect(try k.listenTitel("merkliste", konto: kinder.id).isEmpty)
            #expect(try k.fortschritt(titel: try #require(Zugang.nummer(ab6, praefix: "tit-")), profil: try #require(Zugang.nummer(kinder.id, praefix: "pro-"))) == nil)
        }
    }

    @Test func pinSperre() async throws {
        try await H.mitServer { u in
            let a = try await json(u, "POST", "/api/v1/profile", #"{"name": "Gast", "pin": "4711"}"#, token: u.token)
            let gast = try lies(Profil.self, a)
            for _ in 1..<PinSperre.versuche {
                #expect(try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "\#(gast.id)", "pin": "0000"}"#, token: u.token).status == 403)
            }
            #expect(try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "\#(gast.id)", "pin": "0000"}"#, token: u.token).status == 403)
            // gesperrt, auch mit der richtigen PIN
            let gesperrt = try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": "\#(gast.id)", "pin": "4711"}"#, token: u.token)
            #expect(gesperrt.status == 429 && gesperrt.kopf["retry-after"] != nil)
            // Zurueck zum Standardprofil geht immer (ohne PIN)
            #expect(try await json(u, "PATCH", "/api/v1/ich", #"{"profil_id": null}"#, token: u.token).status == 200)
            // Audit: falsche PINs stehen darin
            #expect(u.dienste.audit.eintraege(limit: 50).contains { $0.art == "profil_pin_falsch" })
        }
    }

    /// Die Mediensperre liest die FSK aus einem Index der Titelliste; er folgt jeder Aenderung.
    @Test func mediensperreFolgtAenderung() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let titel = try #require(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege.first?.id)
            let n = try #require(Zugang.nummer(titel, praefix: "tit-"))
            let fassung = try #require(try k.db.mitSperre { () throws -> Int64? in
                let s = try k.db.anweisung("SELECT id FROM fassung WHERE titel = ?")
                s.binde(1, n)
                return try s.zeile() ? s.zahl(0) : nil
            })
            guard case let .ok(p) = try k.profilAnlegen(ProfilAnlage(name: "Zwoelf", fsk: 12), jetzt: Posix.jetzt) else {
                Issue.record("Profil"); return
            }
            #expect(try !k.sieht(p, fassung: fassung) && !k.sieht(p, titel: n))   // ohne FSK verborgen
            try Self.fsk(k, titel, 6)
            #expect(try k.sieht(p, fassung: fassung) && k.sieht(p, titel: n))
            try Self.fsk(k, titel, 16)
            #expect(try !k.sieht(p, fassung: fassung))
            k.vergessen(titel: [n])   // Zeile erneuern statt Neuaufbau
            #expect(try !k.sieht(p, fassung: fassung))
            #expect(try k.sieht(p, fassung: 999_999) && k.sieht(p, titel: 999_999))   // unbekannt: 404 vom Handler
        }
    }

    /// Bilder und Folgenliste einer Serie: 403, wenn das Profil keine ihrer Folgen sieht (Liste 15 Punkt 4).
    @Test func serieGesperrt() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang, k = u.dienste.katalog
            let alle = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege
            try #require(alle.count >= 2)
            for (i, t) in alle.prefix(2).enumerated() {
                let n = try #require(Zugang.nummer(t.id, praefix: "tit-"))
                guard case .geaendert = try k.identitaetAendern(n, IdentitaetAenderung(art: .folge, serie: .setzen(SerienBezug(tmdbId: 1408, titel: "Dr. House", staffel: 1, folge: i + 1))),
                                                                wennGleich: nil, von: "test", jetzt: 1) else { Issue.record("Folge"); return }
            }
            let tv = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
            let (tvT, tvToken, _) = try z.anlegenNachKopplung(name: "TV", geraet: tv.nummer, jetzt: Posix.jetzt)
            guard case let .ok(p) = try k.profilAnlegen(ProfilAnlage(name: "Kinder", fsk: 12), jetzt: Posix.jetzt) else { Issue.record("Profil"); return }
            try z.profilWaehlen(tvT, p.nummer)
            // Folgen ohne FSK: das Profil sieht keine
            for pfad in ["/api/v1/serien/ser-1408/bilder/poster", "/api/v1/serien/ser-1408/bilder/hintergrund", "/api/v1/serien/ser-1408/folgen"] {
                let a = try await H.curl(u, pfad, mit(tvToken), anmelden: false)
                #expect(try a.status == 403 && lies(Fehler.self, a).code == "altersfreigabe", "\(pfad)")
                #expect(try await H.curl(u, pfad).status != 403, "\(pfad) ohne Profil")
            }
            #expect(try await H.curl(u, "/api/v1/serien/ser-gibtesnicht/bilder/poster", mit(tvToken), anmelden: false).status == 404)
            // Eine Folge ab 6: Serie sichtbar, Bild fehlt (404 statt 403), Folgenliste 200
            try Self.fsk(k, alle[1].id, 6)
            #expect(try await H.curl(u, "/api/v1/serien/ser-1408/bilder/poster", mit(tvToken), anmelden: false).status == 404)
            let f = try await H.curl(u, "/api/v1/serien/ser-1408/folgen", mit(tvToken), anmelden: false)
            #expect(try f.status == 200 && lies(Suchergebnis.self, f).eintraege.map(\.id) == [alle[1].id])
        }
    }
}
