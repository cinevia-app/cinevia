#if canImport(FoundationEssentials)
import FoundationEssentials
#endif
import Foundation
import CineviaProtocol

/// Free texts in MCP results that have no message code (the `hints` of `check_title`): v1 clients got them in
/// German, so the hidden German tool aliases translate them back. Each pattern matches one English sentence of
/// MCPTools.rating; `$n` are its captured parts, `§n` the same part translated back to the v1 name.
extension LegacyV1 {
    static let prose: [(pattern: String, german: String)] = [
        (#"^Confirmed and locked \((.*), (.*)\)\. Scans no longer change anything\.$"#,
         "Bestaetigt und gesperrt ($1, $2). Scans aendern nichts mehr."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Confirmed, but not locked\.$"#, "Bestaetigt, aber nicht gesperrt."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Suggestion without conflicting evidence: after asking the user, accept it with confirm_match\.$"#,
         "Vorschlag ohne widersprechende Belege: nach Rueckfrage mit zuordnung_bestaetigen uebernehmen."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Suggestion with (\d+) mismatched evidence items: check first\.$"#,
         "Vorschlag mit $1 unpassenden Belegen: erst pruefen."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Only the file name is known\. Create a suggestion with set_match \(tmdb_id, or title and year\)\.$"#,
         "Nur der Dateiname ist bekannt. Mit zuordnung_setzen (tmdb_id, oder titel und jahr) einen Vorschlag anlegen."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^No reliable identity\. Create a suggestion with set_match\.$"#,
         "Keine belastbare Identitaet. Mit zuordnung_setzen einen Vorschlag anlegen."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Evidence (\S+) does not match: (\S+) (.*) vs\. (\S+) (.*)$"#,
         "Beleg §1 passt nicht: §2 $3 gegen §4 $5"),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Trust (\d+) % from the evidence \(suggestion from 50 %\)\.$"#,
         "Vertrauen $1 % aus den Belegen (ab 50 % Vorschlag)."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Lookup with Wikidata/TMDB for this identifier is still pending \(runs after every ingest\)\.$"#,
         "Abgleich mit Wikidata/TMDB fuer diese Kennung steht noch aus (laeuft nach jedem Einlesen)."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^Runtime differs by (\d+) min \(file (\d+) min, expected (\d+) min\)\.$"#,
         "Laufzeit weicht $1 min ab (Datei $2 min, Soll $3 min)."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^(\S+): (\d+) more playlists over 20 min; check main playlist (.*)\.$"#,
         "$1: $2 weitere Playlists ueber 20 min; Hauptplaylist $3 pruefen."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^(\S+): (\d+) angles; without a choice the first one plays \(angle on title stream, chapters, subtitles and HLS\)\.$"#,
         "$1: $2 Winkel; ohne Wahl spielt der erste (winkel an Titelstrom, Kapiteln, Untertiteln und HLS)."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^No variant\.$"#, "Keine Fassung."),   // wire-compat for app build 18, remove after 2.0.0
        (#"^No variant reachable right now \(source not mounted\)\.$"#,
         "Gerade keine Fassung erreichbar (Quelle nicht eingehaengt)."),   // wire-compat for app build 18, remove after 2.0.0
    ]

    nonisolated(unsafe) private static let compiledProse: [(Regex<AnyRegexOutput>, String)] = prose.compactMap { p in
        (try? Regex(p.pattern)).map { ($0, p.german) }
    }

    /// One English sentence in German, or nil when no pattern matches.
    static func germanProse(_ s: String) -> String? {
        for (r, german) in compiledProse {
            guard let m = try? r.wholeMatch(in: s) else { continue }
            func part(_ i: Int) -> String {
                guard i < m.output.count, let g = m.output[i].substring else { return "" }
                return String(g)
            }
            var out = ""
            var it = german.makeIterator()
            while let c = it.next() {
                if c == "$" || c == "§", let d = it.next(), let i = d.wholeNumberValue {
                    let p = part(i)
                    out += c == "§" ? (valuesBack[p] ?? keysBack[p] ?? p) : p
                } else { out.append(c) }
            }
            return out
        }
        return nil
    }

    /// All strings in a result that are one of the known English sentences, in German.
    static func germanProse(_ v: JSONValue) -> JSONValue {
        switch v {
        case .text(let s): return .text(germanProse(s) ?? s)
        case .list(let l): return .list(l.map(germanProse))
        case .object(let o): return .object(o.mapValues(germanProse))
        default: return v
        }
    }
}
