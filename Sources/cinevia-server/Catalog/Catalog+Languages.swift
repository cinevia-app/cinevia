import CineviaProtocol

/// Track language codes in ISO 639-2/B (openapi.yaml, conventions "Language codes"; protocol/reconciliation.md
/// Q1). MKV carries the B or T form or BCP 47, MP4 the T form, Blu-ray and DVD depending on the authoring; the
/// catalog uniformly stores the B form (`ger`, `fre`, `dut`). HLS still takes BCP 47 for `LANGUAGE`
/// from the track itself.
extension Tech {
    func languagesInBForm() -> Tech {
        var t = self
        for i in t.audio.indices { t.audio[i].language = t.audio[i].language.flatMap(LanguageCode.normalize) }
        for i in t.subtitles.indices { t.subtitles[i].language = t.subtitles[i].language.flatMap(LanguageCode.normalize) }
        return t
    }
}

extension Catalog {
    static let languageCodeStatus = "639-2/B"

    /// Rewrite existing tech data once (without lock, from `init`).
    func languageCodesRewrite() throws {
        guard try db.texts("SELECT value FROM meta WHERE key = ?", "language_codes").first != Self.languageCodeStatus else { return }
        let s = try db.instruction("SELECT id, tech FROM variant")
        var new: [(Int64, String)] = []
        while try s.line() {
            guard let t = try? Self.fromJSON(Tech.self, s.text(1)) else { continue }
            let b = t.languagesInBForm()
            if b != t { new.append((s.number(0), try Self.json(b))) }
        }
        try db.transaction {
            for (id, text) in new {
                let u = try db.instruction("UPDATE variant SET tech = ? WHERE id = ?")
                u.bindTo(1, text); u.bindTo(2, id)
                try u.done()
            }
            let m = try db.instruction("INSERT OR REPLACE INTO meta VALUES ('language_codes', ?)")
            m.bindTo(1, Self.languageCodeStatus)
            try m.done()
        }
        if !new.isEmpty { logger.info("Language codes: rewrote \(new.count) variants to ISO 639-2/B") }
    }
}
