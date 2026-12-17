/// Die Dateien eines Disc-Abbilds (UDF, ISO 9660) als `FileProvider`, damit `BlurayDisc` direkt aus
/// dem .img liest. Verzeichnisse werden einmal gelesen und gemerkt; eine Disc aendert sich nicht.
public struct AbbildDateien: FileProvider {
    public let dateisystem: any Dateisystem
    private let verzeichnisse = Verzeichnisspeicher()
    /// Fuer `source(_:)`, das nicht asynchron sein darf: alle Dateien, beim Oeffnen eingesammelt.
    let dateien: [String: Abbildeintrag]

    public static func oeffnen(_ dateisystem: any Dateisystem) async throws -> AbbildDateien {
        var d: [String: Abbildeintrag] = [:]
        for (pfad, e) in try await dateisystem.alle() where !e.istVerzeichnis {
            d[Self.schluessel(pfad)] = e
        }
        return AbbildDateien(dateisystem: dateisystem, dateien: d)
    }

    private init(dateisystem: any Dateisystem, dateien: [String: Abbildeintrag]) {
        self.dateisystem = dateisystem
        self.dateien = dateien
    }

    public var description: String { "Abbild \(dateisystem.bezeichnung)" }

    /// Pfade ohne Schraegstrich am Anfang, ohne Beachtung der Gross-/Kleinschreibung (ISO-Namen).
    static func schluessel(_ pfad: String) -> String {
        pfad.split(separator: "/").joined(separator: "/").lowercased()
    }

    public func source(_ path: String) throws -> any Bereichsleser {
        guard let e = dateien[Self.schluessel(path)] else { throw FileProviderError.notFound(path) }
        return dateisystem.datei(e)
    }

    public func list(_ directory: String) async throws -> [String] {
        try await kinder(directory).map(\.name).sorted()
    }

    public func contents(of path: String) async throws -> [UInt8]? {
        guard let e = dateien[Self.schluessel(path)] else { return nil }
        guard e.groesse <= UInt64(Self.contentsLimit) else { throw FileProviderError.tooLarge(path, Int(e.groesse)) }
        return try await dateisystem.datei(e).lies(0..<e.groesse)
    }

    private func kinder(_ verzeichnis: String) async throws -> [Abbildeintrag] {
        let s = Self.schluessel(verzeichnis)
        if let k = await verzeichnisse.kinder[s] { return k }
        let k = try await dateisystem.inhalt(von: dateisystem.eintrag(pfad: s))
        await verzeichnisse.merke(s, k)
        return k
    }
}

actor Verzeichnisspeicher {
    var kinder: [String: [Abbildeintrag]] = [:]
    func merke(_ pfad: String, _ k: [Abbildeintrag]) { kinder[pfad] = k }
}
