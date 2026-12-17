import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// Engine-Client, der DTS nur als Kern kann (wie die App seit Engine 54): `audio_eingeschraenkt`.
    static let profilDTSEingeschraenkt = """
    {"container": ["mkv", "mp4", "m2ts"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd"], "audio_eingeschraenkt": ["dts", "dtshd"], "untertitel": ["pgs", "webvtt"],
     "max_bitrate": 200000000, "max_aufloesung": {"breite": 3840, "hoehe": 2160}}
    """

    /// S79 (Server-Sitzung 76, Auftrag 70, nur lesend): Begleitton. Sucht unter den Abbildern aus S41 und der Stichprobe
    /// eine Fassung mit Spuren ab 20001; prueft Kennung, Quellspur, Tondatei, Stream, Aushandeln und Uebersicht.
    func s79() async throws {
        let t = try token()
        guard k.auskunft?.erweiterungen.contains(.begleitton) == true else { throw Ueberspringen(grund: "Server nennt begleitton nicht") }
        var gefunden: (titel: String, datei: Datei)?
        for (titel, d) in k.abbilder where d.technik.audio.contains(where: { $0.spur >= AudioSpur.ersteBegleitSpur }) {
            gefunden = (titel, d); break
        }
        var gelesen = 0
        if gefunden == nil {
            suche: for x in try await stichprobe() {
                gelesen += 1
                let a = try await klient.anfrage("GET", "/titel/\(x.id)", token: t)
                guard a.status == 200, let v = try? Protokoll.decoder.decode(Titel.self, from: a.daten) else { continue }
                for d in v.fassungen where d.technik.audio.contains(where: { $0.spur >= AudioSpur.ersteBegleitSpur }) {
                    gefunden = (v.id, d); break suche
                }
            }
        }
        guard let (titel, d) = gefunden else { throw Ueberspringen(grund: "keine Fassung mit Begleitton (S41 und \(gelesen) Titel der Stichprobe)") }
        let wo = "\(d.id)"
        let eigene = Dictionary(d.technik.audio.filter { $0.dateiId == nil }.map { ($0.spur, $0) }, uniquingKeysWith: { a, _ in a })
        var tondateien = Set<String>()
        for s in d.technik.audio where s.spur >= AudioSpur.ersteBegleitSpur {
            pruefe(s.codec == .eac3, "\(wo) Spur \(s.spur): codec \(s.codec.rawValue) statt eac3")
            guard pruefe(s.dateiId != nil && s.dateiId != d.id, "\(wo) Spur \(s.spur): ohne datei_id"), let id = s.dateiId else { continue }
            tondateien.insert(id)
            if let q = s.abgeleitetVon {
                let quelle = eigene[q]
                pruefe(quelle != nil && [.dts, .dtshd, .truehd].contains(quelle!.codec),
                       "\(wo) Spur \(s.spur): abgeleitet_von \(q) ist keine DTS-/TrueHD-Spur der Fassung")
                pruefe(quelle?.sprache == s.sprache, "\(wo) Spur \(s.spur): Sprache \(s.sprache ?? "-") statt \(quelle?.sprache ?? "-") der Quellspur")
            }
        }
        pruefe(d.technik.audio.filter { $0.dateiId == nil }.allSatisfy { $0.spur < AudioSpur.ersteBegleitSpur }, "\(wo): eigene Spur ab 20001")
        // Die Tondatei: eigene Kennung, rolle begleitton, nie eine Fassung des Titels
        let f = try await klient.anfrage("GET", "/titel/\(titel)/fassungen", token: t)
        let fassungen = (try? Protokoll.decoder.decode([Datei].self, from: f.daten)).map { $0.map(\.id) } ?? []
        for id in tondateien.sorted() {
            pruefe(!fassungen.contains(id), "\(id): Tondatei steht in /titel/\(titel)/fassungen")
            let a = try await klient.anfrage("GET", "/dateien/\(id)", token: t)
            guard pruefe(a.status == 200, "GET /dateien/\(id): Status \(a.status)"),
                  let td = try? Protokoll.decoder.decode(Datei.self, from: a.daten) else { continue }
            pruefe(td.rolle == .begleitton && td.technik.container == .mka && td.technik.video == nil,
                   "\(id): rolle \(td.rolle.rawValue), container \(td.technik.container.rawValue), Bild \(td.technik.video == nil ? "keins" : "da")")
            let s = try await klient.anfrage("GET", "/dateien/\(id)/stream", kopf: ["Range": "bytes=0-3"], token: t)
            pruefe(s.status == 206 && [UInt8](s.daten) == [0x1A, 0x45, 0xDF, 0xA3], "\(id)/stream: Status \(s.status), kein EBML-Kopf")
        }
        // Aushandeln: DTS nur eingeschraenkt -> die Begleitton-Spur mit eigener URL
        if let antwort = try await handle(titel, Self.profilDTSEingeschraenkt).1, let x = antwort.angebote.first(where: { $0.dateiId == d.id }) {
            let b = (x.audio ?? []).filter { $0.spur >= AudioSpur.ersteBegleitSpur }
            if pruefe(!b.isEmpty, "\(wo) mit audio_eingeschraenkt [dts, dtshd]: keine Spur ab 20001 im Angebot \(x.art.rawValue)") {
                for s in b where x.art != .remux {
                    pruefe(s.url?.contains("/dateien/\(s.dateiId ?? "?")/stream") == true, "\(wo) Spur \(s.spur): url \(s.url ?? "-")")
                }
            }
        } else {
            k.hinweise.append("S79: kein Angebot fuer \(wo) mit audio_eingeschraenkt.")
        }
        // Uebersicht: mit hoechstens betroffen (braucht lesen)
        let u = try await klient.anfrage("GET", "/auftraege/uebersicht", token: t)
        if u.status == 200, let ue = try? Protokoll.decoder.decode(Auftragsuebersicht.self, from: u.daten) {
            if pruefe(ue.begleitton != nil, "GET /auftraege/uebersicht ohne begleitton"), let b = ue.begleitton {
                pruefe(b.mit >= 1 && b.mit <= b.betroffen, "uebersicht.begleitton: mit \(b.mit), betroffen \(b.betroffen)")
            }
        }
        k.hinweise.append("S79: \(wo) mit \(tondateien.count) Tondatei(en), Spuren \(d.technik.audio.filter { $0.spur >= AudioSpur.ersteBegleitSpur }.map(\.spur)).")
    }
}
