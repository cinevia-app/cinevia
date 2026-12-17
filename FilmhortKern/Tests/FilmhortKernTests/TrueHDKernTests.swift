import Testing
@testable import FilmhortKern

/// TrueHD auf Blu-ray: TrueHD- und AC-3-Einheiten teilen eine PID und unterscheiden sich in der
/// `stream_id_extension` (0x72, 0x76), wie in den Clips von Blade Runner (dat-301 am Pi).
@Suite struct TrueHDKernTests {
    /// Ein TS-Paket (188 Byte) mit einer ganzen PES-Einheit, stream_id 0xFD, PTS und Erweiterung.
    static func paket(pid: Int, erweiterung: UInt8, nutz: [UInt8], pts: Int64) -> [UInt8] {
        var pes: [UInt8] = [0, 0, 1, 0xFD, 0, 0, 0x81, 0x81, 8]
        pes += [UInt8(0x21 | (pts >> 29) & 0x0E), UInt8(pts >> 22 & 0xFF), UInt8((pts >> 14) & 0xFE | 1), UInt8(pts >> 7 & 0xFF), UInt8((pts << 1) & 0xFE | 1)]
        pes += [0x0F, 0x81, erweiterung]
        pes += nutz
        let laenge = pes.count - 6
        pes[4] = UInt8(laenge >> 8); pes[5] = UInt8(laenge & 0xFF)
        let rest = 184 - pes.count
        var p: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xFF)]
        if rest > 0 {
            p.append(0x30)
            p.append(UInt8(rest - 1))
            if rest > 1 { p.append(0); p += [UInt8](repeating: 0xFF, count: rest - 2) }
        } else { p.append(0x10) }
        return p + pes
    }

    @Test func einheitenNachErweiterung() {
        // TrueHD-Einheit (Pruefnibble, Laenge, Zeit, Major Sync) und ein AC-3-Rahmenanfang (48 kHz, 192 kbit/s)
        let truehd: [UInt8] = [0x0B, 0x77, 0x12, 0x34, 0xF8, 0x72, 0x6F, 0xBA] + [UInt8](repeating: 0x55, count: 40)
        let ac3: [UInt8] = [0x0B, 0x77, 0xAB, 0xCD, 0x14, 0x40, 0x43] + [UInt8](repeating: 0, count: 40)
        let b = Self.paket(pid: 0x1100, erweiterung: 0x72, nutz: truehd, pts: 90000)
              + Self.paket(pid: 0x1100, erweiterung: 0x76, nutz: ac3, pts: 90000)
        let e = TSDemux.einheiten(b, basis: 0, paket: 188, pids: [0x1100], bisEnde: true)
        #expect(e.map(\.erweiterung) == [0x72, 0x76])
        #expect(e.map(\.pts) == [90000, 90000])
        #expect(e.map(\.daten) == [truehd, ac3])
        // die TrueHD-Einheit beginnt hier absichtlich mit 0B 77: die Erweiterung entscheidet
        #expect(e.map(TSDemux.ac3Kern) == [false, true])
        // E-AC-3 auf Blu-ray (dat-456): Kern 0x71, abhaengiger Teilstrom 0x72
        let eac3 = Self.paket(pid: 0x1101, erweiterung: 0x71, nutz: ac3, pts: 90000)
              + Self.paket(pid: 0x1101, erweiterung: 0x72, nutz: [0x0B, 0x77, 0x40, 0x5F, 0x3F, 0x80] + [UInt8](repeating: 0, count: 40), pts: 90000)
        #expect(TSDemux.einheiten(eac3, basis: 0, paket: 188, pids: [0x1101], bisEnde: true).map(TSDemux.ac3Kern) == [true, false])
        // ohne Erweiterung (anderer Muxer) entscheidet der Kopf
        #expect(TSDemux.ac3Kern(PESEinheit(pid: 1, daten: ac3, position: 0, zufall: false)))
        #expect(!TSDemux.ac3Kern(PESEinheit(pid: 1, daten: [0x5A, 0x31, 0x00, 0x10, 0xF8, 0x72, 0x6F, 0xBA], position: 0, zufall: false)))
    }
}
