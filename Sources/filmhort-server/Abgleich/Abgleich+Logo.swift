import Foundation

/// Bildart `logo` (Server-Sitzung 73, Auftrag 67 Punkt 2): der Titel-Schriftzug von TMDB (`/movie/{id}/images`,
/// `/tv/{id}/images`), nur mit Schluessel. Sprache `de`, dann `en`, dann ohne Sprache; darin die beste Bewertung, dann
/// die groesste Breite. TMDB fuehrt Logos als PNG oder SVG (beide freigestellt); ein SVG holt der Server in der
/// PNG-Stufe `w500` (TMDB rechnet sie selbst), so liefert er immer PNG.
extension Abgleich {
    struct TMDBBilder: Decodable {
        struct Bild: Decodable {
            var file_path: String
            var iso_639_1: String?
            var vote_average: Double?
            var width: Int?
        }
        var logos: [Bild]?
    }

    /// Adresse des Logos und seine Sprache; nil ohne Schluessel oder ohne Logo.
    func tmdbLogo(_ id: Int, serie: Bool) async throws -> (adresse: String, sprache: String?)? {
        guard tmdbSchluessel != nil else { return nil }
        guard let text = try await tmdb(serie ? "/tv/\(id)/images" : "/movie/\(id)/images", [("include_image_language", "de,en,null")]) else { return nil }
        return Self.logoWahl(try JSONDecoder().decode(TMDBBilder.self, from: Data(text.utf8)))
    }

    static func logoWahl(_ b: TMDBBilder) -> (adresse: String, sprache: String?)? {
        let logos = (b.logos ?? []).filter { $0.file_path.hasPrefix("/") && ($0.file_path.hasSuffix(".png") || $0.file_path.hasSuffix(".svg")) }
        for sprache in ["de", "en", nil] as [String?] {
            let passend = logos.filter { ($0.iso_639_1?.isEmpty == false ? $0.iso_639_1 : nil) == sprache }
            guard let l = passend.max(by: { ($0.vote_average ?? 0, $0.width ?? 0) < ($1.vote_average ?? 0, $1.width ?? 0) }) else { continue }
            let png = l.file_path.hasSuffix(".svg") ? String(l.file_path.dropLast(4)) + ".png" : l.file_path
            return ("https://image.tmdb.org/t/p/w500" + png, sprache)
        }
        return nil
    }
}
