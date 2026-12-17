// Portiert aus filmhort-app (FilmhortEngine/Bluray/BlurayDisc.swift, Stand 08.11.2026), ohne
// Foundation und ohne den Demuxer (der bleibt in der App). Gleiche oeffentliche Form; `FileProvider`
// liefert hier `[UInt8]` statt `Data` und einen `Bereichsleser` statt `ByteSource`.

/// Zugriff auf eine Verzeichnisstruktur (BDMV), etwa die Dateien eines Disc-Abbilds.
/// Pfade sind relativ zur Wurzel und benutzen "/" ("BDMV/PLAYLIST/00800.mpls").
public protocol FileProvider: Sendable {
    func source(_ path: String) throws -> any Bereichsleser
    /// Dateinamen in einem Ordner
    func list(_ directory: String) async throws -> [String]
    /// Ganze (kleine) Datei; nil, wenn es sie nicht gibt. Andere Fehler (Lesen, Netz) werden geworfen.
    func contents(of path: String) async throws -> [UInt8]?
    var description: String { get }
}

public enum FileProviderError: Error, CustomStringConvertible, Sendable {
    case notFound(String)
    case tooLarge(String, Int)
    public var description: String {
        switch self {
        case let .notFound(p): "Datei fehlt: \(p)"
        case let .tooLarge(p, n): "Datei zu gross fuer vollstaendiges Lesen: \(p) (\(n) Byte)"
        }
    }
}

public extension FileProvider {
    /// Obergrenze fuer contents(of:): MPLS/CLPI/index.bdmv sind klein, eine CLPI selten ueber 1 MB.
    static var contentsLimit: Int { 32 << 20 }

    func readAll(_ path: String) async throws -> [UInt8] {
        guard let d = try await contents(of: path) else { throw FileProviderError.notFound(path) }
        return d
    }
}

/// BDMV-Struktur: Playlists lesen, Hauptplaylist bestimmen, Clips oeffnen.
public struct BlurayDisc: Sendable {
    public let provider: any FileProvider
    /// Pfad zum BDMV-Ordner relativ zur Wurzel des Providers ("BDMV" oder "")
    public let bdmv: String
    public let playlists: [BlurayPlaylist]

    public static func open(_ provider: any FileProvider) async throws -> BlurayDisc {
        var bdmv: String?
        for candidate in ["BDMV", ""] {
            let path = candidate.isEmpty ? "index.bdmv" : "\(candidate)/index.bdmv"
            if try await provider.contents(of: path) != nil { bdmv = candidate; break }
        }
        guard let bdmv else { throw BlurayError.noBDMV }
        let dir = bdmv.isEmpty ? "PLAYLIST" : "\(bdmv)/PLAYLIST"
        let names = try await provider.list(dir).filter { $0.lowercased().hasSuffix(".mpls") }
        // Gleichzeitig laden: Discs haben bis zu einige hundert Playlists, per HTTP je eine Rundreise
        let lists = try await withThrowingTaskGroup(of: BlurayPlaylist?.self) { group in
            var running = 0
            var out: [BlurayPlaylist] = []
            for name in names {
                if running >= 8, let r = try await group.next() { running -= 1; if let r { out.append(r) } }
                group.addTask {
                    // Eine kaputte oder fehlende Playlist ist kein Grund, die Disc abzulehnen
                    guard let data = try await provider.contents(of: "\(dir)/\(name)") else { return nil }
                    return try? BlurayPlaylist.parse(data, name: name)
                }
                running += 1
            }
            for try await r in group { if let r { out.append(r) } }
            return out.sorted { $0.name < $1.name }
        }
        return BlurayDisc(provider: provider, bdmv: bdmv, playlists: lists)
    }

    func path(_ sub: String) -> String { bdmv.isEmpty ? sub : "\(bdmv)/\(sub)" }

