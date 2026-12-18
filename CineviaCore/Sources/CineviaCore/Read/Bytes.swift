/// Reading helpers for little-/big-endian fields in byte buffers. Outside the buffer yields 0,
/// so broken images do not crash; the caller checks lengths.
extension Array where Element == UInt8 {
    @inline(__always) func u8(_ o: Int) -> UInt8 { o >= 0 && o < count ? self[o] : 0 }
    @inline(__always) func le16(_ o: Int) -> UInt16 { UInt16(u8(o)) | UInt16(u8(o + 1)) << 8 }
    @inline(__always) func le32(_ o: Int) -> UInt32 { UInt32(le16(o)) | UInt32(le16(o + 2)) << 16 }
    @inline(__always) func le64(_ o: Int) -> UInt64 { UInt64(le32(o)) | UInt64(le32(o + 4)) << 32 }
    @inline(__always) func be16(_ o: Int) -> UInt16 { UInt16(u8(o)) << 8 | UInt16(u8(o + 1)) }
    @inline(__always) func be32(_ o: Int) -> UInt32 { UInt32(be16(o)) << 16 | UInt32(be16(o + 2)) }

    func part(_ o: Int, _ n: Int) -> [UInt8] {
        let from = Swift.max(0, Swift.min(o, count)), to = Swift.max(from, Swift.min(o + n, count))
        return Array(self[from..<to])
    }
}
