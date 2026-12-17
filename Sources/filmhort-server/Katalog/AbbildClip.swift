import FilmhortKern
import FilmhortProtokoll

/// Innere Datei einer Fassung in `.iso`/`.img` fuer Angebote `abbild_inhalt` (docs/server.md,
/// Aushandeln):
///
/// - Blu-ray, Playlist aus genau einem PlayItem ohne Winkel, das den ganzen Clip spielt (IN am
///   Anfang, OUT am Ende, je auf eine Sekunde): die M2TS selbst unter `/inhalt/BDMV/STREAM/...`.
/// - Blu-ray sonst (mehrere Clips, Seamless Branching, Rollen, ein Teil eines Clips): der
///   Titelstrom `/titelstrom`, die Clips von IN bis OUT nacheinander (M2TS).
/// - DVD: der Titelstrom aus den Zellen des Titels (MPEG-PS).
///
/// Winkel (seit Server-Sitzung 28): immer der erste, bei Blu-ray der Clip des PlayItems selbst, bei DVD
/// die ILVUs der ersten Zelle des Winkelblocks (Titelstrom).
enum AbbildClip {
    struct Innen: Sendable, Equatable {
        /// Pfad unter `/dateien/{id}/`.
        var pfad: String
        var container: Container
    }

    static func dvd(_ d: Datei) -> Bool { !(d.technik.playlist?.name.lowercased().hasSuffix(".mpls") ?? true) }

    /// Braucht dieser Client fuer diese Fassung ueberhaupt eine innere Datei?
    static func gefragt(_ d: Datei, _ f: Faehigkeiten) -> Bool {
        [.iso, .img].contains(d.technik.container) && !f.container.contains(d.technik.container) && d.technik.playlist != nil
            && f.container.contains(dvd(d) ? .mpegPs : .m2ts)
    }

    static func innen(_ abbild: String, _ d: Datei) async -> Innen? {
        guard let pl = d.technik.playlist, let fs = try? await Abbild.oeffnen(try LokaleDatei(pfad: abbild)),
              let dateien = try? await AbbildDateien.oeffnen(fs) else { return nil }
        if dvd(d) {
            guard let disc = try? await DVDDisc.open(dateien), let t = disc.titel.first(where: { $0.name == pl.name }),
                  (try? await Titelstrom.dvd(dateien, disc, titel: t)) != nil else { return nil }
            return Innen(pfad: "titelstrom", container: .mpegPs)
        }
        guard let disc = try? await BlurayDisc.open(dateien),
              let p = disc.playlists.first(where: { Int($0.name.prefix { $0 != "." }) == pl.nummer }),
              !p.items.isEmpty else { return nil }
        if p.items.count == 1, let i = p.items.first {
            let c = try? await disc.clipInfo(i.clip)
            if let von = c?.presentationStart, let bis = c?.presentationEnd, !ganz(i, von: von, bis: bis) {
                return Innen(pfad: "titelstrom", container: .m2ts)
            }
            return Innen(pfad: "inhalt/BDMV/STREAM/\(i.clip).m2ts", container: .m2ts)
        }
        return Innen(pfad: "titelstrom", container: .m2ts)
    }

    /// IN/OUT (45 kHz) decken den Clip bis auf eine Sekunde.
    static func ganz(_ i: BlurayPlayItem, von: Int, bis: Int) -> Bool {
        abs(i.inTime - von) <= 45_000 && abs(bis - i.outTime) <= 45_000
    }
}
