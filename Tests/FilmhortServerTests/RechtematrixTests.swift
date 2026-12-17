import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Rechte-Matrix (protokoll/rechte.md): jede Operation ohne Token und mit je einem Token, das genau
/// ein Recht hat, gegen den echten Server; dazu: die Matrix nennt genau die Operationen aus openapi.yaml.
// 776 curl-Aufrufe: unter voller Testlast gut 5 min (Server-Sitzung 81), daher 10
@Suite("Rechte-Matrix", .serialized, .timeLimit(.minutes(10)))
struct RechtematrixTests {
    /// Operation -> `x-recht` (leer, wenn keins dasteht).
    static func operationen() throws -> [String: String] {
        let datei = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protokoll/openapi.yaml")
        var pfad: String?
        var r: [String: String] = [:]
        var op: String?
        for zeile in try String(contentsOf: datei, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
            if zeile.hasPrefix("  /"), zeile.hasSuffix(":"), !zeile.hasPrefix("   ") { pfad = String(zeile.dropFirst(2).dropLast()); continue }
            if let f = zeile.first, !f.isWhitespace { pfad = nil }
            for m in ["get", "put", "post", "delete", "patch", "head"] where zeile.hasPrefix("    \(m):") {
                if let pfad { op = m.uppercased() + " " + pfad; r[op!] = "" }
            }
            if let op, zeile.hasPrefix("      x-recht: \"") { r[op] = String(zeile.dropFirst(16).dropLast()) }
        }
        return r
    }

    @Test func deckenOpenapi() throws {
        let matrix = Set(Rechtematrix.zeilen.map { $0.methode + " " + $0.pfad })
        let ops = try Self.operationen()
        let api = Set(ops.keys)
        #expect(api.subtracting(matrix).sorted() == [], "in openapi.yaml, nicht in der Matrix")
        #expect(matrix.subtracting(api).sorted() == [], "in der Matrix, nicht in openapi.yaml")
        // Nicht umgesetzte Operationen nennen in openapi.yaml das vorgesehene Recht (seit 1.0.0-rc.1 jede Operation)
        let anders = Rechtematrix.zeilen.filter { z in
            let x = ops[z.methode + " " + z.pfad] ?? ""
            if z.anmeldung == .nichtUmgesetzt { return !Recht.bekannt.contains(Recht(rawValue: x)) }
            return x != (z.xRecht ?? "")
        }
            .map { "\($0.methode) \($0.pfad): x-recht \(ops[$0.methode + " " + $0.pfad] ?? "-") statt \($0.xRecht ?? "-")" }
        #expect(anders.isEmpty, "\(anders)")
    }

    @Test func jedeRouteJedesRecht() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let jetzt = Posix.jetzt
            var tokens: [(String, Set<Recht>?, String?)] = [("ohne Token", nil, nil)]
            for r in Rechtematrix.alleRechte {
                let (_, geheim) = try z.anlegen(name: "nur \(r.rawValue)", rechte: [r], jetzt: jetzt)
                tokens.append((r.rawValue, [r], geheim))
            }
            // fremde Objekte fuer die Pfade mit "eigenes oder verwalten"
            let fremd = try z.geraetAnlegen(name: "Fremd", art: "tv", plattform: "tvos", client: "", jetzt: jetzt)
            let (fremdesToken, _) = try z.anlegen(name: "fremd", rechte: [.lesen], geraet: fremd.nummer, jetzt: jetzt)
            var abweichungen: [String] = []
            var gezaehlt: [Int: Int] = [:]
            for zeile in Rechtematrix.zeilen {
                let pfad = "/api/v1" + zeile.beispiel(geraet: fremd.id, token: fremdesToken.id)
                for (name, rechte, geheim) in tokens {
                    var arg = ["-X", zeile.methode, "--max-time", "10"]
                    if zeile.methode == "HEAD" { arg = ["-I", "--max-time", "10"] }
                    // Stream: ein Byte reicht (206 zaehlt wie 200); ohne Range lud curl bis --max-time die 5-GB-Testdatei
                    if zeile.methode == "GET", zeile.pfad.hasSuffix("/stream") { arg += ["-r", "0-0"] }
                    if ["PUT", "POST", "PATCH"].contains(zeile.methode) { arg += ["-H", "Content-Type: application/json", "-d", "{}"] }
                    if let geheim { arg += ["-H", "Authorization: Bearer \(geheim)"] }
                    let a = try await H.curl(u, pfad, arg, anmelden: false, koerper: false)
                    let soll = zeile.erwartet(rechte)
                    gezaehlt[a.status, default: 0] += 1
                    if !soll.passt(a.status) { abweichungen.append("\(zeile.methode) \(pfad) \(name): \(a.status) statt \(soll.text)") }
                }
            }
            // Gegenprobe, dass wirklich abgewiesen wurde: so viele 401 und 403, wie die Matrix erwartet
            let soll401 = Rechtematrix.zeilen.filter { $0.erwartet(nil) == .status(401) }.count
            let soll403 = Rechtematrix.zeilen.map { z in Rechtematrix.alleRechte.filter { z.erwartet([$0]) == .status(403) }.count }.reduce(0, +)
            #expect(gezaehlt[401] == soll401 && gezaehlt[403] == soll403, "401: \(gezaehlt[401] ?? 0)/\(soll401), 403: \(gezaehlt[403] ?? 0)/\(soll403)")
            print("Rechte-Matrix: \(Rechtematrix.zeilen.count) Operationen x \(tokens.count), Status \(gezaehlt.sorted { $0.key < $1.key })")
            #expect(abweichungen.isEmpty, "\(abweichungen.count) Abweichungen:\n\(abweichungen.joined(separator: "\n"))")
        }
    }
}
