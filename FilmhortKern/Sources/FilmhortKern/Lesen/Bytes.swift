/// Lesehilfen fuer Little-/Big-Endian-Felder in Byte-Puffern. Ausserhalb des Puffers ergibt 0,
/// damit kaputte Abbilder nicht abstuerzen; Laengen prueft der Aufrufer.
extension Array where Element == UInt8 {
    @inline(__always) func u8(_ o: Int) -> UInt8 { o >= 0 && o < count ? self[o] : 0 }
    @inline(__always) func le16(_ o: Int) -> UInt16 { UInt16(u8(o)) | UInt16(u8(o + 1)) << 8 }
    @inline(__always) func le32(_ o: Int) -> UInt32 { UInt32(le16(o)) | UInt32(le16(o + 2)) << 16 }
    @inline(__always) func le64(_ o: Int) -> UInt64 { UInt64(le32(o)) | UInt64(le32(o + 4)) << 32 }
    @inline(__always) func be16(_ o: Int) -> UInt16 { UInt16(u8(o)) << 8 | UInt16(u8(o + 1)) }
    @inline(__always) func be32(_ o: Int) -> UInt32 { UInt32(be16(o)) << 16 | UInt32(be16(o + 2)) }

    func teil(_ o: Int, _ n: Int) -> [UInt8] {
        let von = Swift.max(0, Swift.min(o, count)), bis = Swift.max(von, Swift.min(o + n, count))
        return Array(self[von..<bis])
    }
}
