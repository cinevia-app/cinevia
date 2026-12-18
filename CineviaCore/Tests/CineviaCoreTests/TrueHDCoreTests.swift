import Testing
@testable import CineviaCore

/// TrueHD on Blu-ray: TrueHD and AC-3 units share a PID and differ in the
/// `stream_id_extension` (0x72, 0x76), as in the clips of Blade Runner (dat-301 on the Pi).
@Suite struct TrueHDCoreTests {
    /// A TS packet (188 bytes) with a whole PES unit, stream_id 0xFD, PTS and extension.
    static func packet(pid: Int, extensionValue: UInt8, use: [UInt8], pts: Int64) -> [UInt8] {
        var pes: [UInt8] = [0, 0, 1, 0xFD, 0, 0, 0x81, 0x81, 8]
        pes += [UInt8(0x21 | (pts >> 29) & 0x0E), UInt8(pts >> 22 & 0xFF), UInt8((pts >> 14) & 0xFE | 1), UInt8(pts >> 7 & 0xFF), UInt8((pts << 1) & 0xFE | 1)]
        pes += [0x0F, 0x81, extensionValue]
        pes += use
        let length = pes.count - 6
        pes[4] = UInt8(length >> 8); pes[5] = UInt8(length & 0xFF)
        let rest = 184 - pes.count
        var p: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xFF)]
        if rest > 0 {
            p.append(0x30)
            p.append(UInt8(rest - 1))
            if rest > 1 { p.append(0); p += [UInt8](repeating: 0xFF, count: rest - 2) }
        } else { p.append(0x10) }
        return p + pes
    }

    @Test func unitsAfterExtension() {
        // TrueHD unit (check nibble, length, time, major sync) and an AC-3 frame start (48 kHz, 192 kbit/s)
        let truehd: [UInt8] = [0x0B, 0x77, 0x12, 0x34, 0xF8, 0x72, 0x6F, 0xBA] + [UInt8](repeating: 0x55, count: 40)
        let ac3: [UInt8] = [0x0B, 0x77, 0xAB, 0xCD, 0x14, 0x40, 0x43] + [UInt8](repeating: 0, count: 40)
        let b = Self.packet(pid: 0x1100, extensionValue: 0x72, use: truehd, pts: 90000)
              + Self.packet(pid: 0x1100, extensionValue: 0x76, use: ac3, pts: 90000)
        let e = TSDemux.units(b, base: 0, packet: 188, pids: [0x1100], toEnd: true)
        #expect(e.map(\.extensionValue) == [0x72, 0x76])
        #expect(e.map(\.pts) == [90000, 90000])
        #expect(e.map(\.data) == [truehd, ac3])
        // the TrueHD unit deliberately starts with 0B 77 here: the extension decides
        #expect(e.map(TSDemux.ac3Core) == [false, true])
        // E-AC-3 on Blu-ray (dat-456): core 0x71, dependent substream 0x72
        let eac3 = Self.packet(pid: 0x1101, extensionValue: 0x71, use: ac3, pts: 90000)
              + Self.packet(pid: 0x1101, extensionValue: 0x72, use: [0x0B, 0x77, 0x40, 0x5F, 0x3F, 0x80] + [UInt8](repeating: 0, count: 40), pts: 90000)
        #expect(TSDemux.units(eac3, base: 0, packet: 188, pids: [0x1101], toEnd: true).map(TSDemux.ac3Core) == [true, false])
        // without an extension (other muxer) the header decides
        #expect(TSDemux.ac3Core(PESUnit(pid: 1, data: ac3, position: 0, random: false)))
        #expect(!TSDemux.ac3Core(PESUnit(pid: 1, data: [0x5A, 0x31, 0x00, 0x10, 0xF8, 0x72, 0x6F, 0xBA], position: 0, random: false)))
    }
}