    /// Hauptfilm, in Stufen (docs/spike-2-udf.md, Hauptplaylist):
    /// 1. Schleifen zuletzt: Playlists, deren Spielzeit zu mehr als 10 % aus Wiederholungen besteht
    ///    (Verwirr-Playlists von Lionsgate, Fox, HBO haengen einen kurzen Clip hundertfach aneinander).
    /// 2. Danach Sammlungen ("alle abspielen": ab 3 PlayItems, jedes auch als eigene Playlist, nicht
    ///    nahtlos verbunden), Playlists, die mit einer anderen ganz beginnen und hinten mehr als eine
    ///    Minute, aber weniger als ein Viertel anhaengen (Film mit angehaengtem Bonus), und zerhackte
    ///    Playlists: ab 100 PlayItems, nicht nahtlos, im Mittel unter einer Minute je PlayItem. Das ist
    ///    die Verschleierung ohne Wiederholung (viele verschiedene kurze Clips, zusammen laenger als der
    ///    Film); ein Film aus Rollen haengt nahtlos und hat Rollen von Minuten (Server-Sitzung 56).
    /// 3. Unter den uebrigen, die mindestens 60 % der laengsten eindeutigen Spielzeit haben, die mit den
    ///    meisten Ton- und Untertitelspuren (Bonus-Fassungen wie ein Extraction Mode haben weniger).
    /// 4. Dann laengste eindeutige Spielzeit (auf Sekunden), mehr Kapitel, weniger PlayItems, Name.
    public var mainPlaylist: BlurayPlaylist? { Self.mainPlaylist(playlists) }

    public static func mainPlaylist(_ playlists: [BlurayPlaylist]) -> BlurayPlaylist? {
        let alle = playlists.filter { !$0.items.isEmpty && $0.uniqueDuration > 0 }
        guard !alle.isEmpty else { return playlists.first { !$0.items.isEmpty } }
        let einzeln = Set(alle.filter { $0.items.count == 1 }.map { Abschnitt($0.items[0]) })
        func stufe(_ p: BlurayPlaylist) -> Int {
            if (p.duration - p.uniqueDuration) * 10 > p.duration { return 2 }
            // Filmrollen haengen nahtlos (connection_condition 5 oder 6), Bonusstuecke nicht
            let nahtlos = p.items.dropFirst().contains { [5, 6].contains($0.connectionCondition) }
            if p.items.count >= 3 && !nahtlos && p.items.allSatisfy({ einzeln.contains(Abschnitt($0)) }) { return 1 }
            if p.items.count >= 100 && !nahtlos && p.uniqueDuration < Nanoseconds(p.items.count) * 60_000_000_000 { return 1 }
            let teile = p.items.map(Abschnitt.init)
            for q in alle where q.items.count < p.items.count && q.name != p.name {
                let anfang = q.items.map(Abschnitt.init)
                let mehr = p.duration - q.duration
                if Array(teile.prefix(anfang.count)) == anfang && mehr > 60_000_000_000 && mehr * 4 < p.duration { return 1 }
            }
            return 0
        }
        let stufen = alle.map { ($0, stufe($0)) }
        let beste = stufen.map(\.1).min()!
        let kandidaten = stufen.filter { $0.1 == beste }.map(\.0)
        let laengste = kandidaten.map(\.uniqueDuration).max()!
        let lang = kandidaten.filter { $0.uniqueDuration * 10 >= laengste * 6 }
        let spuren = lang.map(\.trackCount).max()!
        return lang.filter { $0.trackCount == spuren }.max { a, b in
            let ua = a.uniqueDuration / 1_000_000_000, ub = b.uniqueDuration / 1_000_000_000
            if ua != ub { return ua < ub }
            if a.chapters.count != b.chapters.count { return a.chapters.count < b.chapters.count }
            if a.items.count != b.items.count { return a.items.count > b.items.count }
            return a.name > b.name
        }
    }

    /// Ein PlayItem als Stueck eines Clips, zum Vergleichen ueber Playlists hinweg.
    private struct Abschnitt: Hashable {
        let clip: String, von: Int, bis: Int
        init(_ i: BlurayPlayItem) { clip = i.clip; von = i.inTime; bis = i.outTime }
    }

    public func clipInfo(_ clip: String) async throws -> BlurayClipInfo? {
        guard let data = try await provider.contents(of: path("CLIPINF/\(clip).clpi")) else { return nil }
        return try BlurayClipInfo.parse(data)
    }

    public func streamSource(_ clip: String) throws -> any Bereichsleser {
        try provider.source(path("STREAM/\(clip).m2ts"))
    }
}
