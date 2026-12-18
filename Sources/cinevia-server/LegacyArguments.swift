/// Rewrites a command line from old subcommand and option names to current ones (used by `LegacyV1`).
/// Subcommands are matched as a leading path of words; options only as `--name` or `--name=value`.
/// Values are never touched.
enum LegacyArguments {
    static func translate(_ a: [String], commands: [[String]: [String]], options: [String: String]) -> [String] {
        var r = a
        // Leading words up to the first option: the longest known old path is replaced.
        let words = Array(r.prefix { !$0.hasPrefix("-") })
        for n in stride(from: words.count, through: 1, by: -1) {
            if let new = commands[Array(words.prefix(n))] {
                r.replaceSubrange(0..<n, with: new)
                break
            }
        }
        return r.map { s in
            guard s.hasPrefix("--") else { return s }
            let body = s.dropFirst(2)
            let name = body.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            guard let new = options[name] else { return s }
            return "--" + new + body.dropFirst(name.count)
        }
    }
}

