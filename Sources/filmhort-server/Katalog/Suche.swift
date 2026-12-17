/// Woerter und Sortierschluessel fuer Katalogreihenfolge und Zusammenfuehren. Die Suche selbst steht
/// seit Server-Sitzung 30 in `Titelsuche` (FilmhortProtokoll, gleich im Beispielserver).
enum Suche {
    static let faltung: [Character: String] = [
        "ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss", "æ": "ae", "œ": "oe", "ø": "o", "å": "a",
        "á": "a", "à": "a", "â": "a", "ã": "a", "é": "e", "è": "e", "ê": "e", "ë": "e",
        "í": "i", "ì": "i", "î": "i", "ï": "i", "ó": "o", "ò": "o", "ô": "o", "õ": "o",
        "ú": "u", "ù": "u", "û": "u", "ç": "c", "ñ": "n", "ý": "y", "ÿ": "y", "š": "s", "ž": "z", "č": "c",
    ]

    /// Kleinbuchstaben, gefaltet, Satzzeichen als Trenner. "Amélie (2001)" -> ["amelie", "2001"].
    static func woerter(_ s: String) -> [String] {
        var r: [String] = [], w = ""
        for z in s.lowercased() {
            if let f = faltung[z] { w += f } else if z.isLetter || z.isNumber { w.append(z) } else {
                if !w.isEmpty { r.append(w); w = "" }
            }
        }
        if !w.isEmpty { r.append(w) }
        return r
    }

    /// Schluessel fuer die Katalogreihenfolge: ohne fuehrenden Artikel.
    static func sortierung(_ titel: String) -> String {
        var w = woerter(titel)
        if w.count > 1, ["the", "der", "die", "das", "a", "an", "le", "la", "les", "el"].contains(w[0]) { w.removeFirst() }
        return w.joined(separator: " ")
    }
}
