import FilmhortProtokoll
import NIOConcurrencyHelpers

/// Was der Server von gesteuerten Geraeten im Speicher haelt: den zuletzt gemeldeten
/// Wiedergabezustand (`PUT /geraete/{id}/zustand`) und die Nummern der Befehle. Ein Neustart
/// verwirft beides; die Geraete melden ihren Zustand beim naechsten Wechsel neu.
final class Steuerung: Sendable {
    private struct Stand {
        var zustaende: [Int64: Wiedergabezustand] = [:]
        var naechsterBefehl: UInt64
    }

    private let stand: NIOLockedValueBox<Stand>

    /// Befehls-IDs beginnen bei der Startzeit in Millisekunden, damit sie ueber Neustarts eindeutig bleiben.
    init(start: Int64 = Posix.jetzt) {
        stand = NIOLockedValueBox(Stand(naechsterBefehl: UInt64(max(0, start)) * 1000))
    }

    func zustand(_ geraet: Int64) -> Wiedergabezustand? { stand.withLockedValue { $0.zustaende[geraet] } }

    func melden(_ geraet: Int64, _ z: Wiedergabezustand) { stand.withLockedValue { $0.zustaende[geraet] = z } }

    func vergessen(_ geraet: Int64) { stand.withLockedValue { _ = $0.zustaende.removeValue(forKey: geraet) } }

    func neueBefehlsId() -> String {
        stand.withLockedValue { s in
            s.naechsterBefehl += 1
            return "bef-\(s.naechsterBefehl)"
        }
    }
}
