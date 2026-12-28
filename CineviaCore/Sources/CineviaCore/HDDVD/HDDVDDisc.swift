/// HD DVD video disc (`HVDVD_TS` with `.EVO` files): recognizes the format and tells whether the content is still
/// encrypted. Nothing is decrypted here; an encrypted image cannot be played by anyone, and saying so early allows
/// server and app to start the readable copy of the same disc instead.
public struct HDDVDDisc: Sendable {
    public static let folder = "HVDVD_TS"

    /// Streams on the disc, largest first.
    public let streams: [(name: String, size: UInt64)]
    public let encrypted: Bool

    /// `nil`: not an HD DVD.
    public static func open(_ provider: any FileProvider) async throws -> HDDVDDisc? {
        let names = ((try? await provider.list(folder)) ?? []).filter { $0.lowercased().hasSuffix(".evo") }
        guard !names.isEmpty else { return nil }
        let streams = try names.map { ($0, try provider.source(folder + "/" + $0).size) }.sorted { $0.1 > $1.1 }
        let encrypted = try await isEncrypted(provider.source(folder + "/" + streams[0].0))
        return HDDVDDisc(streams: streams.map { (name: $0.0, size: $0.1) }, encrypted: encrypted)
    }

    static let sector = 2048
    /// Bytes at the start of a pack that AACS leaves readable (pack and PES header).
    static let clearBytes = 128

    /// Two signs together: the packs carry scrambling bits, and their body holds no MPEG start codes. The bits alone are
    /// not enough, a decrypting tool may leave them set; in readable video start codes come many times per second.
    static func isEncrypted(_ s: any RangeReader) async throws -> Bool {
        let sectors = s.size / UInt64(sector)
        guard sectors > 0 else { return false }
        let window = min(sectors, 256)
        var packs = 0, scrambled = 0, startCodes = 0
        for part in 1...4 {
            let first = min(sectors - window, sectors * UInt64(part) / 5)
            let data = try await s.readInto(first * UInt64(sector)..<(first + window) * UInt64(sector))
            for p in stride(from: 0, to: data.count - sector + 1, by: sector) {
                guard data[p] == 0, data[p + 1] == 0, data[p + 2] == 1, data[p + 3] == 0xBA else { continue }
                let q = p + 14 + Int(data[p + 13] & 7)
                // video (0xE0..0xEF, extended 0xFD) and private stream 1 have a PES header with scrambling bits
                guard data[q] == 0, data[q + 1] == 0, data[q + 2] == 1,
                      data[q + 3] == 0xBD || data[q + 3] == 0xFD || data[q + 3] & 0xF0 == 0xE0 else { continue }
                packs += 1
                if data[q + 6] >> 4 & 3 != 0 { scrambled += 1 }
                var i = p + clearBytes
                while i + 2 < p + sector {
                    if data[i + 2] > 1 { i += 3; continue }
                    if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 { startCodes += 1; i += 3 } else { i += 1 }
                }
            }
        }
        // Random bytes contain a start code once in 16 MB; the windows hold 2 MB
        return packs > 0 && scrambled * 2 > packs && startCodes < 3
    }
}
