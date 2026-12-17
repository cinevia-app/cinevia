/// Auswertung des Range-Headers (RFC 9110, 14.1.2 und 14.2) als reine Funktion.
///
/// Mehrere Bereiche werden zusammengefasst, wenn sie sich ueberlappen oder beruehren. Bleibt
/// danach mehr als einer uebrig, antwortet der Server nur mit dem Teil, der den ersten erfuellbaren
/// Bereich der Anfrage enthaelt (206; RFC 9110 14.2 erlaubt das, docs/offen.md Punkt 7).
/// multipart/byteranges braucht kein bekannter Player, und die ganze Datei mit 200 waere bei
/// 50-GB-Abbildern die teuerste Antwort.
enum Bereichsanfrage: Equatable {
    /// Kein oder ungueltiger Range-Header: 200, ganze Datei.
    case ganz
    /// Ein erfuellbarer Bereich: 206 mit Content-Range. Grenzen einschliesslich.
    case teil(ClosedRange<UInt64>)
    /// Syntaktisch gueltig, aber kein Bereich erfuellbar: 416 mit `Content-Range: bytes */groesse`.
    case unerfuellbar

    static func auswerten(_ kopf: String?, groesse: UInt64) -> Bereichsanfrage {
        guard let kopf else { return .ganz }
        let t = kopf.ohneRand(" \t")
        guard let gleich = t.firstIndex(of: "="),
              t[..<gleich].ohneRand(" \t").lowercased() == "bytes" else { return .ganz }
        var bereiche: [ClosedRange<UInt64>] = []   // erfuellbare, in der Reihenfolge der Anfrage
        var syntaktischGueltig = false
        for roh in t[t.index(after: gleich)...].split(separator: ",", omittingEmptySubsequences: false) {
            let s = roh.ohneRand(" \t")
            if s.isEmpty { continue }   // leere Listenelemente sind erlaubt
            guard let strich = s.firstIndex(of: "-") else { return .ganz }
            let links = String(s[..<strich]), rechts = String(s[s.index(after: strich)...])
            if links.isEmpty {
                // Suffix: die letzten n Bytes
                guard let n = zahl(rechts) else { return .ganz }
                syntaktischGueltig = true
                if n == 0 || groesse == 0 { continue }
                bereiche.append((groesse - min(n, groesse))...(groesse - 1))
            } else {
                guard let a = zahl(links) else { return .ganz }
                let b: UInt64?
                if rechts.isEmpty { b = nil } else {
                    guard let z = zahl(rechts) else { return .ganz }
                    b = z
                }
                if let b, b < a { return .ganz }   // last < first macht den ganzen Header ungueltig
                syntaktischGueltig = true
                if a >= groesse { continue }
                bereiche.append(a...min(b ?? (groesse - 1), groesse - 1))
            }
        }
        guard syntaktischGueltig else { return .ganz }
        guard let erster = bereiche.first else { return .unerfuellbar }
        let zusammen = zusammenfassen(bereiche)
        return .teil(zusammen.first { $0.contains(erster.lowerBound) } ?? erster)
    }

    /// Nur Ziffern; zu grosse Zahlen werden UInt64.max (Grenzen werden ohnehin gekappt).
    static func zahl(_ s: String) -> UInt64? {
        guard !s.isEmpty, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt64(s) ?? .max
    }

    static func zusammenfassen(_ b: [ClosedRange<UInt64>]) -> [ClosedRange<UInt64>] {
        var r: [ClosedRange<UInt64>] = []
        for x in b.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            // Ueberlappend oder direkt anschliessend (l.upperBound < groesse, also kein Ueberlauf)
            if let l = r.last, x.lowerBound <= l.upperBound + 1 {
                r[r.count - 1] = l.lowerBound...max(l.upperBound, x.upperBound)
                continue
            }
            r.append(x)
        }
        return r
    }
}

extension StringProtocol {
    func ohneRand(_ zeichen: String) -> String {
        var s = Substring(self)
        while let f = s.first, zeichen.contains(f) { s.removeFirst() }
        while let l = s.last, zeichen.contains(l) { s.removeLast() }
        return String(s)
    }
}
