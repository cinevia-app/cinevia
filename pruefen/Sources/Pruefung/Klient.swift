import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Security)
import Security
#endif

/// Eine Anfrage, wie sie im Bericht steht.
public struct Austausch: Codable, Sendable {
    public var methode: String
    public var pfad: String
    public var status: Int?
    public var ms: Int
    public var fehler: String?
}

public struct Antwort: Sendable {
    public var status: Int
    /// Namen klein geschrieben.
    public var kopf: [String: String]
    public var daten: Data

    public func kopfzeile(_ name: String) -> String? { kopf[name.lowercased()] }
    public var inhaltstyp: String { (kopfzeile("content-type") ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "" }
    public var text: String { String(decoding: daten, as: UTF8.self) }
}

public struct KlientFehler: Error, CustomStringConvertible {
    public var description: String
}

/// HTTP ueber URLSession. Zeichnet jede Anfrage auf und merkt sich den SPKI-Fingerabdruck des
/// Zertifikats, das der Server bei TLS zeigt.
public final class Klient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public let basis: URL
    /// Selbst signierte Zertifikate annehmen (zum Pruefen; der Fingerabdruck wird trotzdem verglichen).
    public let unsicher: Bool
    /// Erwarteter SPKI-Fingerabdruck (Base64). Mit Pin wird nur dieses Zertifikat angenommen.
    public let pin: String?
    private let sperre = NSLock()
    private var protokollListe: [Austausch] = []
    private var gesehenerSchluessel: String?
    private var abgewartet = 0
    /// Fest statt der Sprachen des Rechners (URLSession setzt sonst die System-Sprachen): Anfragen ohne `sprache` liefern
    /// dann ueberall dieselbe Textsprache, die Vorgabe des Servers ohne Kopfzeile (GitHub-CI en, Entwickler-Mac de: S47/S48
    /// sahen englische Genres). Ein eigener Kopf je Anfrage hat Vorrang.
    static let sprache = "de"
    private lazy var sitzung: URLSession = {
        let k = URLSessionConfiguration.ephemeral
        k.urlCache = nil
        k.requestCachePolicy = .reloadIgnoringLocalCacheData
        k.timeoutIntervalForRequest = 30
        k.httpAdditionalHeaders = ["User-Agent": "protokoll-pruefen/0.1", "Accept-Language": Self.sprache]
        return URLSession(configuration: k, delegate: self, delegateQueue: nil)
    }()
    private let stromDelegat = StromDelegat()
    /// Eigene Sitzung fuer Ereignisstroeme (Datentask mit Delegat, lange Zeitgrenze).
    private lazy var stromSitzung: URLSession = {
        let k = URLSessionConfiguration.ephemeral
        k.urlCache = nil
        k.requestCachePolicy = .reloadIgnoringLocalCacheData
        k.timeoutIntervalForRequest = 600
        k.httpAdditionalHeaders = ["User-Agent": "protokoll-pruefen/0.1", "Accept-Language": Self.sprache]
        stromDelegat.klient = self
        return URLSession(configuration: k, delegate: stromDelegat, delegateQueue: nil)
    }()

    /// `url`: Server ohne Praefix (`http://127.0.0.1:8443`) oder mit `/api/v1`.
    public init(url: URL, unsicher: Bool = false, pin: String? = nil) {
        var u = url.absoluteString
        while u.hasSuffix("/") { u.removeLast() }
        if !u.hasSuffix("/api/v1") { u += "/api/v1" }
        self.basis = URL(string: u)!
        self.unsicher = unsicher
        self.pin = pin
        #if canImport(FoundationNetworking)
        // FoundationNetworking (libcurl) fragt den Delegaten nicht nach dem Zertifikat; selbst
        // signierte Zertifikate nimmt es nur ueber diese Umgebungsvariable an. Den SPKI-Hash sieht
        // die Pruefung unter Linux nicht (S03 uebersprungen), `--pin` geht nur unter macOS.
        if unsicher { setenv("URLSessionCertificateAuthorityInfoFile", "INSECURE_SSL_NO_VERIFY", 1) }
        #endif
    }

    /// Ob diese Plattform das Zertifikat des Servers zeigt (SPKI fuer S03 und `--pin`).
    public static var siehtZertifikat: Bool {
        #if canImport(Security)
        true
        #else
        false
        #endif
    }

    public var aufgezeichnet: [Austausch] { sperre.withLock { protokollListe } }
    public var spkiFingerabdruck: String? { sperre.withLock { gesehenerSchluessel } }
    public var istTLS: Bool { basis.scheme == "https" }

