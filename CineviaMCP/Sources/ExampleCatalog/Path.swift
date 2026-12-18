/// Path parts without NSString: on Linux the module only imports FoundationEssentials, which lacks
/// `NSString.deletingLastPathComponent` and its relatives.
enum Path {
    /// Folder of a path (like `deletingLastPathComponent`): "/a/b" -> "/a", "/a" -> "/", "a" -> "".
    static func folder(_ p: String) -> String {
        var s = Substring(p)
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        guard let i = s.lastIndex(of: "/") else { return "" }
        return i == s.startIndex ? "/" : String(s[..<i])
    }

    /// `a` and `b` with exactly one slash in between.
    static func extra(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        return a.hasSuffix("/") ? a + b : a + "/" + b
    }

    /// Extension of the last part without the dot ("" for none or for ".hidden").
    static func suffix(_ p: String) -> String {
        guard let name = p.split(separator: "/").last, let i = name.lastIndex(of: "."), i != name.startIndex else { return "" }
        return String(name[name.index(after: i)...])
    }
}
