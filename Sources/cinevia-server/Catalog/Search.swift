/// Words and sort keys for catalog order and merging. The search itself has lived
/// in `TitleSearch` (CineviaProtocol, the same in the example server) since server session 30.
enum Search {
    static let folding: [Character: String] = [
        "ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "å": "a", // language-check: german-data
        "á": "a", "à": "a", "â": "a", "ã": "a", "é": "e", "è": "e", "ê": "e", "ë": "e",
        "í": "i", "ì": "i", "î": "i", "ï": "i", "ó": "o", "ò": "o", "ô": "o", "õ": "o",
        "ú": "u", "ù": "u", "û": "u", "ç": "c", "ñ": "n", "ý": "y", "ÿ": "y", "š": "s", "ž": "z", "č": "c",
    ]

    /// Lowercase, folded, punctuation as separator. "Amélie (2001)" -> ["amelie", "2001"].
    static func words(_ s: String) -> [String] {
        var r: [String] = [], w = ""
        for z in s.lowercased() {
            if let f = folding[z] { w += f } else if z.isLetter || z.isNumber { w.append(z) } else {
                if !w.isEmpty { r.append(w); w = "" }
            }
        }
        if !w.isEmpty { r.append(w) }
        return r
    }

    /// Leading articles that do not count when sorting and comparing with disc labels. "on" and "one" are none.
    static let articles: Set<String> = ["the", "a", "an", "der", "die", "das", "ein", "eine"]   // language-check: german-data

    /// Key for the catalog order: without a leading article.
    static func sort(_ title: String) -> String {
        var w = words(title)
        if w.count > 1, articles.contains(w[0]) || ["le", "la", "les", "el"].contains(w[0]) { w.removeFirst() }
        return w.joined(separator: " ")
    }
}
