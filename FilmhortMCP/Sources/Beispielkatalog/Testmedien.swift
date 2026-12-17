import FilmhortProtokoll
import Foundation

/// Synthetische Testmedien aus `pruefen/testmedien/` (erzeugt von `pruefen/testmedien.sh`): je
/// `<name>.soll.json` ein Titel mit einer Fassung, deren Technik aus den Sollwerten kommt und deren
/// Bytes echt sind. `/stream` liefert die Datei, `/inhalt/{pfad}` Dateien aus den Disc-Ordnern,
/// `/kapitel` die Kapitel aus dem Soll. Medien, deren Datei fehlt, bleiben weg.
public struct Testmedium: Sendable {
    public var name: String
    public var titel: Katalog.Eintrag
    public var datei: Datei
    /// Absoluter Pfad der Datei oder des Disc-Ordners.
    public var pfad: String
    public var kapitel: [Kapitel]
}

public enum Testmedien {
    public static let quelleId = "qu-testmedien"

    /// Felder aus `<name>.soll.json`, soweit der Katalog sie braucht.
    struct Soll: Decodable {
        struct Video: Decodable {
            var codec: String, breite: Int, hoehe: Int, bildrate_wert: Double, abtastung: String, hdr: String
            /// Bei Pulldown die gespeicherte Rate als Bruch, z. B. "24000/1001"
            var film_bildrate: String?
        }
        struct Ton: Decodable { var spur: Int, codec: String, sprache: String, kanaele: Int }
        /// Textspuren tragen `codec`, Bildspuren aus Abbildern (seit 10.11.) `format` (pgs, vobsub).
        struct Untertitel: Decodable {
            var codec: String?
            var format: String?
            var sprache: String
            var erzwungen: Bool
        }
        struct Kap: Decodable { var nummer: Int, start: Double, titel: String }
        struct Playlist: Decodable { var name: String }
        var name: String, datei: String, container: String, dauer: Double
        var video: Video
        var audio: [Ton]
        var untertitel: [Untertitel]
        var kapitel: [Kap]
        var playlists: [Playlist]?
    }

    /// Alle Testmedien im Ordner, nach Namen sortiert; IDs `tit-01nn`/`dat-01nn`.
    public static func lade(ordner: String) throws -> [Testmedium] {
        let fm = FileManager.default
        let namen = try fm.contentsOfDirectory(atPath: ordner).filter { $0.hasSuffix(".soll.json") }.sorted()
        var aus: [Testmedium] = []
        for n in namen {
            let soll = try JSONDecoder().decode(Soll.self, from: Data(contentsOf: URL(fileURLWithPath: ordner).appendingPathComponent(n)))
            let pfad = Pfad.dazu(ordner, soll.datei)
            guard let groesse = groesse(pfad) else { continue }
            let nr = 101 + aus.count
            aus.append(medium(soll, nummer: nr, pfad: pfad, groesse: groesse))
        }
        return aus
    }

    /// Bytes einer Datei oder aller Dateien eines Ordners; nil, wenn es nichts gibt.
    /// "24000/1001" -> 23.976…; nil ohne Angabe
    static func bruch(_ t: String?) -> Double? {
        guard let t else { return nil }
        let teile = t.split(separator: "/").compactMap { Double($0) }
        guard teile.count == 2, teile[1] > 0 else { return Double(t) }
        return teile[0] / teile[1]
    }

    static func groesse(_ pfad: String) -> Int64? {
        let fm = FileManager.default
        var ordner: ObjCBool = false
        guard fm.fileExists(atPath: pfad, isDirectory: &ordner) else { return nil }
        if !ordner.boolValue { return (try? fm.attributesOfItem(atPath: pfad)[.size] as? Int64) ?? nil }
        var summe: Int64 = 0
        for teil in fm.enumerator(atPath: pfad)?.allObjects.compactMap({ $0 as? String }) ?? [] {
            summe += (try? fm.attributesOfItem(atPath: Pfad.dazu(pfad, teil))[.size] as? Int64) ?? 0
        }
        return summe > 0 ? summe : nil
    }

