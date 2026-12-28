/// "HD DVD" in a file name ("Miami Vice (2006) HD DVD.mkv"). Picture and audio of a file do not tell which kind of HD disc it
/// comes from, so the name is the only hint. It never counts for SD or UHD files.
enum HDDVDName {
    static func isMarked(_ path: String) -> Bool {
        let words = stem(path).lowercased().split { !($0.isLetter || $0.isNumber) }
        return words.contains("hddvd") || zip(words, words.dropFirst()).contains { $0 == "hd" && $1 == "dvd" }
    }

    /// A file in HD resolution with the mark in its name
    static func isHDDVD(path: String, width: Int?, height: Int?) -> Bool {
        guard let width, let height, FormatFeature.level(width: width, height: height) == 2 else { return false }
        return isMarked(path)
    }

    /// "Miami Vice (2006) HD DVD" -> "Miami Vice (2006)", "Miami Vice [HD-DVD]" -> "Miami Vice"; unchanged without the mark at
    /// the end or if nothing would remain.
    static func withoutMark(_ name: String) -> String {
        var rest = Substring(name)
        while let c = rest.last, " )]".contains(c) { rest.removeLast() }
        let lower = rest.lowercased()
        guard let mark = ["hd dvd", "hd-dvd", "hd_dvd", "hd.dvd", "hddvd"].first(where: lower.hasSuffix) else { return name }
        rest.removeLast(mark.count)
        if let c = rest.last, c.isLetter || c.isNumber { return name }
        while let c = rest.last, " -–_.,([".contains(c) { rest.removeLast() }
        return rest.isEmpty ? name : String(rest)
    }

    private static func stem(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let p = name.lastIndex(of: "."), p > name.startIndex else { return name }
        return String(name[..<p])
    }
}
