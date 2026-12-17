import FilmhortProtokoll
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Ein Ereignis, wie es im Strom stand (WHATWG-SSE: `id`, `event`, `data`).
public struct SSEEreignis: Sendable {
    public var id: String?
    public var typ: String?
    public var daten: String

    /// `data` als `Ereignis` nach openapi.yaml, nil wenn unlesbar.
    public var ereignis: Ereignis? { try? Protokoll.decoder.decode(Ereignis.self, from: Data(daten.utf8)) }
}

/// Offener Ereignisstrom. Liest ueber einen Datentask mit Delegat statt `URLSession.bytes`,
/// damit es auch mit FoundationNetworking unter Linux geht (Docker-Image).
public final class Ereignisstrom: @unchecked Sendable {
    private let sperre = NSLock()
    private var puffer = Data()
    private var liste: [String] = []
    private var beendet = false
    var aufgabe: URLSessionDataTask?
    /// Bytes nicht in Zeilen zerlegen, sondern sammeln (`Klient.begrenzt`).
    let roh: Bool
    private var fehlerWert: Error?

    init(roh: Bool = false) { self.roh = roh }

    var rohDaten: Data { sperre.withLock { puffer } }
    var rohLaenge: Int { sperre.withLock { puffer.count } }
    /// Fehler des Datentasks, wenn er ohne Antwort endete.
    var fehler: Error? { sperre.withLock { fehlerWert } }

    public var status: Int { (aufgabe?.response as? HTTPURLResponse)?.statusCode ?? 0 }
    public var inhaltstyp: String {
        let h = aufgabe?.response as? HTTPURLResponse
        return (h?.value(forHTTPHeaderField: "Content-Type") ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }
    public var istBeendet: Bool { sperre.withLock { beendet } }
    public var zeilen: [String] { sperre.withLock { liste } }
    public var ereignisse: [SSEEreignis] { Self.zerlege(zeilen) }

    func dazu(_ d: Data) {
        sperre.withLock {
            puffer.append(d)
            if roh { return }
            while let i = puffer.firstIndex(of: 0x0A) {
                var z = puffer[puffer.startIndex..<i]
                if z.last == 0x0D { z = z.dropLast() }
                liste.append(String(decoding: z, as: UTF8.self))
                puffer = Data(puffer[(i + 1)...])
            }
        }
    }

    func ende(_ fehler: Error? = nil) { sperre.withLock { beendet = true; fehlerWert = fehler } }

    /// Wartet, bis `bis` erfuellt ist, der Strom endet oder die Zeit um ist.
    @discardableResult
    public func warte(_ sekunden: Double, bis: ([SSEEreignis]) -> Bool) async -> Bool {
        let schluss = Date().addingTimeInterval(sekunden)
        while Date() < schluss {
            if bis(ereignisse) { return true }
            if istBeendet { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return bis(ereignisse)
    }

    /// Wartet auf die Kopfzeilen der Antwort.
    func warteAufKopf(_ sekunden: Double) async {
        let schluss = Date().addingTimeInterval(sekunden)
        while Date() < schluss, aufgabe?.response == nil, !istBeendet {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    public func schliesse() { aufgabe?.cancel() }

    /// SSE-Zeilen in Ereignisse; Kommentare (`:`) fallen weg, `data` mehrzeilig.
    static func zerlege(_ zeilen: [String]) -> [SSEEreignis] {
        var aus: [SSEEreignis] = []
        var id: String?, typ: String?, daten: [String] = []
        for z in zeilen {
            if z.isEmpty {
                if !daten.isEmpty { aus.append(SSEEreignis(id: id, typ: typ, daten: daten.joined(separator: "\n"))) }
                id = nil; typ = nil; daten = []
                continue
            }
            if z.hasPrefix(":") { continue }
            let (feld, wert): (Substring, Substring)
            if let d = z.firstIndex(of: ":") {
                feld = z[..<d]
                var w = z[z.index(after: d)...]
                if w.first == " " { w = w.dropFirst() }
                wert = w
            } else { (feld, wert) = (Substring(z), "") }
            switch feld {
            case "id": id = String(wert)
            case "event": typ = String(wert)
            case "data": daten.append(String(wert))
            default: break
            }
        }
        return aus
    }
}

/// Delegat der Strom-Sitzung: verteilt Daten an die offenen Stroeme, TLS wie beim Klienten.
final class StromDelegat: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var klient: Klient?
    private let sperre = NSLock()
    private var stroeme: [Int: Ereignisstrom] = [:]

    func melde(_ s: Ereignisstrom, fuer t: URLSessionDataTask) { sperre.withLock { stroeme[t.taskIdentifier] = s } }
    private func strom(_ t: URLSessionTask) -> Ereignisstrom? { sperre.withLock { stroeme[t.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        strom(dataTask)?.dazu(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let s = sperre.withLock { stroeme.removeValue(forKey: task.taskIdentifier) }
        s?.ende(error)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let klient else { return completionHandler(.performDefaultHandling, nil) }
        klient.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}
