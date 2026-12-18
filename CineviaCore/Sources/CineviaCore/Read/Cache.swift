/// Keeps the most recently read blocks of a slow reader (HTTP) in memory.
/// The filesystem readers read many small structures; without a buffer each would be a round trip.
public actor Cache: RangeReader {
    public nonisolated let base: any RangeReader
    public nonisolated let blockSize: Int
    public nonisolated let size: UInt64
    private let atMostBlocks: Int
    private var blocks: [UInt64: [UInt8]] = [:]
    private var order: [UInt64] = []

    public init(_ base: any RangeReader, blockSize: Int = 64 * 1024, atMostBlocks: Int = 256) {
        self.base = base
        self.blockSize = blockSize
        self.atMostBlocks = atMostBlocks
        self.size = base.size
    }

    public func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        try check(range)
        if range.isEmpty { return [] }
        let bg = UInt64(blockSize)
        var result: [UInt8] = []
        result.reserveCapacity(Int(range.count))
        var block = range.lowerBound / bg
        while block * bg < range.upperBound {
            let data = try await fetchBlock(block)
            let blockStart = block * bg
            let from = Int(max(range.lowerBound, blockStart) - blockStart)
            let to = Int(min(range.upperBound, blockStart + UInt64(data.count)) - blockStart)
            result.append(contentsOf: data[from..<to])
            block += 1
        }
        return result
    }

    private func fetchBlock(_ number: UInt64) async throws -> [UInt8] {
        if let d = blocks[number] { return d }
        let start = number * UInt64(blockSize)
        let end = min(size, start + UInt64(blockSize))
        let d = try await base.readInto(start..<end)
        blocks[number] = d
        order.append(number)
        if order.count > atMostBlocks {
            blocks[order.removeFirst()] = nil
        }
        return d
    }
}
