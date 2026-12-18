/// Configuration boxes for Dolby audio in MP4 (ETSI TS 102 366 Annex F) and an
/// AudioSpecificConfig for AAC without CodecPrivate.
enum AC3 {
    struct Bits {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8], fromPoint byte: Int = 0) { self.b = b; i = byte * 8 }
        mutating func readInto(_ n: Int) -> UInt32? {
            var v: UInt32 = 0
            for _ in 0..<n {
                guard i / 8 < b.count else { return nil }
                v = v << 1 | UInt32(b[i / 8] >> (7 - UInt8(i % 8)) & 1)
                i += 1
            }
            return v
        }
    }

    struct Writer {
        var b: [UInt8] = []
        var n = 0
        mutating func writeFile(_ v: UInt32, _ bits: Int) {
            for k in stride(from: bits - 1, through: 0, by: -1) {
                if n % 8 == 0 { b.append(0) }
                if v >> UInt32(k) & 1 != 0 { b[b.count - 1] |= 0x80 >> UInt8(n % 8) }
                n += 1
            }
        }
    }

    /// `dac3` from the first AC-3 frame: fscod, bsid, bsmod, acmod, lfeon, bit_rate_code.
    static func dac3(_ r: [UInt8]) -> [UInt8]? {
        guard r.count >= 8, r[0] == 0x0B, r[1] == 0x77 else { return nil }
        var x = Bits(r, fromPoint: 4)
        guard let fscod = x.readInto(2), let frmsizecod = x.readInto(6), let bsid = x.readInto(5), let bsmod = x.readInto(3),
              let acmod = x.readInto(3), fscod != 3, bsid <= 10 else { return nil }
        if acmod & 1 != 0 && acmod != 1 { _ = x.readInto(2) }   // cmixlev
        if acmod & 4 != 0 { _ = x.readInto(2) }                 // surmixlev
        if acmod == 2 { _ = x.readInto(2) }                     // dsurmod
        guard let lfeon = x.readInto(1) else { return nil }
        var s = Writer()
        s.writeFile(fscod, 2); s.writeFile(bsid, 5); s.writeFile(bsmod, 3); s.writeFile(acmod, 3); s.writeFile(lfeon, 1)
        s.writeFile(frmsizecod >> 1, 5); s.writeFile(0, 5)
        return s.b
    }

    /// `dec3` from the first E-AC-3 frame (independent substream 0) and the number of blocks
    /// (1, 2, 3 or 6 of 256 samples each). `data_rate` counts all substreams of the sample.
    static func dec3(_ r: [UInt8]) -> ([UInt8], Int)? {
        guard r.count >= 6, r[0] == 0x0B, r[1] == 0x77 else { return nil }
        var x = Bits(r, fromPoint: 2)
        guard let strmtyp = x.readInto(2), strmtyp != 1, x.readInto(3) != nil, let frmsiz = x.readInto(11), let fscod = x.readInto(2) else { return nil }
        var blocks = 6, rate = 48000
        if fscod == 3 {
            guard let fscod2 = x.readInto(2), fscod2 < 3 else { return nil }
            rate = [24000, 22050, 16000][Int(fscod2)]
        } else {
            guard let nb = x.readInto(2) else { return nil }
            blocks = [1, 2, 3, 6][Int(nb)]
            rate = [48000, 44100, 32000][Int(fscod)]
        }
        guard let acmod = x.readInto(3), let lfeon = x.readInto(1), let bsid = x.readInto(5), bsid > 10, bsid <= 16 else { return nil }
        // all frames of the sample (independent and dependent) for the data rate
        var bytes = 0, i = 0
        while i + 5 <= r.count, r[i] == 0x0B, r[i + 1] == 0x77 {
            let g = (Int(r[i + 2] & 0x07) << 8 | Int(r[i + 3])) + 1
            bytes += g * 2
            i += g * 2
        }
        if bytes == 0 { bytes = (Int(frmsiz) + 1) * 2 }
        let kbps = UInt32(bytes * 8 * rate / (blocks * 256) / 1000)
        var s = Writer()
        s.writeFile(min(kbps, 8191), 13); s.writeFile(0, 3)                              // data_rate, num_ind_sub - 1
        s.writeFile(fscod == 3 ? 3 : fscod, 2); s.writeFile(bsid, 5); s.writeFile(0, 1); s.writeFile(0, 1)
        s.writeFile(0, 3); s.writeFile(acmod, 3); s.writeFile(lfeon, 1); s.writeFile(0, 3)   // bsmod unknown (0)
        s.writeFile(0, 4); s.writeFile(0, 1)                                              // num_dep_sub, reserved
        return (s.b, blocks)
    }

    /// AAC-LC without CodecPrivate: object type 2, sample rate, channel configuration.
    static func asc(sampleRate: Int, channels: Int) -> [UInt8] {
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let index = UInt32(rates.firstIndex(of: sampleRate) ?? 3)
        var s = Writer()
        s.writeFile(2, 5); s.writeFile(index, 4); s.writeFile(UInt32(min(max(channels, 1), 7)), 4); s.writeFile(0, 3)
        return s.b
    }
}