    /// Anfrage an `basis + pfad`. `hoechstens`: so viele Bytes des Koerpers lesen, dann abbrechen
    /// (fuer grosse Dateien); nil liest alles.
    public func anfrage(_ methode: String, _ pfad: String, kopf: [String: String] = [:], json: Data? = nil,
                        token: String? = nil, hoechstens: Int? = nil, wiederholen: Bool = true) async throws -> Antwort {
        // Anfragegrenze (openapi, Konventionen): `429 zu_viele_anfragen` mit `Retry-After` abwarten
        // und wiederholen, wie es ein Client tun soll; hoechstens dreimal, je bis 10 s. S55 prueft
        // die Grenze selbst und wiederholt nicht. Die Kopplung ohne Token (`/pairing...`) auch nicht: dort gehoert
        // `429` zum Ablauf. Mit Token ist `GET /pairing` eine Anfrage wie jede andere (S64 fiel sonst je nach Takt mit
        // "Status 429 statt 200", wenn die Grenze nach S63 genau diese Anfrage traf; Server-Sitzung 57).
        var a = try await anfrageEinmal(methode, pfad, kopf: kopf, json: json, token: token, hoechstens: hoechstens)
        var versuch = 0
        while wiederholen, a.status == 429, versuch < 3, !(pfad.hasPrefix("/pairing") && token == nil) {
            let s = min(10, max(1, Int(a.kopfzeile("retry-after") ?? "") ?? 1))
            sperre.withLock { abgewartet += 1 }
            try? await Task.sleep(for: .seconds(s))
            versuch += 1
            a = try await anfrageEinmal(methode, pfad, kopf: kopf, json: json, token: token, hoechstens: hoechstens)
        }
        return a
    }

    /// So oft hat der Klient nach `429` gewartet und wiederholt (Bericht, Hinweis in S55).
    public var abgewartet429: Int { sperre.withLock { abgewartet } }

