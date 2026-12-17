#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll
import NIOConcurrencyHelpers
import NIOCore

/// Verteiler fuer `GET /ereignisse` (SSE). Haelt die Ereignisse der letzten 10 Minuten fuer
/// `Last-Event-ID`. IDs steigen streng monoton, auch ueber Neustarts: der Zaehler beginnt bei der
/// Startzeit in Millisekunden, eine ID aus einem frueheren Lauf ist also immer kleiner als alles im
/// Speicher und fuehrt zu `strom.luecke`.
final class Ereignisse: @unchecked Sendable {
    struct Eintrag: Sendable {
        var nummer: UInt64
        var zeit: Int64
        var typ: String
        /// Nur fuer die Stroeme dieses Geraets (`geraet.befehl`); nil = fuer alle.
        var nurFuer: Int64?
        /// Fertig kodierter SSE-Block (`id:`, `event:`, `data:`, Leerzeile).
        var block: [UInt8]
    }

    typealias Empfaenger = @Sendable ([UInt8]) -> Void

    struct Abo {
        var typen: [String]
        var schleife: EventLoop
        var senden: Empfaenger
        /// Token und Geraet, mit dem der Strom geoeffnet wurde. Ein Geraet gilt als verbunden,
        /// solange einer seiner Stroeme offen ist.
        var token: Int64? = nil
        var geraet: Int64? = nil
        /// Strom beenden (Token widerrufen, Geraet entkoppelt).
        var schliessen: (@Sendable () -> Void)? = nil

        func will(_ e: Eintrag) -> Bool { (e.nurFuer == nil || e.nurFuer == geraet) && Ereignisse.passt(e.typ, typen) }
    }

    let aufbewahren: Int64
    let hoechstens: Int
    private let sperre = NIOLock()
    private var naechste: UInt64
    private var ring: [Eintrag] = []
    private var abos: [UInt64: Abo] = [:]
    private var naechstesAbo: UInt64 = 1
    /// Weitere Empfaenger im Prozess (MCP-Ressourcen), mit Typ und Daten.
    private var beobachter: [@Sendable (String, [String: JSONWert]) -> Void] = []

    init(start: Int64 = Posix.jetzt, aufbewahren: Int64 = 600, hoechstens: Int = 5000) {
        naechste = UInt64(max(0, start)) * 1000
        self.aufbewahren = aufbewahren
        self.hoechstens = hoechstens
    }

    static func passt(_ typ: String, _ filter: [String]) -> Bool {
        filter.isEmpty || filter.contains { typ == $0 || ($0.hasSuffix(".") && typ.hasPrefix($0)) || typ.hasPrefix($0 + ".") }
    }

