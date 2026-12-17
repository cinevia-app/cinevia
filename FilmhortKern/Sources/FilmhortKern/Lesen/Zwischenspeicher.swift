/// Haelt zuletzt gelesene Bloecke eines langsamen Lesers (HTTP) im Speicher.
/// Die Dateisystem-Leser lesen viele kleine Strukturen; ohne Puffer waere jede davon ein Round-Trip.
public actor Zwischenspeicher: Bereichsleser {
    public nonisolated let basis: any Bereichsleser
    public nonisolated let blockgroesse: Int
    public nonisolated let groesse: UInt64
    private let hoechstensBloecke: Int
    private var bloecke: [UInt64: [UInt8]] = [:]
    private var reihenfolge: [UInt64] = []

    public init(_ basis: any Bereichsleser, blockgroesse: Int = 64 * 1024, hoechstensBloecke: Int = 256) {
        self.basis = basis
        self.blockgroesse = blockgroesse
        self.hoechstensBloecke = hoechstensBloecke
        self.groesse = basis.groesse
    }

    public func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        try pruefe(bereich)
        if bereich.isEmpty { return [] }
        let bg = UInt64(blockgroesse)
        var ergebnis: [UInt8] = []
        ergebnis.reserveCapacity(Int(bereich.count))
        var block = bereich.lowerBound / bg
        while block * bg < bereich.upperBound {
            let daten = try await holeBlock(block)
            let blockStart = block * bg
            let von = Int(max(bereich.lowerBound, blockStart) - blockStart)
            let bis = Int(min(bereich.upperBound, blockStart + UInt64(daten.count)) - blockStart)
            ergebnis.append(contentsOf: daten[von..<bis])
            block += 1
        }
        return ergebnis
    }

    private func holeBlock(_ nummer: UInt64) async throws -> [UInt8] {
        if let d = bloecke[nummer] { return d }
        let start = nummer * UInt64(blockgroesse)
        let ende = min(groesse, start + UInt64(blockgroesse))
        let d = try await basis.lies(start..<ende)
        bloecke[nummer] = d
        reihenfolge.append(nummer)
        if reihenfolge.count > hoechstensBloecke {
            bloecke[reihenfolge.removeFirst()] = nil
        }
        return d
    }
}