    func anfrageEinmal(_ methode: String, _ pfad: String, kopf: [String: String], json: Data?,
                       token: String?, hoechstens: Int?) async throws -> Antwort {
        guard let url = URL(string: basis.absoluteString + pfad) else { throw KlientFehler(description: "URL unlesbar: \(pfad)") }
        var r = URLRequest(url: url)
        r.httpMethod = methode
        for (n, w) in kopf { r.setValue(w, forHTTPHeaderField: n) }
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            r.httpBody = json
            // ein anderer Typ im Kopf gilt (S76: text/vtt an /auftraege/{id}/ergebnis)
            if !kopf.keys.contains(where: { $0.lowercased() == "content-type" }) { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        let start = Date()
        func merke(_ status: Int?, _ fehler: String?) {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            sperre.withLock { protokollListe.append(Austausch(methode: methode, pfad: pfad, status: status, ms: ms, fehler: fehler)) }
        }
        do {
            let (daten, antwort): (Data, URLResponse)
            if let hoechstens {
                (daten, antwort) = try await begrenzt(r, hoechstens)
            } else {
                (daten, antwort) = try await sitzung.data(for: r)
            }
            guard let h = antwort as? HTTPURLResponse else { throw KlientFehler(description: "keine HTTP-Antwort") }
            var k: [String: String] = [:]
            for (n, w) in h.allHeaderFields { k["\(n)".lowercased()] = "\(w)" }
            merke(h.statusCode, nil)
            return Antwort(status: h.statusCode, kopf: k, daten: daten)
        } catch {
            merke(nil, "\(error.localizedDescription)")
            throw KlientFehler(description: "\(methode) \(pfad): \(error.localizedDescription)")
        }
    }

    /// Liest den Koerper nur bis `hoechstens` Bytes und bricht dann ab (Fehlerantworten ab Status 300
    /// bis 64 KiB, fuer Problem Details). Ueber den Datentask mit Delegat wie beim Ereignisstrom, nicht
    /// `URLSession.bytes`: das fehlt in FoundationNetworking, und ein `200` mit der ganzen Datei
    /// (S22) laege sonst ganz im Speicher.
    func begrenzt(_ r: URLRequest, _ hoechstens: Int) async throws -> (Data, URLResponse) {
        let s = Ereignisstrom(roh: true)
        let t = stromSitzung.dataTask(with: r)
        s.aufgabe = t
        stromDelegat.melde(s, fuer: t)
        t.resume()
        defer { t.cancel() }
        await s.warteAufKopf(30)
        guard let a = t.response else {
            throw s.fehler ?? KlientFehler(description: "keine Antwort in 30 s")
        }
        let status = (a as? HTTPURLResponse)?.statusCode ?? 0
        let grenze = status >= 300 ? 65_536 : hoechstens
        let schluss = Date().addingTimeInterval(30)
        while grenze > 0, s.rohLaenge < grenze, !s.istBeendet, Date() < schluss {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return (s.rohDaten.prefix(grenze), a)
    }

    /// Ereignisstrom oeffnen; kehrt zurueck, sobald die Kopfzeilen da sind (hoechstens 10 s).
    /// `kopf`: z. B. `Last-Event-ID`. Der Strom bleibt offen bis `schliesse()`.
    public func oeffne(_ pfad: String, token: String?, kopf: [String: String] = [:]) async throws -> Ereignisstrom {
        guard let url = URL(string: basis.absoluteString + pfad) else { throw KlientFehler(description: "URL unlesbar: \(pfad)") }
        var r = URLRequest(url: url)
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (n, w) in kopf { r.setValue(w, forHTTPHeaderField: n) }
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let start = Date()
        let s = Ereignisstrom()
        let t = stromSitzung.dataTask(with: r)
        s.aufgabe = t
        stromDelegat.melde(s, fuer: t)
        t.resume()
        await s.warteAufKopf(10)
        let status = s.status
        sperre.withLock {
            protokollListe.append(Austausch(methode: "GET", pfad: pfad + (kopf["Last-Event-ID"].map { " (Last-Event-ID \($0))" } ?? ""),
                                            status: status == 0 ? nil : status, ms: Int(Date().timeIntervalSince(start) * 1000),
                                            fehler: status == 0 ? "keine Antwort in 10 s" : nil))
        }
        return s
    }

    /// Ereignisstrom oeffnen und Zeilen lesen, bis `bis` true liefert oder die Zeit um ist.
    /// Ergebnis: Status, Content-Type und gelesene Zeilen.
    public func ereignisse(_ pfad: String, token: String?, sekunden: Double,
                           bis: @escaping @Sendable ([String]) -> Bool) async throws -> (Int, String, [String]) {
        let s = try await oeffne(pfad, token: token)
        defer { s.schliesse() }
        guard s.status == 200 else { return (s.status, s.inhaltstyp, []) }
        let schluss = Date().addingTimeInterval(sekunden)
        while Date() < schluss, !bis(s.zeilen), !s.istBeendet {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return (s.status, s.inhaltstyp, s.zeilen)
    }

    // MARK: TLS

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        #if canImport(Security)
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let spki = Self.spki(trust)
        sperre.withLock { gesehenerSchluessel = spki }
        if let pin {
            return pin == spki ? completionHandler(.useCredential, URLCredential(trust: trust)) : completionHandler(.cancelAuthenticationChallenge, nil)
        }
        if unsicher { return completionHandler(.useCredential, URLCredential(trust: trust)) }
        completionHandler(.performDefaultHandling, nil)
        #else
        completionHandler(.performDefaultHandling, nil)
        #endif
    }

    #if canImport(Security) && canImport(CryptoKit)
    /// SHA-256 des SubjectPublicKeyInfo des Blatt-Zertifikats, Base64 (wie `curl --pinnedpubkey`).
    /// Bestimmt fuer P-256 und P-384 (der Server erzeugt P-256); sonst nil.
    static func spki(_ trust: SecTrust) -> String? {
        guard let kette = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let blatt = kette.first,
              let schluessel = SecCertificateCopyKey(blatt),
              let attribute = SecKeyCopyAttributes(schluessel) as? [String: Any],
              let roh = SecKeyCopyExternalRepresentation(schluessel, nil) as Data? else { return nil }
        let typ = attribute[kSecAttrKeyType as String] as? String
        let bits = attribute[kSecAttrKeySizeInBits as String] as? Int
        guard typ == (kSecAttrKeyTypeECSECPrimeRandom as String) else { return nil }
        let kopf: [UInt8]
        switch bits {
        case 256: kopf = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                          0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]
        case 384: kopf = [0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                          0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00]
        default: return nil
        }
        return Data(SHA256.hash(data: Data(kopf) + roh)).base64EncodedString()
    }
    #elseif canImport(Security)
    static func spki(_ trust: SecTrust) -> String? { nil }
    #endif
}

final class Zeilensammler: @unchecked Sendable {
    private let sperre = NSLock()
    private var zeilen: [String] = []
    func dazu(_ z: String, _ bis: ([String]) -> Bool) -> Bool {
        sperre.withLock {
            zeilen.append(z)
            return bis(zeilen)
        }
    }
    var alle: [String] { sperre.withLock { zeilen } }
}
