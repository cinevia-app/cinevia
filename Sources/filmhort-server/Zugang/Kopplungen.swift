import FilmhortProtokoll
import NIOConcurrencyHelpers

/// Laufende Kopplungen (`/pairing`). Nur im Speicher: eine Anfrage lebt 5 Minuten, ein Neustart
/// verwirft sie. Der Code erscheint im Log des Servers; wer ihn am Geraet eintippt, bekommt ein Token.
final class Kopplungen: Sendable {
    enum Status: String, Sendable { case wartet, gekoppelt, abgelaufen, verworfen }

    struct Vorgang: Sendable, Equatable {
        var id: String
        var code: String
        var geraetName: String
        var geraetArt: String
        var plattform: String
        var client: String
        /// `PairingAnfrage.faehigkeiten` als JSON.
        var faehigkeiten: String? = nil
        var gueltigBis: Int64
        var fehlversuche = 0
        var status = Status.wartet
        /// Adresse, von der die Anfrage kam (Versuchsgrenze), nil = unbekannt.
        var quelle: String? = nil
        /// Am Server freigegeben (Kommandozeile, Web-Oberflaeche): das Geraet bekommt den Code mit `GET /pairing/{id}`
        /// und schickt ihn selbst (Server-Sitzung 86).
        var freigegeben = false

        /// Die letzten vier Zeichen der ID, gross: das Geraet kennt seine ID und zeigt sie, der Server zeigt sie neben
        /// dem Code. Wer am Server freigibt, vergleicht sie (sonst koennte ein fremdes Geraet mit demselben Namen
        /// die Freigabe bekommen).
        var kennung: String { Self.kennung(id) }
        static func kennung(_ id: String) -> String { String(id.suffix(4)).uppercased() }
    }

    enum Freigabe: Equatable {
        case unbekannt
        case beendet(Status)
        case freigegeben(Vorgang)
    }

    enum Bestaetigung: Equatable {
        case unbekannt
        /// Abgelaufen, verworfen oder schon gekoppelt: der Vorgang ist zu Ende.
        case beendet(Status)
        case falsch(uebrig: Int)
        case richtig(Vorgang)
    }

    let gueltigkeit: Int64
    let hoechstensWartend: Int
    let hoechstensVersuche: Int
    /// Wartende je Adresse (Server-Sitzung 51): mehr verdraengen die aeltesten derselben Adresse. Ohne diese Grenze
    /// belegte ein einziges fremdes Geraet im WLAN mit 8 Anfragen alle Plaetze und sperrte das Koppeln fuer alle
    /// anderen 5 Minuten lang; ein Geraet, das das Koppeln neu beginnt, ersetzt so nur seine eigene alte Anfrage.
    let hoechstensJeQuelle: Int
    private let stand = NIOLockedValueBox<[String: Vorgang]>([:])

    init(gueltigkeit: Int64 = 300, hoechstensWartend: Int = 8, hoechstensVersuche: Int = 5, hoechstensJeQuelle: Int = 3) {
        self.gueltigkeit = gueltigkeit
        self.hoechstensWartend = hoechstensWartend
        self.hoechstensVersuche = hoechstensVersuche
        self.hoechstensJeQuelle = hoechstensJeQuelle
    }

    /// Neuer Vorgang mit frischem Code; nil, wenn schon zu viele warten. Warten von `quelle` schon
    /// `hoechstensJeQuelle`, wird deren aelteste verworfen (Status `verworfen`), bevor die Gesamtgrenze zaehlt.
    func anfragen(geraetName: String, geraetArt: String, plattform: String, client: String, faehigkeiten: String? = nil,
                  quelle: String? = nil, jetzt: Int64) throws -> Vorgang? {
        let id = "pair-" + hex(try P256.zufallsBytes(8)).lowercased()
        let code = try Self.zufallscode()
        return stand.withLockedValue { alle in
            Self.aufraeumen(&alle, jetzt: jetzt, gueltigkeit: gueltigkeit)
            if let quelle {
                let eigene = alle.values.filter { $0.status == .wartet && $0.quelle == quelle }
                    .sorted { $0.gueltigBis != $1.gueltigBis ? $0.gueltigBis < $1.gueltigBis : $0.id < $1.id }
                for alt in eigene.prefix(max(0, eigene.count - hoechstensJeQuelle + 1)) { alle[alt.id]?.status = .verworfen }
            }
            guard alle.values.filter({ $0.status == .wartet }).count < hoechstensWartend else { return nil }
            let v = Vorgang(id: id, code: code, geraetName: geraetName, geraetArt: geraetArt, plattform: plattform,
                            client: client, faehigkeiten: faehigkeiten, gueltigBis: jetzt + gueltigkeit, quelle: quelle)
            alle[id] = v
            return v
        }
    }

