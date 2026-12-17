import Foundation

/// Traegt in eine fertige MP4-Datei die Konfigurationsboxen `dac3` (AC-3) und `dec3` (E-AC-3) nach, die
/// AVAssetWriter beim Durchreichen nicht schreibt (ETSI TS 102 366 Annex F verlangt sie; ohne `dec3`
/// uebersieht AVFoundation die E-AC-3-Spur ganz). Setzt voraus, dass `moov` die letzte Box ist
/// (AVAssetWriter ohne shouldOptimizeForNetworkUse); dann wird nur der Dateischwanz neu geschrieben.
enum MP4Nachbesserung {
    enum Fehler: Error, CustomStringConvertible {
        case moovNichtAmEnde
        case struktur(String)
        var description: String {
            switch self {
            case .moovNichtAmEnde: return "moov liegt nicht am Dateiende, Konfigurationsboxen nicht nachgetragen"
            case .struktur(let s): return "MP4-Struktur: \(s)"
            }
        }
    }

    /// `boxen`: je Tonspur in Reihenfolge der `trak`-Boxen nach der Videospur, (Box-Name, Inhalt) oder nil.
    /// Liefert die Zahl der eingetragenen Boxen.
    static func tonboxenNachtragen(pfad: String, boxen: [(String, Data)?]) throws -> Int {
        let fh = try FileHandle(forUpdating: URL(fileURLWithPath: pfad))
        defer { try? fh.close() }
        let groesse = Int(try fh.seekToEnd())
        // Top-Level-Boxen bis zum moov durchgehen
        var p = 0
        var moov: (anfang: Int, laenge: Int)?
        while p + 8 <= groesse {
            try fh.seek(toOffset: UInt64(p))
            guard let kopf = try fh.read(upToCount: 16), kopf.count >= 8 else { break }
            var laenge = Int(be32(kopf, 0))
            let typ = String(decoding: kopf[4..<8], as: UTF8.self)
            if laenge == 1, kopf.count >= 16 { laenge = Int(be64(kopf, 8)) }
            if laenge == 0 { laenge = groesse - p }
            if typ == "moov" { moov = (p, laenge) }
            p += laenge
        }
        guard let moov else { throw Fehler.struktur("kein moov") }
        guard moov.anfang + moov.laenge == groesse else { throw Fehler.moovNichtAmEnde }
        try fh.seek(toOffset: UInt64(moov.anfang))
        guard let alt = try fh.read(upToCount: moov.laenge), alt.count == moov.laenge else { throw Fehler.struktur("moov unlesbar") }
        var tonIndex = -2   // erste trak ist Video (-> -1), die erste Tonspur bekommt 0
        var eingetragen = 0
        let neu = try patchen(alt, pfad: [], tonIndex: &tonIndex, boxen: boxen, eingetragen: &eingetragen)
        if eingetragen == 0 { return 0 }
        try fh.truncate(atOffset: UInt64(moov.anfang))
        try fh.seek(toOffset: UInt64(moov.anfang))
        try fh.write(contentsOf: neu)
        return eingetragen
    }

    private static let behaelter: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    /// Gibt die Box (inkl. Kopf) mit nachgetragenen Kind-Boxen zurueck.
    private static func patchen(_ box: Data, pfad: [String], tonIndex: inout Int, boxen: [(String, Data)?], eingetragen: inout Int) throws -> Data {
        guard box.count >= 8 else { return box }
        let typ = String(decoding: box[box.startIndex + 4..<box.startIndex + 8], as: UTF8.self)
        let kopfLaenge = be32(box, 0) == 1 ? 16 : 8
        var inhalt = box.subdata(in: box.startIndex + kopfLaenge..<box.endIndex)
        if typ == "trak" { tonIndex += 1 }
        if behaelter.contains(typ) {
            inhalt = try kinderPatchen(inhalt, pfad: pfad + [typ], tonIndex: &tonIndex, boxen: boxen, eingetragen: &eingetragen)
        } else if typ == "stsd" {
            // FullBox: version/flags (4) + entry_count (4), dann die Sample-Entries
            guard inhalt.count >= 8 else { return box }
            let kopf = inhalt.subdata(in: inhalt.startIndex..<inhalt.startIndex + 8)
            var eintraege = try kinderPatchen(inhalt.subdata(in: inhalt.startIndex + 8..<inhalt.endIndex), pfad: pfad + [typ], tonIndex: &tonIndex, boxen: boxen, eingetragen: &eingetragen)
            var d = kopf; d.append(eintraege); inhalt = d
            eintraege.removeAll()
        } else if typ == "ac-3" || typ == "ec-3", tonIndex >= 0, tonIndex < boxen.count, let (name, daten) = boxen[tonIndex] {
            // AudioSampleEntry: 28 Byte feste Felder, dann Kind-Boxen
            guard inhalt.count >= 28 else { return box }
            let kinder = inhalt.subdata(in: inhalt.startIndex + 28..<inhalt.endIndex)
            if !enthaelt(kinder, name) {
                var kind = Data(); kind.be32(UInt32(8 + daten.count)); kind.append(contentsOf: Array(name.utf8)); kind.append(daten)
                inhalt.append(kind)
                eingetragen += 1
            }
        }
        var d = Data()
        if kopfLaenge == 16 { d.be32(1); d.append(contentsOf: Array("\(typ)".utf8)); d.be64(UInt64(16 + inhalt.count)) } else { d.be32(UInt32(8 + inhalt.count)); d.append(contentsOf: Array(typ.utf8)) }
        d.append(inhalt)
        return d
    }

    private static func kinderPatchen(_ daten: Data, pfad: [String], tonIndex: inout Int, boxen: [(String, Data)?], eingetragen: inout Int) throws -> Data {
        var aus = Data()
        var p = daten.startIndex
        while p + 8 <= daten.endIndex {
            var laenge = Int(be32(daten, p - daten.startIndex))
            if laenge == 1, p + 16 <= daten.endIndex { laenge = Int(be64(daten, p - daten.startIndex + 8)) }
            if laenge == 0 { laenge = daten.endIndex - p }
            guard laenge >= 8, p + laenge <= daten.endIndex else { throw Fehler.struktur("Box-Laenge in \(pfad.joined(separator: "/"))") }
            aus.append(try patchen(daten.subdata(in: p..<p + laenge), pfad: pfad, tonIndex: &tonIndex, boxen: boxen, eingetragen: &eingetragen))
            p += laenge
        }
        return aus
    }

    private static func enthaelt(_ kinder: Data, _ name: String) -> Bool {
        var p = kinder.startIndex
        while p + 8 <= kinder.endIndex {
            let laenge = Int(be32(kinder, p - kinder.startIndex))
            if String(decoding: kinder[p + 4..<p + 8], as: UTF8.self) == name { return true }
            if laenge < 8 { return false }
            p += laenge
        }
        return false
    }

    static func be32(_ d: Data, _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(d[d.startIndex + o + $1]) } }
    static func be64(_ d: Data, _ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 << 8 | UInt64(d[d.startIndex + o + $1]) } }
}

extension Data {
    mutating func be64(_ v: UInt64) { for s in stride(from: 56, through: 0, by: -8) { append(UInt8((v >> UInt64(s)) & 0xFF)) } }
}
