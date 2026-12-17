import FilmhortProtokoll
import Foundation

/// S51: Bilder (`bilder.poster`, `bilder.hintergrund` der Detailansicht, `poster` und `hintergrund` der
/// Serien) liefern `200` mit einem Bild, dessen Bytes zum Content-Type passen (JPEG, PNG, WebP nach
/// `Bildmasse` aus FilmhortProtokoll); ein Hintergrund ist quer (mindestens 4:3). Dazu: ein Bild, das
/// die Detailansicht nicht nennt, und eine unbekannte Bildart geben `404`.
extension Pruefung {
    /// Hoechstens so viele Detailansichten und Bilder je Lauf.
    static let bilderDetails = 40, bilderHoechstens = 16

    func s51() async throws {
        let t = try token()
        var bilder: [(wo: String, art: String, url: String)] = []
        var ohneHintergrund: String?, ersterTitel: String?
        for kurz in try await alleTitel().prefix(Self.bilderDetails) {
            let a = try await klient.anfrage("GET", "/titel/\(kurz.id)", token: t)
            guard a.status == 200, let titel = try? Protokoll.decoder.decode(Titel.self, from: a.daten) else { continue }
            if ersterTitel == nil { ersterTitel = titel.id }
            if let p = titel.bilder?.poster { bilder.append((titel.id, "poster", p)) }
            if let h = titel.bilder?.hintergrund { bilder.append((titel.id, "hintergrund", h)) } else if ohneHintergrund == nil { ohneHintergrund = titel.id }
        }
        let s = try await klient.anfrage("GET", "/serien?limit=500", token: t)
        if s.status == 200, let l = try? Protokoll.decoder.decode(Serienliste.self, from: s.daten) {
            for serie in l.eintraege {
                if let p = serie.poster { bilder.append((serie.id, "poster", p)) }
                if let h = serie.hintergrund { bilder.append((serie.id, "hintergrund", h)) }
            }
        }
        guard !bilder.isEmpty else { throw Ueberspringen(grund: "keine Bilder in den ersten \(Self.bilderDetails) Titeln und den Serien") }
        // Hintergruende zuerst (seltener), dann Poster; jede Art aus Titeln und Serien
        let auswahl = (bilder.filter { $0.art == "hintergrund" }.prefix(Self.bilderHoechstens / 2)
            + bilder.filter { $0.art == "poster" }.prefix(Self.bilderHoechstens / 2))
        var gesehen: [String: Int] = [:]
        var querePoster: [String] = []
        for b in auswahl {
            let wo = "\(b.wo) \(b.art)"
            let a = try await klient.anfrage("GET", unterBasis(b.url), token: t)
            guard pruefe(a.status == 200, "\(wo): GET \(b.url) Status \(a.status) statt 200") else { continue }
            let typ = a.inhaltstyp
            let bytes = [UInt8](a.daten)
            guard pruefe(typ.hasPrefix("image/"), "\(wo): Content-Type \(typ) statt image/*") else { continue }
            guard let erkannt = Bildmasse.typ(bytes) else {
                pruefe(false, "\(wo): \(bytes.count) Bytes sind weder JPEG noch PNG noch WebP (Content-Type \(typ))"); continue
            }
            pruefe(erkannt == typ, "\(wo): Content-Type \(typ), die Bytes sind \(erkannt)")
            gesehen[erkannt, default: 0] += 1
            guard let m = Bildmasse.masse(bytes), m.breite > 0, m.hoehe > 0 else {
                pruefe(false, "\(wo): Breite und Hoehe nicht lesbar"); continue
            }
            if b.art == "hintergrund" {
                pruefe(Bildmasse.querformat(bytes), "\(wo): \(m.breite) x \(m.hoehe) ist nicht quer (mindestens 4:3)")
            } else if m.breite > m.hoehe {
                querePoster.append("\(b.wo) \(m.breite) x \(m.hoehe)")
            }
        }
        if let id = ohneHintergrund {
            problem(try await klient.anfrage("GET", "/titel/\(id)/bilder/hintergrund", token: t), 404, "nicht_gefunden", "\(id): Hintergrund, den die Detailansicht nicht nennt")
        }
        if let id = ersterTitel {
            problem(try await klient.anfrage("GET", "/titel/\(id)/bilder/pruef-unbekannt", token: t), 404, "nicht_gefunden", "unbekannte Bildart")
        }
        if !querePoster.isEmpty {
            k.hinweise.append("S51: \(querePoster.count) Poster quer (\(querePoster.prefix(3).joined(separator: ", "))\(querePoster.count > 3 ? ", ..." : "")); Clients, die hochkant beschneiden, verlieren viel")
        }
        k.hinweise.append("S51: \(auswahl.count) von \(bilder.count) Bildern geladen (\(gesehen.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))")
    }
}
