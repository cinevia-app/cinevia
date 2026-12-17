import FilmhortProtokoll
import Foundation

/// S40: Der Server beschreibt die synthetischen Testmedien (`pruefen/testmedien.sh`) so, wie ihre
/// Sollwerte es sagen, und liefert ihre Bytes unveraendert. Voraussetzung: der Server hat den Ordner
/// als Quelle eingelesen (beim Beispielserver `--testmedien`), die Pruefung kennt ihn (`--testmedien`).
extension Pruefung {
    /// Was S40 aus `<name>.soll.json` braucht.
    struct Soll: Decodable {
        struct Video: Decodable { var codec: String, breite: Int, hoehe: Int, bildrate_wert: Double, abtastung: String, hdr: String }
        struct Ton: Decodable { var codec: String, sprache: String, kanaele: Int }
        struct Untertitel: Decodable { var erzwungen: Bool? }
        struct Kap: Decodable { var start: Double }
        var name: String, datei: String, container: String, dauer: Double
        var video: Video
        var audio: [Ton]
        var untertitel: [Untertitel]
        var kapitel: [Kap]
    }

    static func ladeSoll(_ ordner: String) throws -> [(Soll, String)] {
        let namen = try FileManager.default.contentsOfDirectory(atPath: ordner).filter { $0.hasSuffix(".soll.json") }.sorted()
        return try namen.compactMap { n in
            let s = try JSONDecoder().decode(Soll.self, from: Data(contentsOf: URL(fileURLWithPath: ordner).appendingPathComponent(n)))
            let pfad = (ordner as NSString).appendingPathComponent(s.datei)
            return FileManager.default.fileExists(atPath: pfad) ? (s, pfad) : nil
        }
    }

    /// Fassung zum Testmedium: Speicherort mit dem Dateinamen des Mediums. Gesucht wird ueber den Namen.
    func fassung(_ s: Soll, _ t: String) async throws -> Datei? {
        for suche in [s.name, "testmedium \(s.name)"] {
            let q = suche.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? suche
            let a = try await klient.anfrage("GET", "/titel?suche=\(q)&limit=20", token: t)
            guard a.status == 200, let r = try? Protokoll.decoder.decode(Suchergebnis.self, from: a.daten) else { continue }
            for kurz in r.eintraege {
                guard let v = try await titelVoll(kurz.id, t) else { continue }
                if let d = v.fassungen.first(where: { $0.speicherorte.contains { ($0.pfad as NSString).lastPathComponent == s.datei } }) {
                    return d
                }
            }
        }
        return nil
    }

    /// Abweichungen der Technik vom Soll.
    static func vergleiche(_ s: Soll, _ d: Datei) -> [String] {
        var f: [String] = []
        let tk = d.technik
        if let dauer = tk.dauer { if abs(dauer - s.dauer) > 0.1 { f.append("dauer \(dauer) statt \(s.dauer)") } } else { f.append("dauer fehlt") }
        if let v = tk.video {
            let codec = s.video.codec == "mpeg2video" ? "mpeg2" : s.video.codec
            if v.codec.rawValue != codec { f.append("video.codec \(v.codec.rawValue) statt \(codec)") }
            if (v.breite, v.hoehe) != (s.video.breite, s.video.hoehe) { f.append("Aufloesung \(v.breite)x\(v.hoehe) statt \(s.video.breite)x\(s.video.hoehe)") }
            if let r = v.bildrate, abs(r - s.video.bildrate_wert) > 0.01 { f.append("bildrate \(r) statt \(s.video.bildrate_wert)") }
            if let z = v.zeilensprung, z != (s.video.abtastung == "zeilensprung") { f.append("zeilensprung \(z)") }
            if !v.hdr.map(\.rawValue).contains(s.video.hdr) { f.append("hdr \(v.hdr.map(\.rawValue)) ohne \(s.video.hdr)") }
        } else { f.append("video fehlt") }
        if tk.audio.count != s.audio.count {
            f.append("\(tk.audio.count) Tonspuren statt \(s.audio.count)")
        } else {
            for (i, (ist, soll)) in zip(tk.audio, s.audio).enumerated() {
                if ist.codec.rawValue != soll.codec { f.append("Ton \(i + 1): codec \(ist.codec.rawValue) statt \(soll.codec)") }
                if let k = ist.kanaele, k != soll.kanaele { f.append("Ton \(i + 1): \(k) Kanaele statt \(soll.kanaele)") }
                if ist.sprache != soll.sprache { f.append("Ton \(i + 1): sprache \(ist.sprache ?? "-") statt \(soll.sprache)") }
            }
        }
        if tk.untertitel.count != s.untertitel.count {
            f.append("\(tk.untertitel.count) Untertitelspuren statt \(s.untertitel.count)")
        } else if tk.untertitel.map({ $0.erzwungen ?? false }) != s.untertitel.map({ $0.erzwungen ?? false }) {
            f.append("erzwungen \(tk.untertitel.map { $0.erzwungen ?? false }) statt \(s.untertitel.map { $0.erzwungen ?? false })")
        }
        if !s.kapitel.isEmpty, tk.kapitelAnzahl != s.kapitel.count { f.append("kapitel_anzahl \(tk.kapitelAnzahl.map(String.init) ?? "-") statt \(s.kapitel.count)") }
        return f
    }

