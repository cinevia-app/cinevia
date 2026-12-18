import Foundation

/// Reads the frame headers of AC-3 and E-AC-3 and builds the MP4 configuration boxes `dac3` and `dec3` from them
/// (ETSI TS 102 366 Annex F), and for AAC the ES_Descriptor of the `esds` box (ISO 14496-1) from the
/// AudioSpecificConfig. AVAssetWriter writes the format description's "magic cookie" unchanged into
/// these boxes; without them the sample entry lacks its mandatory configuration.
enum AudioHeader {
    struct BitReader {
        let d: Data; var pos = 0
        init(_ d: Data) { self.d = d }
        mutating func readInto(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n {
                let byte = pos >> 3
                let bit = byte < d.count ? (Int(d[d.startIndex + byte]) >> (7 - (pos & 7))) & 1 : 0
                v = v << 1 | bit; pos += 1
            }
            return v
        }
    }
    struct BitWriter {
        var d = Data(); var battery = 0; var bits = 0
        mutating func writeFile(_ v: Int, _ n: Int) {
            for i in stride(from: n - 1, through: 0, by: -1) {
                battery = battery << 1 | ((v >> i) & 1); bits += 1
                if bits == 8 { d.append(UInt8(battery)); battery = 0; bits = 0 }
            }
        }
        mutating func done() -> Data { if bits > 0 { writeFile(0, 8 - bits) }; return d }
    }

    /// dac3 from the first AC-3 frame (sync 0B77, CRC, then fscod/frmsizecod/bsid/bsmod/acmod/.../lfeon)
    static func dac3(_ frame: Data) -> Data? {
        guard frame.count >= 7, frame[frame.startIndex] == 0x0B, frame[frame.startIndex + 1] == 0x77 else { return nil }
        var b = BitReader(frame); b.pos = 32
        let fscod = b.readInto(2), frmsizecod = b.readInto(6), bsid = b.readInto(5), bsmod = b.readInto(3), acmod = b.readInto(3)
        if acmod & 1 != 0 && acmod != 1 { _ = b.readInto(2) }
        if acmod & 4 != 0 { _ = b.readInto(2) }
        if acmod == 2 { _ = b.readInto(2) }
        let lfeon = b.readInto(1)
        var s = BitWriter()
        s.writeFile(fscod, 2); s.writeFile(bsid, 5); s.writeFile(bsmod, 3); s.writeFile(acmod, 3); s.writeFile(lfeon, 1)
        s.writeFile(frmsizecod >> 1, 5); s.writeFile(0, 5)
        return s.done()
    }

    /// dec3 from the first E-AC-3 frame; only independent substream 0, dependent substreams (7.1) are not described.
    static func dec3(_ frame: Data) -> Data? {
        guard frame.count >= 6, frame[frame.startIndex] == 0x0B, frame[frame.startIndex + 1] == 0x77 else { return nil }
        var b = BitReader(frame); b.pos = 16
        _ = b.readInto(2) // strmtyp
        _ = b.readInto(3) // substreamid
        let frmsiz = b.readInto(11)
        let fscod = b.readInto(2)
        var blocks = 6
        var fs = 48000.0
        if fscod == 3 {
            let fscod2 = b.readInto(2); fs = [24000.0, 22050, 16000, 0][fscod2]
        } else {
            let numblkscod = b.readInto(2); blocks = [1, 2, 3, 6][numblkscod]; fs = [48000.0, 44100, 32000, 0][fscod]
        }
        let acmod = b.readInto(3), lfeon = b.readInto(1), bsid = b.readInto(5)
        guard fs > 0 else { return nil }
        let dataRate = Int((Double((frmsiz + 1) * 2 * 8) * fs / Double(blocks * 256) / 1000).rounded())
        var s = BitWriter()
        s.writeFile(dataRate, 13); s.writeFile(0, 3)                 // num_ind_sub = 0 (one independent substream)
        s.writeFile(fscod, 2); s.writeFile(bsid, 5); s.writeFile(0, 1); s.writeFile(0, 1); s.writeFile(0, 3)  // reserved, asvc, bsmod
        s.writeFile(acmod, 3); s.writeFile(lfeon, 1); s.writeFile(0, 3); s.writeFile(0, 4); s.writeFile(0, 1)
        return s.done()
    }

    /// ES_Descriptor (tag 3) with DecoderConfigDescriptor (tag 4), DecoderSpecificInfo (tag 5 = AudioSpecificConfig) and SLConfig (tag 6).
    static func itDescriptor(audioSpecificConfig asc: Data, channels: Int) -> Data {
        func desc(_ day: UInt8, _ content: Data) -> Data {
            var d = Data([day]); var n = content.count
            var length: [UInt8] = []
            repeat { length.insert(UInt8(n & 0x7F), at: 0); n >>= 7 } while n > 0
            for i in length.indices.dropLast() { length[i] |= 0x80 }
            d.append(contentsOf: length); d.append(content); return d
        }
        var dcd = Data([0x40, 0x15])                 // Audio ISO/IEC 14496-3, AudioStream
        dcd.append(contentsOf: [0x00, 0x00, 0x00])   // bufferSizeDB
        dcd.be32(0); dcd.be32(0)                     // maxBitrate, avgBitrate (unknown)
        dcd.append(desc(0x05, asc))
        var it = Data([0x00, 0x00, 0x00])            // ES_ID, Flags
        it.append(desc(0x04, dcd))
        it.append(desc(0x06, Data([0x02])))
        return desc(0x03, it)
    }
}
