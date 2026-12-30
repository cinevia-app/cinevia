import CineviaMCP
import CineviaProtocol
import NIOConcurrencyHelpers

/// Tools for everyday questions: what was started last, the recent log, and changes the assistant prepares and the person confirms in the browser.
extension MCPTools {
    struct ContinueInput: Decodable { var limit: Int?; var language: String? }
    struct ContinueOutput: Encodable {
        struct Item: Encodable {
            var title: TitleSummary; var position: Double; var duration: Double?; var minutesLeft: Int?; var changedAt: String
            enum CodingKeys: String, CodingKey { case title, position, duration, minutesLeft = "minutes_left", changedAt = "changed_at" }
        }
        var items: [Item]
        var total: Int
    }

    /// Started and not finished, most recent first, for the active profile (like `GET /progress?watched=false`, with the titles).
    func continueWatching(_ e: ContinueInput, profile p: ProfileLine) async throws -> ContinueOutput {
        let k = catalog, language = try Self.language(e.language), limit = min(max(e.limit ?? 10, 1), 50)
        return try await inPool {
            let (l, total) = try k.progressUpdates(watched: false, profile: p.number, without: try k.lockedTitle(p), limit: limit, fromPoint: 0)
            let known = try k.summaries(l.compactMap { AccessGrant.number($0.titleId, prefix: "tit-") }, language: language)
            return ContinueOutput(items: l.compactMap { f in
                known[f.titleId].map { t in
                    .init(title: t, position: f.position, duration: f.duration,
                          minutesLeft: f.duration.map { max(0, Int((($0 - f.position) / 60).rounded(.up))) }, changedAt: f.changedAt)
                }
            }, total: total)
        }
    }

    struct LogInput: Decodable { var lines: Int?; var level: String? }
    struct LogOutput: Encodable { var lines: [String]; var since: String? }

    /// The recent log from memory, redacted like the bug report.
    func recentLog(_ e: LogInput) throws -> LogOutput {
        let levels = ["info", "notice", "warning", "error"]
        guard let from = levels.firstIndex(of: e.level ?? "info") else { throw ToolError("level: \(levels.joined(separator: ", ")).") }
        let all = Diagnosis.recentLines.withLockedValue { $0 }
        let l = all.filter { x in from == 0 || levels.dropFirst(from).contains(x.level) || x.level == "critical" }
        return LogOutput(lines: l.suffix(min(max(e.lines ?? 50, 1), 200)).map { Diagnosis.blackOut("\($0.time) \($0.level) \($0.text)") }, since: all.first?.time)
    }

    struct PrepareInput: Decodable {
        var action: String; var path: String?; var name: String?; var fsk: Int?; var device: String?; var days: Int?; var enabled: Bool?
    }
    struct PrepareOutput: Encodable { var link: String; var text: String }

