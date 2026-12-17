/// Gemeinsame Sicht auf UDF und ISO 9660.
public protocol Dateisystem: Sendable {
    var art: Dateisystemart { get }
    var bezeichnung: String { get }
    var wurzel: Abbildeintrag { get }
    var leser: any Bereichsleser { get }
    func inhalt(von verzeichnis: Abbildeintrag) async throws -> [Abbildeintrag]
}

public enum Dateisystemart: String, Sendable { case udf, iso9660 }

/// Ein Eintrag (Datei oder Verzeichnis) in einem Abbild.
public struct Abbildeintrag: Sendable, Hashable {
    public var name: String
    public var istVerzeichnis: Bool
    /// Logische Groesse in Bytes.
    public var groesse: UInt64
    /// Wo die Bytes im Abbild liegen, in Dateireihenfolge. Luecken (nicht aufgezeichnete
    /// Abschnitte) haben `position == nil` und lesen sich als Nullen.
    public var abschnitte: [Abschnitt]
    /// Zahl der Extents im Dateisystem (UDF: Allocation Descriptors, ISO: Verzeichnissaetze),
    /// bevor aneinanderliegende zu `abschnitte` zusammengefasst wurden.
    public var extents: Int
    /// Dateisystem-interne Adresse (UDF: ICB), fuer Verzeichnisse beim Weiterlesen.
    var intern: UInt64

    public init(name: String, istVerzeichnis: Bool, groesse: UInt64, abschnitte: [Abschnitt], extents: Int? = nil, intern: UInt64 = 0) {
        self.name = name; self.istVerzeichnis = istVerzeichnis; self.groesse = groesse
        self.abschnitte = abschnitte; self.extents = extents ?? abschnitte.count; self.intern = intern
    }
}

public struct Abschnitt: Sendable, Hashable {
    /// Byte-Position im Abbild, `nil` fuer eine Luecke.
    public var position: UInt64?
    public var laenge: UInt64
    public init(position: UInt64?, laenge: UInt64) { self.position = position; self.laenge = laenge }
}

public enum AbbildFehler: Error, Equatable, CustomStringConvertible {
    case keinBekanntesDateisystem
    case defekt(String)
    case nichtUnterstuetzt(String)
    case nichtGefunden(String)
    case keinVerzeichnis(String)

    public var description: String {
        switch self {
        case .keinBekanntesDateisystem: "weder UDF noch ISO 9660 erkannt"
        case let .defekt(s): "Abbild defekt: \(s)"
        case let .nichtUnterstuetzt(s): "nicht unterstuetzt: \(s)"
        case let .nichtGefunden(s): "nicht gefunden: \(s)"
        case let .keinVerzeichnis(s): "kein Verzeichnis: \(s)"
        }
    }
}

extension Dateisystem {
    /// Sucht einen Pfad wie `/BDMV/PLAYLIST/00800.mpls`. Gross-/Kleinschreibung wird
    /// zuerst exakt, dann ohne Beachtung verglichen (ISO-Namen sind oft gross geschrieben).
    public func eintrag(pfad: String) async throws -> Abbildeintrag {
        var aktuell = wurzel
        for teil in pfad.split(separator: "/") where !teil.isEmpty {
            guard aktuell.istVerzeichnis else { throw AbbildFehler.keinVerzeichnis(aktuell.name) }
            let kinder = try await inhalt(von: aktuell)
            let t = String(teil)
            guard let k = kinder.first(where: { $0.name == t })
                ?? kinder.first(where: { $0.name.lowercased() == t.lowercased() })
            else { throw AbbildFehler.nichtGefunden(pfad) }
            aktuell = k
        }
        return aktuell
    }

    /// Liest eine Datei des Abbilds als eigenen Bereichsleser.
    public func datei(_ eintrag: Abbildeintrag) -> DateiImAbbild {
        DateiImAbbild(leser: leser, eintrag: eintrag)
    }