    /// Bytes ab `von` aus der lokalen Datei.
    static func lokal(_ pfad: String, _ von: Int64, _ n: Int) -> Data? {
        guard let h = FileHandle(forReadingAtPath: pfad) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(von))
        return h.readData(ofLength: n)
    }

    /// Erste Datei im Disc-Ordner fuer den Bytevergleich ueber `/inhalt`.
    static func innereDatei(_ s: Soll) -> String? {
        switch s.container {
        case "bdmv": "BDMV/PLAYLIST/00000.mpls"
        case "video_ts": "VIDEO_TS/VTS_01_0.IFO"
        default: nil
        }
    }

    func s40() async throws {
        guard let ordner = einstellungen.testmedien else { throw Ueberspringen(grund: "ohne --testmedien") }
        let t = try token()
        let medien = try Self.ladeSoll(ordner)
        guard !medien.isEmpty else { throw Ueberspringen(grund: "keine Testmedien in \(ordner) (pruefen/testmedien.sh)") }
        var gefunden: [String] = [], fehlend: [String] = []
        for (s, pfad) in medien {
            guard let d = try await fassung(s, t) else { fehlend.append(s.name); continue }
            gefunden.append("\(s.name)=\(d.id)")
            var f = Self.vergleiche(s, d)
            let id = d.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? d.id
            // Kapitel
            if !s.kapitel.isEmpty {
                let a = try await klient.anfrage("GET", "/dateien/\(id)/kapitel", token: t)
                if a.status == 200, let w = try? JSONWert.lies(a.daten), let e = w["eintraege"]?.liste {
                    let ist = e.compactMap { $0["start"]?.zahl }
                    let soll = s.kapitel.map(\.start)
                    if ist.count != soll.count || zip(ist, soll).contains(where: { abs($0 - $1) > 0.01 }) {
                        f.append("Kapitel \(ist) statt \(soll)")
                    }
                } else {
                    f.append("GET /dateien/{id}/kapitel: Status \(a.status)")
                }
            }
            // Bytes: Anfang und Mitte der Datei, bei Disc-Ordnern eine innere Datei
            let (weg, datei): (String, String) = if let innen = Self.innereDatei(s) {
                ("/dateien/\(id)/inhalt/\(innen.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? innen)",
                 (pfad as NSString).appendingPathComponent(innen))
            } else { ("/dateien/\(id)/stream", pfad) }
            let groesse = ((try? FileManager.default.attributesOfItem(atPath: datei)[.size]) as? Int64) ?? 0
            for von in Set([0, groesse / 2 / 188 * 188]) where groesse > 0 {
                let n = Int(min(65_536, groesse - von))
                let a = try await klient.anfrage("GET", weg, kopf: ["Range": "bytes=\(von)-\(von + Int64(n) - 1)"], token: t, hoechstens: n + 1024)
                if a.status != 206 && !(a.status == 200 && von == 0 && Int64(n) == groesse) {
                    f.append("\(weg) ab \(von): Status \(a.status)")
                } else if a.daten != Self.lokal(datei, von, n) {
                    f.append("\(weg) ab \(von): Bytes weichen von der Datei ab")
                }
            }
            pruefe(f.isEmpty, "\(s.name) (\(d.id)): \(f.joined(separator: ", "))")
        }
        guard !gefunden.isEmpty else {
            throw Ueberspringen(grund: "der Server kennt keines der \(medien.count) Testmedien; den Ordner als Quelle einlesen lassen")
        }
        k.hinweise.append("S40: \(gefunden.count) von \(medien.count) Testmedien gefunden (\(gefunden.joined(separator: ", ")))"
                          + (fehlend.isEmpty ? "." : "; nicht gefunden: \(fehlend.joined(separator: ", "))."))
    }
}
