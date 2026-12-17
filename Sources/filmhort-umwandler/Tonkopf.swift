import Foundation

/// Liest die Rahmenkoepfe von AC-3 und E-AC-3 und baut daraus die MP4-Konfigurationsboxen `dac3` und `dec3`
/// (ETSI TS 102 366 Annex F) sowie fuer AAC den ES_Descriptor der `esds`-Box (ISO 14496-1) aus der
/// AudioSpecificConfig. AVAssetWriter schreibt den "magic cookie" der Formatbeschreibung unveraendert in
/// diese Boxen; ohne sie fehlt dem Sample-Entry die Pflichtkonfiguration.
enum Tonkopf {
    struct Bitleser {
        let d: Data; var pos = 0
        init(_ d: Data) { self.d = d }
        mutating func lies(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n {
                let byte = pos >> 3
                let bit = byte < d.count ? (Int(d[d.startIndex + byte]) >> (7 - (pos & 7))) & 1 : 0
                v = v << 1 | bit; pos += 1
            }
            return v
        }
    }
    struct Bitschreiber {
        var d = Data(); var akku = 0; var bits = 0
        mutating func schreibe(_ v: Int, _ n: Int) {
            for i in stride(from: n - 1, through: 0, by: -1) {
                akku = akku << 1 | ((v >> i) & 1); bits += 1
                if bits == 8 { d.append(UInt8(akku)); akku = 0; bits = 0 }
            }
        }
        mutating func fertig() -> Data { if bits > 0 { schreibe(0, 8 - bits) }; return d }
    }

    /// dac3 aus dem ersten AC-3-Rahmen (Sync 0B77, CRC, dann fscod/frmsizecod/bsid/bsmod/acmod/.../lfeon)
    static func dac3(_ rahmen: Data) -> Data? {
        guard rahmen.count >= 7, rahmen[rahmen.startIndex] == 0x0B, rahmen[rahmen.startIndex + 1] == 0x77 else { return nil }
        var b = Bitleser(rahmen); b.pos = 32
        let fscod = b.lies(2), frmsizecod = b.lies(6), bsid = b.lies(5), bsmod = b.lies(3), acmod = b.lies(3)
        if acmod & 1 != 0 && acmod != 1 { _ = b.lies(2) }
        if acmod & 4 != 0 { _ = b.lies(2) }
        if acmod == 2 { _ = b.lies(2) }
        let lfeon = b.lies(1)
        var s = Bitschreiber()
        s.schreibe(fscod, 2); s.schreibe(bsid, 5); s.schreibe(bsmod, 3); s.schreibe(acmod, 3); s.schreibe(lfeon, 1)
        s.schreibe(frmsizecod >> 1, 5); s.schreibe(0, 5)
        return s.fertig()
    }

    /// dec3 aus dem ersten E-AC-3-Rahmen; nur der unabhaengige Substrom 0, abhaengige Substroeme (7.1) werden nicht beschrieben.
    static func dec3(_ rahmen: Data) -> Data? {
        guard rahmen.count >= 6, rahmen[rahmen.startIndex] == 0x0B, rahmen[rahmen.startIndex + 1] == 0x77 else { return nil }
        var b = Bitleser(rahmen); b.pos = 16
        _ = b.lies(2) // strmtyp
        _ = b.lies(3) // substreamid
        let frmsiz = b.lies(11)
        let fscod = b.lies(2)
        var bloecke = 6
        var fs = 48000.0
        if fscod == 3 {
            let fscod2 = b.lies(2); fs = [24000.0, 22050, 16000, 0][fscod2]
        } else {
            let numblkscod = b.lies(2); bloecke = [1, 2, 3, 6][numblkscod]; fs = [48000.0, 44100, 32000, 0][fscod]
        }
        let acmod = b.lies(3), lfeon = b.lies(1), bsid = b.lies(5)
        guard fs > 0 else { return nil }
        let datenrate = Int((Double((frmsiz + 1) * 2 * 8) * fs / Double(bloecke * 256) / 1000).rounded())
        var s = Bitschreiber()
        s.schreibe(datenrate, 13); s.schreibe(0, 3)                 // num_ind_sub = 0 (ein unabhaengiger Substrom)
        s.schreibe(fscod, 2); s.schreibe(bsid, 5); s.schreibe(0, 1); s.schreibe(0, 1); s.schreibe(0, 3)  // reserved, asvc, bsmod
        s.schreibe(acmod, 3); s.schreibe(lfeon, 1); s.schreibe(0, 3); s.schreibe(0, 4); s.schreibe(0, 1)
        return s.fertig()
    }

    /// ES_Descriptor (Tag 3) mit DecoderConfigDescriptor (Tag 4), DecoderSpecificInfo (Tag 5 = AudioSpecificConfig) und SLConfig (Tag 6).
    static func esDescriptor(audioSpecificConfig asc: Data, kanaele: Int) -> Data {
        func desc(_ tag: UInt8, _ inhalt: Data) -> Data {
            var d = Data([tag]); var n = inhalt.count
            var laenge: [UInt8] = []
            repeat { laenge.insert(UInt8(n & 0x7F), at: 0); n >>= 7 } while n > 0
            for i in laenge.indices.dropLast() { laenge[i] |= 0x80 }
            d.append(contentsOf: laenge); d.append(inhalt); return d
        }
        var dcd = Data([0x40, 0x15])                 // Audio ISO/IEC 14496-3, AudioStream
        dcd.append(contentsOf: [0x00, 0x00, 0x00])   // bufferSizeDB
        dcd.be32(0); dcd.be32(0)                     // maxBitrate, avgBitrate (unbekannt)
        dcd.append(desc(0x05, asc))
        var es = Data([0x00, 0x00, 0x00])            // ES_ID, Flags
        es.append(desc(0x04, dcd))
        es.append(desc(0x06, Data([0x02])))
        return desc(0x03, es)
    }
}
