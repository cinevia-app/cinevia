/// Pfadteile ohne NSString: unter Linux bindet das Modul nur FoundationEssentials ein, dort gibt es
/// `NSString.deletingLastPathComponent` und Verwandte nicht.
enum Pfad {
    /// Ordner eines Pfads (wie `deletingLastPathComponent`): "/a/b" -> "/a", "/a" -> "/", "a" -> "".
    static func ordner(_ p: String) -> String {
        var s = Substring(p)
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        guard let i = s.lastIndex(of: "/") else { return "" }
        return i == s.startIndex ? "/" : String(s[..<i])
    }

    /// `a` und `b` mit genau einem Schraegstrich dazwischen.
    static func dazu(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        return a.hasSuffix("/") ? a + b : a + "/" + b
    }

    /// Endung des letzten Teils ohne Punkt ("" bei keiner oder bei ".versteckt").
    static func endung(_ p: String) -> String {
        guard let name = p.split(separator: "/").last, let i = name.lastIndex(of: "."), i != name.startIndex else { return "" }
        return String(name[name.index(after: i)...])
    }
}