    static func medium(_ s: Soll, nummer: Int, pfad: String, groesse: Int64) -> Testmedium {
        let did = "dat-0\(nummer)", tid = "tit-0\(nummer)"
        let (art, container): (DateiArt, Container) = switch s.container {
        case "bdmv": (.bdmvOrdner, .m2ts)
        case "video_ts": (.videoTsOrdner, .mpegPs)
        case "m2ts": (.m2ts, .m2ts)
        default: (.mkv, .mkv)
        }
        let playlist: Technik.Playlist? = switch s.container {
        case "bdmv": .init(nummer: 0, name: s.playlists?.first?.name ?? "00000.mpls", weitere: 0)
        case "video_ts": .init(nummer: 1, name: "titel-1", weitere: 0)
        default: nil
        }
        let codec: VideoCodec = s.video.codec == "mpeg2video" ? .mpeg2 : VideoCodec(rawValue: s.video.codec)
        let video = Technik.Video(codec: codec, profil: nil, breite: s.video.breite, hoehe: s.video.hoehe,
                                  bildrate: s.video.bildrate_wert, zeilensprung: s.video.abtastung == "zeilensprung",
                                  filmBildrate: Self.bruch(s.video.film_bildrate), hdr: [HDR(rawValue: s.video.hdr)])
        // Spurnummern wie die Stromindizes im Container: Video 0, dann Ton, dann Untertitel.
        let audio = s.audio.enumerated().map { i, a in
            AudioSpur(spur: i + 1, codec: AudioCodec(rawValue: a.codec), kanaele: a.kanaele, sprache: a.sprache,
                      bezeichnung: "\(a.codec.uppercased()) Pruefton", standard: i == 0)
        }
        let untertitel = s.untertitel.enumerated().map { i, u in
            UntertitelSpur(spur: s.audio.count + 1 + i, format: UntertitelFormat(rawValue: u.codec ?? u.format ?? "unbekannt"), sprache: u.sprache,
                           erzwungen: u.erzwungen, standard: false, angeboten: [.roh])
        }
        let dauer = s.dauer
        let technik = Technik(dauer: dauer, bitrate: Int(Double(groesse) * 8 / max(dauer, 0.001)), container: container,
                              playlist: playlist, video: video, audio: audio, untertitel: untertitel,
                              kapitelAnzahl: s.kapitel.isEmpty ? nil : s.kapitel.count)
        let ort = Speicherort(id: "so-0\(nummer)", quelleId: quelleId, pfad: s.datei, groesse: groesse,
                              zuletztGesehen: Beispieldaten.stand, erreichbar: true)
        let datei = Datei(id: did, titelId: tid, art: art, bezeichnung: "Testmedium \(s.name)", groesse: groesse,
                          speicherorte: [ort], technik: technik)
        let identitaet = Identitaet(titel: "Testmedium \(s.name)", jahr: 2026, laufzeitSoll: dauer, status: .offen,
                                    belege: [Beleg(feld: "titel", quelle: .dateiname, wert: .text(s.datei), passt: true)], herkunft: .dateiname)
        return Testmedium(name: s.name, titel: Katalog.Eintrag(id: tid, art: .film, identitaet: identitaet, fassungen: [did]),
                          datei: datei, pfad: pfad, kapitel: s.kapitel.map { Kapitel(nummer: $0.nummer, start: $0.start, titel: $0.titel) })
    }

    static func quelle(_ ordner: String, anzahl: Int) -> Quelle {
        Quelle(id: quelleId, name: "Testmedien", art: .lokal, wurzel: ordner, erreichbar: true,
               zuletztGescannt: Beispieldaten.stand, dateien: anzahl)
    }
}
