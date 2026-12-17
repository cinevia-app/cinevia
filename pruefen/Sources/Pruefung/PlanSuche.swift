import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S63 (Server-Sitzung 30): tolerante und geordnete Suche. Nimmt einen Film aus `GET /titel` (ein Wort
    /// ab fuenf Buchstaben, mit Jahr) und sucht ihn ganz, gross geschrieben mit Satzzeichen, als Anfang, mit
    /// Tippfehler und mit falschem Jahr; dazu Umlaute (ae fuer ä und ohne Punkte), wenn ein Titel welche hat,
    /// und einen Namen aus der Besetzung, wenn die Metadaten welche nennen. Prueft `treffer_grund`, die
    /// Reihenfolge (Relevanz faellt, ganzer Titel vor Anfang vor Woertern vor Teilwort vor Tippfehler vor
    /// Inhalt) und dass ohne `suche` kein Grund steht. Nur lesend.
    func s63() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/titel?limit=200", token: t)
        guard pruefe(a.status == 200, "GET /titel: \(a.status)") else { return }
        let alle = try dekodiere(Suchergebnis.self, a, "GET /titel").eintraege
        pruefe(alle.allSatisfy { $0.trefferGrund == nil }, "treffer_grund ohne suche")

        func woerter(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        func ascii(_ w: String) -> Bool { w.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) } }
        guard let film = alle.first(where: { e in e.art == .film && e.jahr != nil && woerter(e.titel).contains { $0.count >= 5 && ascii($0) } }),
              let jahr = film.jahr else {
            throw Ueberspringen(grund: "kein Film mit Jahr und einem Wort ab fuenf Buchstaben unter \(alle.count) Titeln")
        }
        let wort = woerter(film.titel).filter { $0.count >= 5 && ascii($0) }.max { $0.count < $1.count }!

        let reihe: [TrefferGrund] = [.titel, .titelAnfang, .titelWoerter, .titelTeilwort, .tippfehler, .inhalt]
        func suche(_ text: String) async throws -> [TitelKurz] {
            let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
            let a = try await klient.anfrage("GET", "/titel?suche=\(q)&limit=200", token: t)
            guard pruefe(a.status == 200, "suche=\(text): \(a.status)") else { return [] }
            let e = try dekodiere(Suchergebnis.self, a, "GET /titel?suche").eintraege
            pruefe(e.allSatisfy { $0.trefferGrund != nil && $0.relevanz != nil }, "suche=\(text): Eintrag ohne treffer_grund oder relevanz")
            pruefe(zip(e, e.dropFirst()).allSatisfy { ($0.relevanz ?? 0) >= ($1.relevanz ?? 0) }, "suche=\(text): relevanz steigt")
            let stufen = e.compactMap { x in x.trefferGrund.flatMap { reihe.firstIndex(of: $0) } }
            pruefe(stufen == stufen.sorted(), "suche=\(text): Reihenfolge \(e.compactMap(\.trefferGrund?.rawValue))")
            return e
        }
        func grund(_ e: [TitelKurz]) -> String { e.first { $0.id == film.id }?.trefferGrund?.rawValue ?? "fehlt" }

        var notiz: [String] = []
        // Ganzer Titel, auch gross und mit Satzzeichen
        let ganz = try await suche(film.titel)
        pruefe(grund(ganz) == "titel" && ganz.first?.trefferGrund == .titel, "suche=\(film.titel): \(grund(ganz)), erster \(ganz.first?.trefferGrund?.rawValue ?? "-")")
        let laut = try await suche(film.titel.uppercased() + "!")
        pruefe(grund(laut) == "titel", "suche=\(film.titel.uppercased())!: \(grund(laut))")
        // Anfang mit Jahr
        let anfang = String(wort.prefix(4)) + " \(jahr)"
        let a2 = try await suche(anfang)
        pruefe([TrefferGrund.titel, .titelAnfang, .titelWoerter].map(\.rawValue).contains(grund(a2)), "suche=\(anfang): \(grund(a2))")
        // Tippfehler: zwei Nachbarn in der Mitte vertauscht
        var z = Array(wort.lowercased())
        var i = z.count / 2 - 1
        while i + 1 < z.count, z[i] == z[i + 1] { i += 1 }
        if i + 1 < z.count {
            z.swapAt(i, i + 1)
            let tipp = String(z) + " \(jahr)"
            let a3 = try await suche(tipp)
            pruefe(grund(a3) == "tippfehler", "suche=\(tipp): \(grund(a3))")
            notiz.append("Tippfehler \(String(z))")
        }
        // Jahr als Filter: mit einem anderen Jahr nicht dabei, mit dem richtigen schon
        let falsch = jahr == 2100 ? jahr - 1 : jahr + 1
        if !film.titel.contains(String(falsch)) {
            let a4 = try await suche("\(film.titel) \(falsch)")
            pruefe(!a4.contains { $0.id == film.id }, "suche=\(film.titel) \(falsch): Film von \(jahr) trotz anderem Jahr")
            let a5 = try await suche("\(film.titel) \(jahr)")
            pruefe(grund(a5) == "titel", "suche=\(film.titel) \(jahr): \(grund(a5))")
        }
        // Umlaute: ä = ae = a
        if let u = alle.first(where: { $0.titel.contains { "äöüÄÖÜ".contains($0) } }) {
            let ae = u.titel.replacing("ä", with: "ae").replacing("ö", with: "oe").replacing("ü", with: "ue")
                .replacing("Ä", with: "Ae").replacing("Ö", with: "Oe").replacing("Ü", with: "Ue")
            let ohne = u.titel.replacing("ä", with: "a").replacing("ö", with: "o").replacing("ü", with: "u")
                .replacing("Ä", with: "A").replacing("Ö", with: "O").replacing("Ü", with: "U")
            for s in [ae, ohne] {
                let e = try await suche(s)
                pruefe(e.first { $0.id == u.id }?.trefferGrund == .titel, "suche=\(s): \(e.first { $0.id == u.id }?.trefferGrund?.rawValue ?? "fehlt") statt titel")
            }
            notiz.append("Umlaute an \(u.id)")
        }
        // Besetzung, wenn die Metadaten welche nennen
        for kandidat in alle.prefix(30) {
            let d = try await klient.anfrage("GET", "/titel/\(kandidat.id)", token: t)
            guard d.status == 200, let titel = try? Protokoll.decoder.decode(Titel.self, from: d.daten),
                  let name = titel.metadaten?.besetzung?.first, let nachname = woerter(name).last, nachname.count >= 4,
                  !woerter(kandidat.titel).contains(where: { $0.lowercased() == nachname.lowercased() }) else { continue }
            let e = try await suche(nachname)
            let g = e.first { $0.id == kandidat.id }?.trefferGrund
            pruefe(g != nil, "suche=\(nachname): \(kandidat.id) mit Besetzung \(name) fehlt")
            notiz.append("Besetzung \(nachname): \(g?.rawValue ?? "fehlt")")
            break
        }
        k.hinweise.append("S63: \(film.id) \"\(film.titel)\" (\(jahr)), \(ganz.count) Treffer fuer den Titel; " + notiz.joined(separator: ", "))
    }
}
