import CineviaProtocol

/// Audio and subtitle offset per profile and variant (`/files/{id}/offset`), like the playback progress. The value that arrived last wins; `changed` is the server's clock time.
extension Catalog {
    private static func offset(_ variant: Int64, _ s: Instruction, profile: Int64) -> Offset {
        Offset(fileId: fileId(variant), audioMs: Int(s.number(0)), subtitleMs: Int(s.number(1)),
                changedAt: TimeFormat.iso(s.number(2)), deviceId: s.numberOrNil(3).map { "ger-\($0)" }, profileId: "pro-\(profile)")
    }

    private func variantPresent(_ variant: Int64) throws -> Bool {
        let s = try db.instruction("SELECT 1 FROM variant WHERE id = ?")
        s.bindTo(1, variant)
        return try s.line()
    }

    private func offsetRaw(_ variant: Int64, profile: Int64) throws -> Offset? {
        let s = try db.instruction("SELECT audio_ms, subtitle_ms, changed, device FROM offset WHERE variant = ? AND profile = ?")
        s.bindTo(1, variant); s.bindTo(2, profile)
        return try s.line() ? Self.offset(variant, s, profile: profile) : nil
    }

    /// `nil` if the variant does not exist; never set: both 0 without `changed_at`.
    func offset(variant: Int64, profile: Int64) throws -> Offset? {
        try db.withLock {
            guard try variantPresent(variant) else { return nil }
            return try offsetRaw(variant, profile: profile) ?? Offset(fileId: Self.fileId(variant), profileId: "pro-\(profile)")
        }
    }

    /// Missing fields keep the stored value. `nil` if the variant does not exist.
    func offsetSet(variant: Int64, profile: Int64, _ m: OffsetMessage, now: Int64, device: Int64?) throws -> Offset? {
        let v: Offset? = try db.withLock {
            try db.transaction {
                guard try variantPresent(variant) else { return nil }
                let old = try offsetRaw(variant, profile: profile)
                let audio = m.audioMs ?? old?.audioMs ?? 0, subtitles = m.subtitleMs ?? old?.subtitleMs ?? 0
                let s = try db.instruction("INSERT OR REPLACE INTO offset (profile, variant, audio_ms, subtitle_ms, changed, device) VALUES (?, ?, ?, ?, ?, ?)")
                s.bindTo(1, profile); s.bindTo(2, variant); s.bindTo(3, Int64(audio)); s.bindTo(4, Int64(subtitles)); s.bindTo(5, now); s.bindTo(6, device)
                try s.done()
                return Offset(fileId: Self.fileId(variant), audioMs: audio, subtitleMs: subtitles,
                               changedAt: TimeFormat.iso(now), deviceId: device.map { "ger-\($0)" }, profileId: "pro-\(profile)")
            }
        }
        if let v, let data = try? JSONValue.off(v).object { events?.sendMessage(.offsetChanged, data) }
        return v
    }
}
