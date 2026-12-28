import Testing
@testable import CineviaCore

@Suite("HD DVD")
struct HDDVDTests {
    /// Packs of 2048 bytes with one video PES packet; body random or with a start code every tenth pack.
    static func evo(packs: Int, scrambled: Bool, readable: Bool) -> [UInt8] {
        var g = SystemRandomNumberGenerator(), r: [UInt8] = []
        for n in 0..<packs {
            var p: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xC3, 0xF8]
            p += [0, 0, 1, 0xFD, 0x07, 0xEC, scrambled ? 0x91 : 0x81, 0, 0]
            while p.count < 2048 { p.append(readable ? 0x55 : UInt8.random(in: 2...255, using: &g)) }
            if readable, n % 10 == 0 { p.replaceSubrange(900..<904, with: [0, 0, 1, 0x0D]) }
            r += p
        }
        return r
    }

    func open(_ main: [UInt8]) async throws -> HDDVDDisc? {
        try await HDDVDDisc.open(MemoryFileProvider(files: [
            "HVDVD_TS/MENU.EVO": Self.evo(packs: 4, scrambled: false, readable: true),
            "HVDVD_TS/FEATURE_1.EVO": main, "HVDVD_TS/FEATURE_1.MAP": [1], "AACS/MKBROM.AACS": [1]]))
    }

    @Test func encrypted() async throws {
        let d = try #require(try await open(Self.evo(packs: 2000, scrambled: true, readable: false)))
        #expect(d.encrypted && d.streams.map(\.name) == ["FEATURE_1.EVO", "MENU.EVO"])
    }

    @Test func readable() async throws {
        #expect(try await open(Self.evo(packs: 2000, scrambled: false, readable: true))?.encrypted == false)
        // decrypted, but the tool left the scrambling bits
        #expect(try await open(Self.evo(packs: 2000, scrambled: true, readable: true))?.encrypted == false)
    }

    @Test func otherDiscs() async throws {
        #expect(try await HDDVDDisc.open(MemoryFileProvider(files: ["BDMV/index.bdmv": [1]])) == nil)
        #expect(try await HDDVDDisc.open(MemoryFileProvider(files: ["VIDEO_TS/VIDEO_TS.IFO": [1]])) == nil)
    }
}
