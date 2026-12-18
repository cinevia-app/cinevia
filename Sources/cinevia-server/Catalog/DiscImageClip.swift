import CineviaCore
import CineviaProtocol

/// Inner file of a variant in `.iso`/`.img` for `disc_image_content` offers (docs/server.md,
/// negotiation):
///
/// - Blu-ray, playlist of exactly one PlayItem without angles that plays the whole clip (IN at the
///   start, OUT at the end, each to within one second): the M2TS itself under `/content/BDMV/STREAM/...`.
/// - Blu-ray otherwise (several clips, seamless branching, roles, part of a clip): the
///   title stream `/title-stream`, the clips from IN to OUT one after another (M2TS).
/// - DVD: the title stream from the cells of the title (MPEG-PS).
///
/// Angles (since server session 28): always the first, for Blu-ray the clip of the PlayItem itself, for DVD
/// the ILVUs of the first cell of the angle block (title stream).
enum DiscImageClip {
    struct Inner: Sendable, Equatable {
        /// Path under `/files/{id}/`.
        var path: String
        var container: Container
    }

    static func dvd(_ d: File) -> Bool { !(d.tech.playlist?.name.lowercased().hasSuffix(".mpls") ?? true) }

    /// Does this client need an inner file for this variant at all?
    static func asked(_ d: File, _ f: Capabilities) -> Bool {
        [.iso, .img].contains(d.tech.container) && !f.container.contains(d.tech.container) && d.tech.playlist != nil
            && f.container.contains(dvd(d) ? .mpegPs : .m2ts)
    }

    static func inner(_ discImage: String, _ d: File) async -> Inner? {
        guard let pl = d.tech.playlist, let fs = try? await DiscImage.openFile(try LocalFile(path: discImage)),
              let files = try? await DiscImageFiles.openFile(fs) else { return nil }
        if dvd(d) {
            guard let disc = try? await DVDDisc.open(files), let t = disc.title.first(where: { $0.name == pl.name }),
                  (try? await TitleStream.dvd(files, disc, title: t)) != nil else { return nil }
            return Inner(path: "title-stream", container: .mpegPs)
        }
        guard let disc = try? await BlurayDisc.open(files),
              let p = disc.playlists.first(where: { Int($0.name.prefix { $0 != "." }) == pl.number }),
              !p.items.isEmpty else { return nil }
        if p.items.count == 1, let i = p.items.first {
            let c = try? await disc.clipInfo(i.clip)
            if let from = c?.presentationStart, let to = c?.presentationEnd, !whole(i, from: from, to: to) {
                return Inner(path: "title-stream", container: .m2ts)
            }
            return Inner(path: "content/BDMV/STREAM/\(i.clip).m2ts", container: .m2ts)
        }
        return Inner(path: "title-stream", container: .m2ts)
    }

    /// IN/OUT (45 kHz) cover the clip to within one second.
    static func whole(_ i: BlurayPlayItem, from: Int, to: Int) -> Bool {
        abs(i.inTime - from) <= 45_000 && abs(to - i.outTime) <= 45_000
    }
}
