#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Kleine Teilmenge von JSON Schema 2020-12, genug fuer Werkzeug-Eingaben:
/// type (auch als Liste), enum, const, required, properties, additionalProperties (bool),
/// items, minimum, maximum, minLength, maxLength, minItems, maxItems, anyOf.
/// Alles andere wird ignoriert (lieber zu nachsichtig als falsch ablehnen).
public enum SchemaPruefer {
    /// Liefert die Liste der Verstoesse, leer wenn gueltig.
    public static func pruefe(_ wert: JSONWert, gegen schema: JSONWert, pfad: String = "") -> [String] {
        guard case .objekt(let s) = schema else { return [] }
        var fehler: [String] = []
        let ort = pfad.isEmpty ? "Eingabe" : pfad

        if let anyOf = s["anyOf"]?.liste {
            let passt = anyOf.contains { pruefe(wert, gegen: $0, pfad: pfad).isEmpty }
            if !passt { fehler.append("\(ort): passt zu keiner erlaubten Form") }
        }

        if let typ = s["type"] {
            let erlaubt: [String] = typ.liste?.compactMap(\.text) ?? [typ.text].compactMap { $0 }
            if !erlaubt.isEmpty && !passtTyp(wert, erlaubt) {
                fehler.append("\(ort): \(erlaubt.joined(separator: " oder ")) erwartet, \(wert.typName) bekommen")
                return fehler
            }
        }
        if let e = s["enum"]?.liste, !e.contains(where: { gleich($0, wert) }) {
            let werte = e.map { $0.jsonText() }.joined(separator: ", ")
            fehler.append("\(ort): erlaubt sind \(werte)")
        }
        if let c = s["const"], !gleich(c, wert) {
            fehler.append("\(ort): muss \(c.jsonText()) sein")
        }
        if let z = wert.zahl {
            if let min = s["minimum"]?.zahl, z < min { fehler.append("\(ort): mindestens \(formatiere(min))") }
            if let max = s["maximum"]?.zahl, z > max { fehler.append("\(ort): hoechstens \(formatiere(max))") }
        }
        if let t = wert.text {
            if let min = s["minLength"]?.ganz, t.count < min { fehler.append("\(ort): mindestens \(min) Zeichen") }
            if let max = s["maxLength"]?.ganz, t.count > max { fehler.append("\(ort): hoechstens \(max) Zeichen") }
        }
        if let l = wert.liste {
            if let min = s["minItems"]?.ganz, l.count < min { fehler.append("\(ort): mindestens \(min) Eintraege") }
            if let max = s["maxItems"]?.ganz, l.count > max { fehler.append("\(ort): hoechstens \(max) Eintraege") }
            if let items = s["items"] {
                for (i, el) in l.enumerated() { fehler += pruefe(el, gegen: items, pfad: "\(ort)[\(i)]") }
            }
        }
        if let o = wert.objekt {
            let eigenschaften = s["properties"]?.objekt ?? [:]
            for name in s["required"]?.liste?.compactMap(\.text) ?? [] where o[name] == nil {
                fehler.append("\(pfad.isEmpty ? name : pfad + "." + name): fehlt")
            }
            for (name, el) in o.sorted(by: { $0.key < $1.key }) {
                let unterpfad = pfad.isEmpty ? name : pfad + "." + name
                if let es = eigenschaften[name] {
                    fehler += pruefe(el, gegen: es, pfad: unterpfad)
                } else if s["additionalProperties"]?.bool == false {
                    fehler.append("\(unterpfad): unbekanntes Feld")
                }
            }
        }
        return fehler
    }

    static func passtTyp(_ w: JSONWert, _ typen: [String]) -> Bool {
        typen.contains { t in
            switch (t, w) {
            case ("null", .null), ("boolean", .bool), ("string", .text), ("array", .liste), ("object", .objekt): return true
            case ("number", .ganz), ("number", .zahl): return true
            case ("integer", _): return w.ganz != nil
            default: return false
            }
        }
    }

    static func gleich(_ a: JSONWert, _ b: JSONWert) -> Bool {
        if let x = a.zahl, let y = b.zahl { return x == y }
        return a == b
    }

    static func formatiere(_ d: Double) -> String {
        d.rounded() == d ? String(Int(d)) : String(d)
    }
}
