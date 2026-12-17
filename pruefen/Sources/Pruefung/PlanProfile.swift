import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Pruefung {
    /// S52: Profile lesen; mit `pflegen` und `steuern` ein Pruefprofil (FSK 0, PIN) anlegen, mit
    /// falscher und richtiger PIN wechseln, die Altersfreigabe in `/titel` und der Detailansicht
    /// pruefen, zurueckwechseln und das Profil wieder loeschen.
    func s52() async throws {
        let t = try token()
        let l = try await klient.anfrage("GET", "/profile", token: t)
        if l.status == 404, (try? Protokoll.decoder.decode(Fehler.self, from: l.daten))?.detailCode == "pfad_unbekannt" {
            throw Ueberspringen(grund: "Server kennt /profile nicht")
        }
        guard pruefe(l.status == 200, "GET /profile: Status \(l.status)") else { return }
        json(l, "GET /profile")
        let profile = try dekodiere(Liste<Profil>.self, l, "GET /profile").eintraege
        pruefe(profile.filter(\.standard).count == 1, "GET /profile: \(profile.filter(\.standard).count) Standardprofile statt 1")
        pruefe(Set(profile.map(\.id)).count == profile.count, "GET /profile: IDs doppelt")
        pruefe(!String(decoding: l.daten, as: UTF8.self).contains("\"pin\""), "GET /profile: Feld pin in der Antwort (nur pin_gesetzt erlaubt)")
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard pruefe(ich.profilId.map { id in profile.contains { $0.id == id } } == true,
                     "GET /ich: profil_id \(ich.profilId ?? "-") steht nicht in GET /profile") else { return }
        let vorher = profile.first { $0.id == ich.profilId }!
        if let p = profile.first {
            let e = try await klient.anfrage("GET", "/profile/\(p.id)", token: t)
            pruefe(e.status == 200 && (try? Protokoll.decoder.decode(Profil.self, from: e.daten)) == p, "GET /profile/\(p.id): Status \(e.status) oder anders als in der Liste")
        }
        problem(try await klient.anfrage("GET", "/profile/pro-999999", token: t), 404, "nicht_gefunden", "unbekanntes Profil")
        guard ich.rechte.contains(.pflegen), ich.rechte.contains(.steuern) else {
            k.hinweise.append("S52: \(profile.count) Profile gelesen; Anlegen und Wechseln uebersprungen (Token ohne pflegen und steuern)")
            return
        }

        // Vorher: was ein Profil mit FSK 0 sehen sollte (nur, wenn das eigene Profil keine Grenze hat)
        let alle = Set(try await alleTitel().map(\.id))
        let ab0 = Set(try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?fsk=0&limit=500", token: t), "GET /titel?fsk=0").eintraege.map(\.id))

        let serienVorher = Set(try dekodiere(Serienliste.self, try await klient.anfrage("GET", "/serien?limit=500", token: t), "GET /serien").eintraege.map(\.id))
        // Datei fuer die Zeitmessung der Mediensperre (Range 0-1023): ab 0, sonst irgendeine (dann 403)
        var messdatei: String?
        if let sichtbar = ab0.sorted().first ?? alle.sorted().first {
            let f = try await klient.anfrage("GET", "/titel/\(sichtbar)/fassungen", token: t)
            messdatei = (try? Protokoll.decoder.decode(Liste<Datei>.self, from: f.daten))?.eintraege.first?.id
        }
        let ohneFsk = vorher.fsk == nil ? try await rangeZeiten(messdatei, t) : nil
        // Mediensperre: eine Datei, die nur zu einem fuer FSK 0 gesperrten Titel gehoert (vorher lesen,
        // mit dem Profil ist /titel/{id} selbst gesperrt)
        var gesperrteDatei: String?
        if let g = alle.subtracting(ab0).sorted().first {
            let f = try await klient.anfrage("GET", "/titel/\(g)", token: t)
            gesperrteDatei = (try? Protokoll.decoder.decode(Titel.self, from: f.daten))?.fassungen.first { $0.titelId == g }?.id
        }

        let pin = "5252"
        let a = try await klient.anfrage("POST", "/profile", json: Data(#"{"name": "Pruefung S52", "fsk": 0, "pin": "\#(pin)"}"#.utf8), token: t)
        guard pruefe(a.status == 201, "POST /profile: Status \(a.status) statt 201") else { return }
        let neu = try dekodiere(Profil.self, a, "POST /profile")
        pruefe(neu.pinGesetzt && neu.fsk == 0 && !neu.standard, "POST /profile: pin_gesetzt \(neu.pinGesetzt), fsk \(neu.fsk.map(String.init) ?? "-")")
        pruefe(!String(decoding: a.daten, as: UTF8.self).contains(pin), "POST /profile: die PIN steht in der Antwort")
        problem(try await klient.anfrage("POST", "/profile", json: Data(#"{"name": "Pruefung S52", "farbe": "rot"}"#.utf8), token: t),
                400, "ungueltige_anfrage", "POST /profile mit farbe rot")

        var gewechselt = false
        do {
            problem(try await klient.anfrage("PATCH", "/ich", json: Data(#"{"profil_id": "\#(neu.id)", "pin": "0000"}"#.utf8), token: t),
                    403, "pin_falsch", "PATCH /ich mit falscher PIN")
            let w = try await klient.anfrage("PATCH", "/ich", json: Data(#"{"profil_id": "\#(neu.id)", "pin": "\#(pin)"}"#.utf8), token: t)
            if pruefe(w.status == 200, "PATCH /ich mit PIN: Status \(w.status) statt 200") {
                gewechselt = true
                pruefe((try? Protokoll.decoder.decode(Ich.self, from: w.daten))?.profilId == neu.id, "PATCH /ich: profil_id nicht \(neu.id)")
                let sicht = Set(try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=500", token: t), "GET /titel mit Profil").eintraege.map(\.id))
                if vorher.fsk == nil, alle.count < 500 {
                    pruefe(sicht == ab0, "GET /titel mit FSK-0-Profil: \(sicht.count) Titel statt \(ab0.count) wie /titel?fsk=0")
                }
                if let gesperrt = alle.subtracting(ab0).sorted().first {
                    let d = try await klient.anfrage("GET", "/titel/\(gesperrt)", token: t)
                    problem(d, 403, "altersfreigabe", "GET /titel/\(gesperrt) mit FSK-0-Profil")
                    // Medien des gesperrten Titels: Datei, Stream (Range), Kapitel, Poster
                    if let gd = gesperrteDatei {
                        problem(try await klient.anfrage("GET", "/dateien/\(gd)/stream", kopf: ["Range": "bytes=0-1023"], token: t, hoechstens: 4096),
                                403, "altersfreigabe", "GET /dateien/\(gd)/stream mit FSK-0-Profil")
                        problem(try await klient.anfrage("GET", "/dateien/\(gd)", token: t), 403, "altersfreigabe", "GET /dateien/\(gd) mit FSK-0-Profil")
                        problem(try await klient.anfrage("GET", "/dateien/\(gd)/kapitel", token: t), 403, "altersfreigabe", "GET /dateien/\(gd)/kapitel mit FSK-0-Profil")
                    }
                    let bild = try await klient.anfrage("GET", "/titel/\(gesperrt)/bilder/poster", token: t, hoechstens: 4096)
                    if bild.status == 404 {
                        k.hinweise.append("S52: /titel/\(gesperrt)/bilder/poster mit FSK-0-Profil 404 (Server ohne Sperre der Bilder, oder es gibt das Bild nicht)")
                    } else {
                        problem(bild, 403, "altersfreigabe", "GET /titel/\(gesperrt)/bilder/poster mit FSK-0-Profil")
                    }
                    k.hinweise.append("S52: Medien von \(gesperrt) mit FSK-0-Profil gesperrt (Datei \(gesperrteDatei ?? "keine"), Poster \(bild.status))")
                } else {
                    k.hinweise.append("S52: jeder Titel ist ab 0, Sperre der Detailansicht nicht pruefbar")
                }
                // Serien ohne sichtbare Folge: Bilder und Folgenliste 403 (fehlen in /serien)
                let serienMit = Set(try dekodiere(Serienliste.self, try await klient.anfrage("GET", "/serien?limit=500", token: t), "GET /serien mit Profil").eintraege.map(\.id))
                pruefe(serienMit.isSubset(of: serienVorher), "GET /serien mit FSK-0-Profil: Serien, die es ohne Profil nicht gibt")
                if let gesperrt = serienVorher.subtracting(serienMit).sorted().first {
                    for pfad in ["/serien/\(gesperrt)/bilder/poster", "/serien/\(gesperrt)/folgen"] {
                        let a = try await klient.anfrage("GET", pfad, token: t)
                        if a.status == 404, pfad.hasSuffix("poster") {
                            k.hinweise.append("S52: \(pfad) mit FSK-0-Profil 404 (Server ohne Sperre der Serienbilder, oder es gibt das Bild nicht)")
                        } else {
                            problem(a, 403, "altersfreigabe", "GET \(pfad) mit FSK-0-Profil")
                        }
                    }
                }
                if let ohneFsk, let mit = try await rangeZeiten(messdatei, t) {
                    k.hinweise.append("S52: Mediensperre, Range 0-1023 von \(messdatei!), Median aus 30: Profil ohne FSK \(ohneFsk), mit FSK 0 \(mit)")
                }
            }
        } catch {
            meldungen.append("S52: \(error)")
        }
        // Aufraeumen: zurueck (ein Profil mit PIN ginge nur mit PIN, dann aufs Standardprofil) und loeschen
        if gewechselt {
            let ziel = vorher.pinGesetzt ? "null" : "\"\(vorher.id)\""
            let z = try await klient.anfrage("PATCH", "/ich", json: Data(#"{"profil_id": \#(ziel)}"#.utf8), token: t)
            pruefe(z.status == 200, "PATCH /ich zurueck: Status \(z.status)")
        }
        pruefe(try await klient.anfrage("DELETE", "/profile/\(neu.id)", token: t).status == 204, "DELETE /profile/\(neu.id) nicht 204")
        pruefe(try await klient.anfrage("GET", "/profile/\(neu.id)", token: t).status == 404, "GET /profile/\(neu.id) nach DELETE nicht 404")
        k.hinweise.append("S52: \(profile.count) Profile, Pruefprofil \(neu.id) (FSK 0, PIN) angelegt, gewechselt und geloescht; \(alle.subtracting(ab0).count) von \(alle.count) Titeln fuer FSK 0 gesperrt")
    }

    /// Median der Antwortzeit von 30 Range-Anfragen als Text ("1.2 ms (206)"); nil ohne Datei oder bei
    /// anderem Status als 206 und 403 (gesperrt: die Pruefung laeuft trotzdem ganz).
    private func rangeZeiten(_ datei: String?, _ t: String) async throws -> String? {
        guard let datei else { return nil }
        var z: [Double] = []
        var status = 0
        let uhr = ContinuousClock()
        for _ in 0..<30 {
            let start = uhr.now
            let a = try await klient.anfrage("GET", "/dateien/\(datei)/stream", kopf: ["Range": "bytes=0-1023"], token: t, hoechstens: 4096)
            guard a.status == 206 || a.status == 403 else { return nil }
            status = a.status
            let d = uhr.now - start
            z.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        let m = z.sorted()[z.count / 2]
        return "\(Double(Int(m * 10)) / 10) ms (\(status))"
    }
}
