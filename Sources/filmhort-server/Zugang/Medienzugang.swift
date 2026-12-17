/// Kurzlebiger, an eine Datei gebundener Zugang fuer Medien-URLs (`?zugang=`, Sicherheitsschema
/// `zugang` in protokoll-3). Damit spielen auch Player ab, die keine eigenen Kopfzeilen setzen.
///
///     z1_<datei>.<token>.<gueltig bis>.<HMAC-SHA256, 16 Bytes hex>
///
/// Ohne Zustand am Server: der Schluessel liegt in `zugang.sqlite` (meta `medien_schluessel`) und
/// ueberlebt einen Neustart. Der Zugang gilt nur fuer `/dateien/{datei}/...` und nur, solange das
/// ausstellende Token gilt und `abspielen` hat; ein Widerruf beendet ihn sofort.
struct Medienzugang: Sendable {
    static let praefix = "z1_"
    /// Standard 6 Stunden (protokoll-3).
    static let dauer: Int64 = 6 * 3600
    let schluessel: [UInt8]

    func ausstellen(datei: Int64, token: Int64, jetzt: Int64, dauer: Int64 = Self.dauer) -> String {
        let inhalt = "\(datei).\(token).\(jetzt + dauer)"
        return Self.praefix + inhalt + "." + signatur(inhalt)
    }

    /// Token-Nummer, wenn `z` fuer `datei` gilt und nicht abgelaufen ist; sonst nil.
    func pruefen(_ z: String, datei: Int64, jetzt: Int64) -> Int64? {
        guard z.hasPrefix(Self.praefix), z.utf8.count < 120 else { return nil }
        let teile = z.dropFirst(Self.praefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard teile.count == 4, let d = Int64(teile[0]), let t = Int64(teile[1]), let bis = Int64(teile[2]) else { return nil }
        let inhalt = "\(teile[0]).\(teile[1]).\(teile[2])"
        guard Self.gleich(Array(signatur(inhalt).utf8), Array(teile[3].utf8)), d == datei, bis > jetzt else { return nil }
        return t
    }

    private func signatur(_ inhalt: String) -> String {
        hex(Array(Self.hmac(schluessel, Array(("filmhort-zugang|" + inhalt).utf8)).prefix(16))).lowercased()
    }

    /// HMAC-SHA256 (RFC 2104).
    static func hmac(_ k: [UInt8], _ nachricht: [UInt8]) -> [UInt8] {
        var key = k.count > 64 ? SHA256.hash(k) : k
        key += [UInt8](repeating: 0, count: 64 - key.count)
        var innen = SHA256(), aussen = SHA256()
        innen.update(key.map { $0 ^ 0x36 })
        innen.update(nachricht)
        aussen.update(key.map { $0 ^ 0x5C })
        aussen.update(innen.finalize())
        return aussen.finalize()
    }

    /// Vergleich in konstanter Zeit.
    static func gleich(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for i in a.indices { d |= a[i] ^ b[i] }
        return d == 0
    }
}