    /// Alle Eintraege rekursiv, mit Pfad.
    public func alle(ab start: Abbildeintrag? = nil, pfad: String = "") async throws -> [(String, Abbildeintrag)] {
        var ergebnis: [(String, Abbildeintrag)] = []
        var besucht: Set<UInt64> = []
        try await alle(ab: start ?? wurzel, pfad: pfad, tiefe: 0, besucht: &besucht, in: &ergebnis)
        return ergebnis
    }

    /// Verfaelschte Abbilder: ein Verzeichnis, das auf ein Elternverzeichnis zeigt, liefe sonst ewig.
    /// Jedes Verzeichnis (erster Abschnitt) nur einmal, hoechstens 64 Ebenen und 1 Million Eintraege.
    private func alle(ab v: Abbildeintrag, pfad: String, tiefe: Int, besucht: inout Set<UInt64>,
                      in ergebnis: inout [(String, Abbildeintrag)]) async throws {
        guard tiefe < 64 else { throw AbbildFehler.defekt("Verzeichnisse tiefer als 64 Ebenen bei \(pfad)") }
        if let p = v.abschnitte.first?.position, !besucht.insert(p).inserted { return }
        for k in try await inhalt(von: v) {
            guard ergebnis.count < 1_000_000 else { throw AbbildFehler.defekt("mehr als 1 Million Eintraege") }
            let p = pfad + "/" + k.name
            ergebnis.append((p, k))
            if k.istVerzeichnis { try await alle(ab: k, pfad: p, tiefe: tiefe + 1, besucht: &besucht, in: &ergebnis) }
        }
    }
}

/// Datei in einem Abbild, ueber ihre Abschnitte auf den Leser des Abbilds abgebildet.
public struct DateiImAbbild: Bereichsleser, Vorlesbar {
    public let leser: any Bereichsleser
    public let eintrag: Abbildeintrag
    public var groesse: UInt64 { eintrag.groesse }

    /// Fuer Leser ausserhalb des Kerns (App: eigener Leser fuer das Abbild, Eintrag aus `Dateisystem`).
    public init(leser: any Bereichsleser, eintrag: Abbildeintrag) {
        self.leser = leser
        self.eintrag = eintrag
    }

    public func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        try pruefe(bereich)
        var ergebnis: [UInt8] = []
        ergebnis.reserveCapacity(Int(bereich.count))
        var dateiPos: UInt64 = 0
        for a in eintrag.abschnitte {
            let aEnde = dateiPos + a.laenge
            defer { dateiPos = aEnde }
            if aEnde <= bereich.lowerBound { continue }
            if dateiPos >= bereich.upperBound { break }
            let von = max(bereich.lowerBound, dateiPos), bis = min(bereich.upperBound, aEnde)
            if let p = a.position {
                ergebnis += try await leser.lies((p + von - dateiPos)..<(p + bis - dateiPos))
            } else {
                ergebnis += [UInt8](repeating: 0, count: Int(bis - von))
            }
        }
        if ergebnis.count != Int(bereich.count) {
            throw AbbildFehler.defekt("Abschnitte von \(eintrag.name) kuerzer als die Dateigroesse")
        }
        return ergebnis
    }

    /// Gibt den Hinweis je Abschnitt an den Leser des Abbilds weiter, wenn der vorlesen kann.
    public func vorlesen(_ bereich: Range<UInt64>) {
        guard let v = leser as? any Vorlesbar else { return }
        var dateiPos: UInt64 = 0
        for a in eintrag.abschnitte {
            let aEnde = dateiPos + a.laenge
            defer { dateiPos = aEnde }
            if aEnde <= bereich.lowerBound { continue }
            if dateiPos >= bereich.upperBound { break }
            let von = max(bereich.lowerBound, dateiPos), bis = min(bereich.upperBound, aEnde)
            if let p = a.position { v.vorlesen((p + von - dateiPos)..<(p + bis - dateiPos)) }
        }
    }
}
