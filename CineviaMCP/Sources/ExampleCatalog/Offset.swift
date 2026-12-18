import CineviaProtocol

/// Audio and subtitle offset per file (openapi.yaml `/files/{file_id}/offset`), shared by all
/// devices; the value that arrived last applies. Only in memory.
extension Catalog {
    /// `nil` if the file does not exist; never set: 0 and 0 without `changed_at`.
    public func offset(_ file: String) -> Offset? {
        guard files[file] != nil else { return nil }
        return offsets[file] ?? Offset(fileId: file)
    }

    /// Missing fields keep their value; reports `offset.changed`.
    public func setOffset(_ file: String, _ m: OffsetMessage, device: String?) -> Offset? {
        guard files[file] != nil else { return nil }
        let old = offsets[file]
        let v = Offset(fileId: file, audioMs: m.audioMs ?? old?.audioMs ?? 0, subtitleMs: m.subtitleMs ?? old?.subtitleMs ?? 0,
                        changedAt: now(), deviceId: device)
        offsets[file] = v
        if let d = try? JSONValue.off(v).object { report(.offsetChanged, d) }
        return v
    }
}