    /// Ein Ereignis an alle passenden Abonnenten; mit `nurFuer` nur an die Stroeme dieses Geraets.
    /// Liefert den Zeitpunkt (RFC 3339) des Ereignisses.
    @discardableResult
    func senden(_ typ: Ereignistyp, _ daten: [String: JSONWert], nurFuer: Int64? = nil, jetzt: Int64 = Posix.jetzt) -> String {
        let abnehmer: [Abo]
        let block: [UInt8]
        sperre.lock()
        naechste += 1
        let n = naechste
        let e = Ereignis(id: String(n), typ: typ, zeit: Zeitformat.iso(jetzt), daten: daten)
        let json = (try? Protokoll.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        block = Array("id: \(n)\nevent: \(typ.rawValue)\ndata: \(json)\n\n".utf8)
        let eintrag = Eintrag(nummer: n, zeit: jetzt, typ: typ.rawValue, nurFuer: nurFuer, block: block)
        ring.append(eintrag)
        let grenze = jetzt - aufbewahren
        if let i = ring.firstIndex(where: { $0.zeit >= grenze }), i > 0 { ring.removeFirst(i) }
        if ring.count > hoechstens { ring.removeFirst(ring.count - hoechstens) }
        abnehmer = abos.values.filter { $0.will(eintrag) }
        let andere = nurFuer == nil ? beobachter : []
        sperre.unlock()
        for a in abnehmer { a.schleife.execute { a.senden(block) } }
        for b in andere { b(typ.rawValue, daten) }
        return e.zeit
    }

    func beobachten(_ b: @escaping @Sendable (String, [String: JSONWert]) -> Void) {
        sperre.withLock { beobachter.append(b) }
    }

    enum Nachholen: Equatable { case nichts, bloecke([[UInt8]]), luecke }

    /// Abo anlegen und gleichzeitig die verpassten Ereignisse holen (unter derselben Sperre, damit
    /// keins zwischen Nachholen und Abo verloren geht).
    /// `ersterStrom`: das Geraet des Tokens war bis eben nicht verbunden.
    func abonnieren(typen: [String], letzte: String?, schleife: EventLoop, token: Int64? = nil, geraet: Int64? = nil,
                    schliessen: (@Sendable () -> Void)? = nil,
                    _ senden: @escaping Empfaenger) -> (abo: UInt64, nachholen: Nachholen, ersterStrom: Bool) {
        sperre.withLock {
            let id = naechstesAbo
            naechstesAbo += 1
            let erster = geraet.map { g in !abos.values.contains { $0.geraet == g } } ?? false
            let abo = Abo(typen: typen, schleife: schleife, senden: senden, token: token, geraet: geraet, schliessen: schliessen)
            abos[id] = abo
            guard let letzte else { return (id, .nichts, erster) }
            guard let n = UInt64(letzte.ohneRand(" ")) else { return (id, .luecke, erster) }
            if n >= naechste { return (id, n == naechste ? .nichts : .luecke, erster) }
            // Luecke, wenn das naechste Ereignis nach `n` nicht mehr im Ring liegt
            guard let erstes = ring.first, erstes.nummer <= n + 1 else { return (id, .luecke, erster) }
            return (id, .bloecke(ring.filter { $0.nummer > n && abo.will($0) }.map(\.block)), erster)
        }
    }

    /// Liefert das Geraet, wenn das sein letzter offener Strom war.
    @discardableResult
    func abbestellen(_ abo: UInt64) -> Int64? {
        sperre.withLock {
            guard let a = abos.removeValue(forKey: abo), let g = a.geraet else { return nil }
            return abos.values.contains { $0.geraet == g } ? nil : g
        }
    }

    func verbunden(_ geraet: Int64) -> Bool { sperre.withLock { abos.values.contains { $0.geraet == geraet } } }

    /// Alle Stroeme eines Tokens bzw. Geraets beenden; sie melden sich danach mit 401 neu an.
    func schliessen(token: Int64? = nil, geraet: Int64? = nil) {
        let weg = sperre.withLock {
            abos.values.filter { (token != nil && $0.token == token) || (geraet != nil && $0.geraet == geraet) }
        }
        for a in weg { if let z = a.schliessen { a.schleife.execute(z) } }
    }

    var abonnenten: Int { sperre.withLock { abos.count } }

    // MARK: Neustart-Ankuendigung (Server-Sitzung 42)

    /// Angekuendigter Neustart, solange er aussteht: wer seinen Strom erst danach oeffnet, bekommt ihn mit der
    /// Restzeit gleich am Anfang (`ankuendigungsblock`).
    private var ankuendigung: (bis: Int64, daten: NeustartAnkuendigung)?

    /// `server.neustart_angekuendigt` an alle Stroeme (jedes Recht; der `typen`-Filter gilt wie sonst).
    func ankuendigen(_ a: NeustartAnkuendigung, jetzt: Int64 = Posix.jetzt) {
        sperre.withLock { ankuendigung = (jetzt + Int64(a.sekunden), a) }
        if case let .objekt(o)? = try? JSONWert.aus(a) { senden(.serverNeustartAngekuendigt, o, jetzt: jetzt) }
    }

    /// Der angekuendigte Neustart kommt nicht: `server.neustart_abgesagt`.
    func absagen(jetzt: Int64 = Posix.jetzt) {
        let war = sperre.withLock { let w = ankuendigung; ankuendigung = nil; return w }
        guard let war else { return }
        senden(.serverNeustartAbgesagt, ["grund": .text(war.daten.grund)], jetzt: jetzt)
    }

    /// Fuer einen neuen Strom: die laufende Ankuendigung mit der Restzeit, wenn sein Filter sie will. Zaehlt nicht mit.
    func ankuendigungsblock(typen: [String], jetzt: Int64 = Posix.jetzt) -> [UInt8]? {
        let (n, a) = sperre.withLock { (naechste, ankuendigung) }
        guard let a, a.bis > jetzt, Self.passt(Ereignistyp.serverNeustartAngekuendigt.rawValue, typen) else { return nil }
        var d = a.daten
        d.sekunden = Int(a.bis - jetzt)
        guard case let .objekt(o)? = try? JSONWert.aus(d) else { return nil }
        let e = Ereignis(id: String(n), typ: .serverNeustartAngekuendigt, zeit: Zeitformat.iso(jetzt), daten: o)
        let json = (try? Protokoll.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Array("id: \(n)\nevent: \(Ereignistyp.serverNeustartAngekuendigt.rawValue)\ndata: \(json)\n\n".utf8)
    }

    /// `strom.luecke` nur an diesen einen Client; zaehlt nicht mit.
    func lueckenblock(jetzt: Int64 = Posix.jetzt) -> [UInt8] {
        let n = sperre.withLock { naechste }
        let e = Ereignis(id: String(n), typ: .stromLuecke, zeit: Zeitformat.iso(jetzt), daten: [:])
        let json = (try? Protokoll.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Array("id: \(n)\nevent: strom.luecke\ndata: \(json)\n\n".utf8)
    }
}
