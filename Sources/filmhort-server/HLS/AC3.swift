/// Konfigurations-Boxen fuer Dolby-Ton in MP4 (ETSI TS 102 366 Anhang F) und eine
/// AudioSpecificConfig fuer AAC ohne CodecPrivate.
enum AC3 {
    struct Bits {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8], ab byte: Int = 0) { self.b = b; i = byte * 8 }
        mutating func lies(_ n: Int) -> UInt32? {
            var v: UInt32 = 0
            for _ in 0..<n {
                guard i / 8 < b.count else { return nil }
                v = v << 1 | UInt32(b[i / 8] >> (7 - UInt8(i % 8)) & 1)
                i += 1
            }
            return v
        }
    }

    struct Schreiber {
        var b: [UInt8] = []
        var n = 0
        mutating func schreib(_ v: UInt32, _ bits: Int) {
            for k in stride(from: bits - 1, through: 0, by: -1) {
                if n % 8 == 0 { b.append(0) }
                if v >> UInt32(k) & 1 != 0 { b[b.count - 1] |= 0x80 >> UInt8(n % 8) }
                n += 1
            }
        }
    }

    /// `dac3` aus dem ersten AC-3-Rahmen: fscod, bsid, bsmod, acmod, lfeon, bit_rate_code.
    static func dac3(_ r: [UInt8]) -> [UInt8]? {
        guard r.count >= 8, r[0] == 0x0B, r[1] == 0x77 else { return nil }
        var x = Bits(r, ab: 4)
        guard let fscod = x.lies(2), let frmsizecod = x.lies(6), let bsid = x.lies(5), let bsmod = x.lies(3),
              let acmod = x.lies(3), fscod != 3, bsid <= 10 else { return nil }
        if acmod & 1 != 0 && acmod != 1 { _ = x.lies(2) }   // cmixlev
        if acmod & 4 != 0 { _ = x.lies(2) }                 // surmixlev
        if acmod == 2 { _ = x.lies(2) }                     // dsurmod
        guard let lfeon = x.lies(1) else { return nil }
        var s = Schreiber()
        s.schreib(fscod, 2); s.schreib(bsid, 5); s.schreib(bsmod, 3); s.schreib(acmod, 3); s.schreib(lfeon, 1)
        s.schreib(frmsizecod >> 1, 5); s.schreib(0, 5)
        return s.b
    }

    /// `dec3` aus dem ersten E-AC-3-Rahmen (unabhaengiger Teilstrom 0) und die Zahl der Bloecke
    /// (1, 2, 3 oder 6 zu je 256 Proben). `data_rate` zaehlt alle Teilstroeme der Probe.
    static func dec3(_ r: [UInt8]) -> ([UInt8], Int)? {
        guard r.count >= 6, r[0] == 0x0B, r[1] == 0x77 else { return nil }
        var x = Bits(r, ab: 2)
        guard let strmtyp = x.lies(2), strmtyp != 1, x.lies(3) != nil, let frmsiz = x.lies(11), let fscod = x.lies(2) else { return nil }
        var bloecke = 6, rate = 48000
        if fscod == 3 {
            guard let fscod2 = x.lies(2), fscod2 < 3 else { return nil }
            rate = [24000, 22050, 16000][Int(fscod2)]
        } else {
            guard let nb = x.lies(2) else { return nil }
            bloecke = [1, 2, 3, 6][Int(nb)]
            rate = [48000, 44100, 32000][Int(fscod)]
        }
        guard let acmod = x.lies(3), let lfeon = x.lies(1), let bsid = x.lies(5), bsid > 10, bsid <= 16 else { return nil }
        // alle Rahmen der Probe (unabhaengig und abhaengig) fuer die Datenrate
        var bytes = 0, i = 0
        while i + 5 <= r.count, r[i] == 0x0B, r[i + 1] == 0x77 {
            let g = (Int(r[i + 2] & 0x07) << 8 | Int(r[i + 3])) + 1
            bytes += g * 2
            i += g * 2
        }
        if bytes == 0 { bytes = (Int(frmsiz) + 1) * 2 }
        let kbps = UInt32(bytes * 8 * rate / (bloecke * 256) / 1000)
        var s = Schreiber()
        s.schreib(min(kbps, 8191), 13); s.schreib(0, 3)                              // data_rate, num_ind_sub - 1
        s.schreib(fscod == 3 ? 3 : fscod, 2); s.schreib(bsid, 5); s.schreib(0, 1); s.schreib(0, 1)
        s.schreib(0, 3); s.schreib(acmod, 3); s.schreib(lfeon, 1); s.schreib(0, 3)   // bsmod unbekannt (0)
        s.schreib(0, 4); s.schreib(0, 1)                                              // num_dep_sub, reserviert
        return (s.b, bloecke)
    }

    /// AAC-LC ohne CodecPrivate: Objekttyp 2, Abtastrate, Kanalkonfiguration.
    static func asc(abtastrate: Int, kanaele: Int) -> [UInt8] {
        let raten = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let index = UInt32(raten.firstIndex(of: abtastrate) ?? 3)
        var s = Schreiber()
        s.schreib(2, 5); s.schreib(index, 4); s.schreib(UInt32(min(max(kanaele, 1), 7)), 4); s.schreib(0, 3)
        return s.b
    }
}
