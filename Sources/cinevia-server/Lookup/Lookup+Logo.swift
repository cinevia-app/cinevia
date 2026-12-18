import Foundation

/// Image kind `logo` (server session 73, task 67 item 2): the title logotype from TMDB (`/movie/{id}/images`,
/// `/tv/{id}/images`), only with a key. Language `de`, then `en`, then no language; within that the best rating, then
/// the largest width. TMDB lists logos as PNG or SVG (both with transparent background); for an SVG the server fetches the
/// PNG size `w500` (TMDB renders it itself), so it always delivers PNG.
extension Lookup {
    struct TMDBImages: Decodable {
        struct Frame: Decodable {
            var file_path: String
            var iso_639_1: String?
            var vote_average: Double?
            var width: Int?
        }
        var logos: [Frame]?
    }

    /// Address of the logo and its language; nil without a key or without a logo.
    func tmdbLogo(_ id: Int, series: Bool) async throws -> (address: String, language: String?)? {
        guard tmdbKey != nil else { return nil }
        guard let text = try await tmdb(series ? "/tv/\(id)/images" : "/movie/\(id)/images", [("include_image_language", "de,en,null")]) else { return nil }
        return Self.logoChoice(try JSONDecoder().decode(TMDBImages.self, from: Data(text.utf8)))
    }

    static func logoChoice(_ b: TMDBImages) -> (address: String, language: String?)? {
        let logos = (b.logos ?? []).filter { $0.file_path.hasPrefix("/") && ($0.file_path.hasSuffix(".png") || $0.file_path.hasSuffix(".svg")) }
        for language in ["de", "en", nil] as [String?] {
            let matching = logos.filter { ($0.iso_639_1?.isEmpty == false ? $0.iso_639_1 : nil) == language }
            guard let l = matching.max(by: { ($0.vote_average ?? 0, $0.width ?? 0) < ($1.vote_average ?? 0, $1.width ?? 0) }) else { continue }
            let png = l.file_path.hasSuffix(".svg") ? String(l.file_path.dropLast(4)) + ".png" : l.file_path
            return ("https://image.tmdb.org/t/p/w500" + png, language)
        }
        return nil
    }
}
