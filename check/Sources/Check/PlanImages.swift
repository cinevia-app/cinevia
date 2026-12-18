import CineviaProtocol
import Foundation

/// S51: images (`images.poster`, `images.backdrop` of the detail view, `poster` and `backdrop` of the
/// series) return `200` with an image whose bytes match the Content-Type (JPEG, PNG, WebP according to
/// `ImageDimensions` from CineviaProtocol); a backdrop is landscape (at least 4:3). Also: an image that
/// the detail view does not list, and an unknown image kind, return `404`.
extension Check {
    /// At most this many detail views and images per run.
    static let imagesDetails = 40, imagesAtMost = 16

    func s51() async throws {
        let t = try token()
        var images: [(location: String, kind: String, url: String)] = []
        var withoutBackground: String?, firstTitle: String?
        for short in try await allTitle().prefix(Self.imagesDetails) {
            let a = try await client.request("GET", "/titles/\(short.id)", token: t)
            guard a.status == 200, let title = try? WireProtocol.decoder.decode(Title.self, from: a.data) else { continue }
            if firstTitle == nil { firstTitle = title.id }
            if let p = title.images?.poster { images.append((title.id, "poster", p)) }
            if let h = title.images?.backdrop { images.append((title.id, "backdrop", h)) } else if withoutBackground == nil { withoutBackground = title.id }
        }
        let s = try await client.request("GET", "/series?limit=500", token: t)
        if s.status == 200, let l = try? WireProtocol.decoder.decode(SeriesList.self, from: s.data) {
            for series in l.items {
                if let p = series.poster { images.append((series.id, "poster", p)) }
                if let h = series.backdrop { images.append((series.id, "backdrop", h)) }
            }
        }
        guard !images.isEmpty else { throw Skip(reason: "no images in the first \(Self.imagesDetails) titles and the series") }
        // Backdrops first (rarer), then posters; each kind from titles and series
        let selection = (images.filter { $0.kind == "backdrop" }.prefix(Self.imagesAtMost / 2)
            + images.filter { $0.kind == "poster" }.prefix(Self.imagesAtMost / 2))
        var watched: [String: Int] = [:]
        var landscapePoster: [String] = []
        for b in selection {
            let location = "\(b.location) \(b.kind)"
            let a = try await client.request("GET", underBase(b.url), token: t)
            guard check(a.status == 200, "\(location): GET \(b.url) status \(a.status) instead of 200") else { continue }
            let type = a.contentType
            let bytes = [UInt8](a.data)
            guard check(type.hasPrefix("image/"), "\(location): Content-Type \(type) instead of image/*") else { continue }
            guard let detected = ImageDimensions.type(bytes) else {
                check(false, "\(location): \(bytes.count) bytes are neither JPEG nor PNG nor WebP (Content-Type \(type))"); continue
            }
            check(detected == type, "\(location): Content-Type \(type), the bytes are \(detected)")
            watched[detected, default: 0] += 1
            guard let m = ImageDimensions.dimensions(bytes), m.width > 0, m.height > 0 else {
                check(false, "\(location): width and height not readable"); continue
            }
            if b.kind == "backdrop" {
                check(ImageDimensions.landscape(bytes), "\(location): \(m.width) x \(m.height) is not landscape (at least 4:3)")
            } else if m.width > m.height {
                landscapePoster.append("\(b.location) \(m.width) x \(m.height)")
            }
        }
        if let id = withoutBackground {
            problem(try await client.request("GET", "/titles/\(id)/images/backdrop", token: t), 404, "not_found", "\(id): backdrop that the detail view does not list")
        }
        if let id = firstTitle {
            problem(try await client.request("GET", "/titles/\(id)/images/check-unknown", token: t), 404, "not_found", "unknown image kind")
        }
        if !landscapePoster.isEmpty {
            k.hints.append("S51: \(landscapePoster.count) posters in landscape (\(landscapePoster.prefix(3).joined(separator: ", "))\(landscapePoster.count > 3 ? ", ..." : "")); clients that crop to portrait lose a lot")
        }
        k.hints.append("S51: \(selection.count) of \(images.count) images loaded (\(watched.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))")
    }
}