    func vorgang(_ id: String, jetzt: Int64) -> Vorgang? {
        stand.withLockedValue { alle in
            Self.aufraeumen(&alle, jetzt: jetzt, gueltigkeit: gueltigkeit)
            return alle[id]
        }
    }

    /// Wartende Kopplungen, neueste zuerst (`GET /pairing`, Server-Sitzung 31).
    func wartend(jetzt: Int64) -> [Vorgang] {
        stand.withLockedValue { alle in
            Self.aufraeumen(&alle, jetzt: jetzt, gueltigkeit: gueltigkeit)
            return alle.values.filter { $0.status == .wartet }.sorted { $0.gueltigBis != $1.gueltigBis ? $0.gueltigBis > $1.gueltigBis : $0.id < $1.id }
        }
    }

    /// Gibt eine wartende Kopplung am Server frei (Recht `verwalten` oder Kommandozeile am Server). Den Code bekommt
    /// danach nur, wer die ID kennt, also das Geraet, das gefragt hat; es schickt ihn wie sonst an `/bestaetigen`.
    func freigeben(_ id: String, jetzt: Int64) -> Freigabe {
        stand.withLockedValue { alle in
            Self.aufraeumen(&alle, jetzt: jetzt, gueltigkeit: gueltigkeit)
            guard var v = alle[id] else { return .unbekannt }
            guard v.status == .wartet else { return .beendet(v.status) }
            v.freigegeben = true
            alle[id] = v
            return .freigegeben(v)
        }
    }

    /// Prueft den Code. Nur ein Aufruf kann `richtig` bekommen; danach ist der Vorgang `gekoppelt`.
    func bestaetigen(_ id: String, code: String, jetzt: Int64) -> Bestaetigung {
        stand.withLockedValue { alle in
            Self.aufraeumen(&alle, jetzt: jetzt, gueltigkeit: gueltigkeit)
            guard var v = alle[id] else { return .unbekannt }
            guard v.status == .wartet else { return .beendet(v.status) }
            if Self.gleich(v.code, code) {
                v.status = .gekoppelt
                alle[id] = v
                return .richtig(v)
            }
            v.fehlversuche += 1
            if v.fehlversuche >= hoechstensVersuche { v.status = .verworfen }
            alle[id] = v
            return v.status == .verworfen ? .beendet(.verworfen) : .falsch(uebrig: hoechstensVersuche - v.fehlversuche)
        }
    }

    /// Wartende nach Ablauf als `abgelaufen` markieren; beendete eine Stunde spaeter vergessen.
    private static func aufraeumen(_ alle: inout [String: Vorgang], jetzt: Int64, gueltigkeit: Int64) {
        for (id, var v) in alle {
            if v.status == .wartet, v.gueltigBis <= jetzt { v.status = .abgelaufen; alle[id] = v }
            if v.gueltigBis + 3600 <= jetzt { alle[id] = nil }
        }
    }

    /// Sechs Ziffern, gleichverteilt (Verwerfen statt Modulo-Verzerrung).
    static func zufallscode() throws -> String {
        while true {
            let b = try P256.zufallsBytes(4)
            let z = b.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if z < 4_294_000_000 { return Zeitformat.z(Int(z % 1_000_000), 6) }
        }
    }

    /// Vergleich ohne fruehen Ausstieg.
    static func gleich(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