    /// Checks the input and returns the link to the confirmation page. Changes nothing: the page asks the person and uses their own access.
    func prepare(_ e: PrepareInput) async throws -> PrepareOutput {
        func need(_ v: String?, _ field: String, most: Int = 64) throws -> String {
            guard let s = v?.withoutBorder(" "), !s.isEmpty, s.count <= most else { throw ToolError("\(e.action) needs \(field) (at most \(most) characters).") }
            guard !s.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) else { throw ToolError("\(field) contains invisible characters.") }
            return s
        }
        if e.action == "pair_device" {
            let link = Self.webAddress(MCPCaller.host) + "/web/#/pairing"
            return PrepareOutput(link: link, text: "The page shows the code of the device that is waiting. The user opens it in the browser that is signed in to the server, compares the device and approves, or types the code on the device: \(link)")
        }
        var q: [(String, String)] = [("action", e.action)], what: String
        switch e.action {
        case "add_source":
            let p = try need(e.path, "path", most: 1024)
            guard p.hasPrefix("/") else { throw ToolError("path: absolute path of the folder on the server, e.g. /srv/films.") }
            q.append(("path", p)); what = "add the folder \(p) as a source"
        case "create_profile":
            let n = try need(e.name, "name")
            q.append(("name", n)); what = "create the profile \(n)"
            if let f = e.fsk {
                guard [0, 6, 12, 16, 18].contains(f) else { throw ToolError("fsk: 0, 6, 12, 16 or 18, not \(f).") }
                q.append(("fsk", "\(f)")); what += " with films up to FSK \(f)"
            }
        case "rename_device", "remove_device":
            let d = try Self.find(try need(e.device, "device"), in: try await devices())
            q.append(("device_id", d.id))
            if e.action == "rename_device" { let n = try need(e.name, "name"); q.append(("name", n)); what = "rename the device \(d.name) to \(n)" } else { what = "remove the device \(d.name)" }
        case "invite":
            let n = try need(e.name, "name"), days = e.days ?? 7
            guard [1, 7, 30].contains(days) else { throw ToolError("days: 1, 7 or 30.") }
            q += [("name", n), ("days", "\(days)")]; what = "invite \(n) for \(days) day(s)"
        case "remote_access":
            guard let on = e.enabled else { throw ToolError("remote_access needs enabled (true or false).") }
            q.append(("enabled", on ? "true" : "false")); what = "switch access from the internet \(on ? "on" : "off")"
        default: throw ToolError("action: \(ToolData.preparedActions.joined(separator: ", ")).")
        }
        let link = Self.webAddress(MCPCaller.host) + "/web/#/confirm?" + q.map { "\($0)=\(Self.escaped($1))" }.joined(separator: "&")
        return PrepareOutput(link: link, text: "Prepared, not carried out: \(what). The user opens this link in the browser that is signed in to the server, reads it and confirms: \(link)")
    }

    /// The address under which the assistant reaches the server also works for the person at the same computer; otherwise a placeholder.
    static func webAddress(_ host: String?) -> String {
        guard let h = host, !h.isEmpty, h.count < 256, h.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0)) }) else { return "https://<host>.local:8443" }
        return "https://\(h)"
    }

    static func escaped(_ s: String) -> String {
        s.utf8.map { b in
            switch b {
            case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x2d, 0x2e, 0x5f, 0x7e: String(UnicodeScalar(b))
            default: "%" + (b < 16 ? "0" : "") + String(b, radix: 16, uppercase: true)
            }
        }.joined()
    }

    // MARK: Help

    /// `help`: a topic of this server version, one of the shared help, or the answer to a question.
    static func help(_ e: HelpInput) throws -> (HelpOutput, String) {
        let language = MCPLanguage.choose(e.language), k = Knowledge.shared
        func answer(_ topic: String?, _ text: String) -> (HelpOutput, String) { (HelpOutput(topic: topic, language: language, text: text), text) }
        if let name = e.topic?.withoutBorder(" "), !name.isEmpty {
            if let t = Help.topic(name) {
                // "privacy" is a section as well: name its topics too
                let more = k.entries.filter { $0.section == name }.map { "\($0.id) (\($0.text(language).title))" }
                return answer(t.name, t.text(language) + (more.isEmpty ? "" : "\n\nFurther topics (help, topic): " + more.joined(separator: ", ")))
            }
            if let x = k.entry(name) { return answer(x.id, note(k.render(x, language), language)) }
            guard k.sections.contains(where: { $0.id == name }) else {
                let near = k.search(name.map { "-_".contains($0) ? " " : String($0) }.joined(), language, limit: 5).map(\.entry.id)
                throw ToolError("There is no topic \(name)." + (near.isEmpty ? "" : " Close: \(near.joined(separator: ", ")).") + " Topics: \(Help.topics.map(\.name).joined(separator: ", ")). Or ask with question.")
            }
            let l = k.entries.filter { $0.section == name }.map { HelpOutput.Entry(topic: $0.id, title: $0.text(language).title, short: $0.text(language).questions.first ?? "") }
            return (HelpOutput(language: language, topics: l), l.map { "- \($0.topic): \($0.title)" }.joined(separator: "\n"))
        }
        if let q = e.question?.withoutBorder(" "), !q.isEmpty {
            guard q.count <= 500 else { throw ToolError("question: at most 500 characters.") }
            var hits = k.search(q, language)
            // The question may be in the other language than the answer
            let other = k.search(q, language == "de" ? "en" : "de")
            if (other.first?.coverage ?? 0) > (hits.first?.coverage ?? 0) + 0.2 { hits = other }
            guard let best = hits.first, best.coverage >= 0.25 else {
                return answer(nil, "The help has nothing on this. Say so openly instead of guessing; a person answers at support@juergenkoller.software.")
            }
            let unsure = best.coverage < 0.5
            let near = hits.prefix(3).filter { $0.score > best.score * (unsure ? 0.7 : 0.55) }
            let rest = hits.filter { h in !near.contains { $0.entry.id == h.entry.id } }.prefix(4)
            var parts = unsure ? ["Perhaps no topic answers this exactly; these come closest. If the answer is not in them, say so openly."] : []
            parts += near.map { k.render($0.entry, language) }
            if !rest.isEmpty { parts.append("Further topics (help, topic): " + rest.map { "\($0.entry.id) (\($0.entry.text(language).title))" }.joined(separator: ", ")) }
            return answer(best.entry.id, note(parts.joined(separator: "\n\n"), language))
        }
        let l = Help.topics.map { HelpOutput.Entry(topic: $0.name, title: $0.title(language), short: $0.short(language)) }
            + k.sections.filter { Help.topic($0.id) == nil }.map { s in HelpOutput.Entry(topic: s.id, title: language == "de" ? s.de : s.en, short: "\(k.entries.filter { $0.section == s.id }.count) topics") }
        return (HelpOutput(language: language, topics: l), l.map { "- \($0.topic): \($0.title), \($0.short)" }.joined(separator: "\n"))
    }

    /// The shared texts name tools of the public help that this server does not have.
    private static func note(_ text: String, _ language: String) -> String {
        guard ["send_feedback", "recommend_hardware", "setup_guide", "latest_version", "troubleshoot"].contains(where: { text.contains("`\($0)`") }) else { return text }
        return text + "\n\n(Tools named here that this server does not have, such as send_feedback, belong to the public help server cinevia-help. Updates here: check_update; problems: diagnose, create_report.)"
    }
}

extension Diagnosis {
    struct LogLine: Sendable { var time: String; var level: String; var text: String }
    /// The most recent log lines (info and above) for `read_log`: as a service the server may not read its own journal.
    static let recentLines = NIOLockedValueBox<[LogLine]>([])
    static let recentLinesSize = 500

    static func rememberLine(_ level: String, _ text: String) {
        let line = LogLine(time: TimeFormat.iso(Posix.now), level: level, text: String(text.prefix(400)))
        recentLines.withLockedValue { l in
            l.append(line)
            if l.count > recentLinesSize + 100 { l.removeFirst(l.count - recentLinesSize) }
        }
    }
}
