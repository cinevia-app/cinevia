import FilmhortProtokoll
import Foundation
import Logging
import NIOSSL
import Testing
@testable import filmhort_server

/// Freigabeliste hinter eigenem Zertifikat (Server-Sitzung 53, Auftrag 47 Punkt 3): Vertrauen nur fuer den Kanal, per
/// Fingerabdruck (Konfiguration oder Web-Client) oder CA-Datei; Fehler mit Code, Fingerabdruck und naechstem Schritt.
/// Alles mit Wegwerf-Zertifikaten gegen einen Kleinserver auf 127.0.0.1.
@Suite("Kanalvertrauen: Freigabeliste hinter eigenem Zertifikat", .timeLimit(.minutes(3)))
struct KanalvertrauenTests {
    typealias A = AktualisierungTests
    static let logger = Logger(label: "test.kanalvertrauen")

    /// Wegwerf-Zertifikat (selbst signiert, Namen `name`, `name.local`, `localhost`, 127.0.0.1) und Kleinserver damit.
    static func kanal(_ v: String, _ name: String = "kanal", ca: Bool = false) async throws -> (Zertifikat.Material, Kleinserver, String) {
        let ordner = v + "/tls-" + name
        var m = try Zertifikat.laden(verzeichnis: ordner, zertifikat: nil, schluessel: nil, rechnername: name)
        if ca {   // wie `openssl req -x509`: selbst signiert mit CA:TRUE (taugt als Wurzel in einer CA-Datei)
            let d = try #require(Zertifikat.ausSEC1(try Zertifikat.liesText(ordner + "/schluessel.pem")))
            let der = try Zertifikat.erzeuge(schluessel: P256.Schluessel(privat: d), rechnername: name, ca: true)
            try Zertifikat.schreibe(Zertifikat.pem("CERTIFICATE", der), nach: ordner + "/zertifikat.pem", rechte: 0o644)
            m = try Zertifikat.material(zertifikatPfad: ordner + "/zertifikat.pem", schluesselPfad: ordner + "/schluessel.pem", neu: false)
        }
        let s = try await Kleinserver.starten(tls: try Server.tlsKontext(m))
        s.antworten.withLockedValue { $0["/liste.json"] = .init(koerper: A.liste([])) }
        return (m, s, ordner + "/zertifikat.pem")
    }

    static func aktualisierer(_ s: Kleinserver, _ v: String, _ anpassen: (inout Aktualisierer.Umgebung) -> Void = { _ in }) -> Aktualisierer {
        var u = Aktualisierer.Umgebung(kanal: s.url + "/liste.json", ordner: v + "/aktualisierung", version: "0.3.0",
                                       schluessel: [A.schluessel], programm: "", webOrdner: nil)
        u.helferUnit = v + "/keine.path"
        anpassen(&u)
        return Aktualisierer(u, logger: logger)
    }

    /// Ohne Vertrauen: wie bisher `kanal_nicht_erreichbar`, aber mit Code, Fingerabdruck und Weg statt nur handshakeFailed.
    @Test func ohneVertrauenCodeMitFingerabdruckUndWeg() async throws {
        try await mitTempVerzeichnis { v in
            let (m, s, _) = try await Self.kanal(v)
            defer { Task { await s.stoppen() } }
            let a = Self.aktualisierer(s, v)
            let st = await a.pruefen()
            #expect(st.grund == .kanalNichtErreichbar)
            #expect(st.detailCode == "kanal_zertifikat_unbekannt")
            #expect(st.detailWerte?["fingerabdruck"] == .text(m.schluesselKennung))
            #expect(st.detailWerte?["rechner"] == .text("127.0.0.1:\(s.kanal.localAddress!.port!)"))
            #expect(st.detail?.contains("Web-Client") == true && st.detail?.contains("aktualisierungKanalFingerabdruck") == true)
            #expect(st.kanalVertrauen == Kanalvertrauen.systemStand)
            #expect(s.abrufe.withLockedValue { $0 }.isEmpty, "ohne Vertrauen kein einziger Abruf")
            // Zertifikat ansehen: genau das, was der Server sonst zeigt (Schluessel-Kennung und Fingerabdruck des Zertifikats)
            let z = try await Kanalvertrauen.lesen(a.umgebung.kanal, vertrauen: nil)
            #expect(z.fingerabdruck == m.schluesselKennung)
            #expect(z.zertifikatSha256 == m.fingerabdruck)
            #expect(z.selbstSigniert && !z.systemVertraut && !z.vertraut)
            #expect(z.betreff?.contains("kanal") == true)
        }
    }

    /// Fingerabdruck vom Web-Client: gilt fuer genau diese Kanaladresse, liest die Liste, Signatur bleibt Pflicht;
    /// ein anderer Rechner/Port (etwa Archive anderswo) bekommt es nicht.
    @Test func fingerabdruckGiltNurFuerDenKanal() async throws {
        try await mitTempVerzeichnis { v in
            let (m, s, _) = try await Self.kanal(v)
            let (_, fremd, _) = try await Self.kanal(v, "fremd")
            defer { Task { await s.stoppen(); await fremd.stoppen() } }
            let a = Self.aktualisierer(s, v)
            try Kanalvertrauen.speichern(.init(kanal: a.umgebung.kanal, fingerabdruck: m.schluesselKennung, gesetztAm: "2026-11-12T06:00:00Z", von: "tok-1"),
                                         ordner: a.umgebung.ordner)
            let vt = try #require(a.kanalvertrauen)
            #expect(vt.quelle == .web && vt.fingerabdruck == m.schluesselKennung)
            let st = await a.pruefen()
            #expect(st.grund == nil && st.detailCode == nil && st.zuletztGeprueft != nil)
            #expect(st.kanalVertrauen?.art == "fingerabdruck" && st.kanalVertrauen?.quelle == "web")
            #expect(s.abrufe.withLockedValue { $0 } == ["/liste.json"])
            // anderer Port, gleicher Rechner: Vertrauen gilt nicht
            await #expect(throws: (any Error).self) { _ = try await Abruf.holen(fremd.url + "/liste.json", vertrauen: vt) }
            #expect(fremd.abrufe.withLockedValue { $0 }.isEmpty)
            // andere Kanaladresse (der Mensch hat einen anderen Kanal gesehen): gespeichertes Vertrauen gilt nicht
            #expect(Kanalvertrauen.fuer(kanal: s.url + "/andere.json", fingerabdruck: "", caDatei: "", ordner: a.umgebung.ordner) == nil)
            let z = try await Kanalvertrauen.lesen(a.umgebung.kanal, vertrauen: vt)
            #expect(z.vertraut && !z.systemVertraut)
        }
    }

    /// Vorgabe-Kanal (Owner 13.11.2026, Server-Sitzung 59): festgenagelter Schluessel fuer genau die Vorgabe-Adresse, ohne
    /// Konfiguration; Browser und Konfiguration gehen vor, PUT bleibt erlaubt, nach DELETE gilt wieder die Vorgabe.
    @Test func vorgabeKanalMitFestgenageltemSchluessel() async throws {
        // Seit Server-Sitzung 77: Vorgabe-Kanal auf GitHub, ohne eingebauten Fingerabdruck (Wurzeln des Systems)
        #expect(Konfiguration().aktualisierungKanal == Produkt.aktualisierungKanal)
        #expect(Produkt.aktualisierungKanal.hasPrefix("https://github.com/cinevia-app/") && Kanalvertrauen.vorgaben.isEmpty)
        #expect(Kanalvertrauen.fuer(kanal: Produkt.aktualisierungKanal, fingerabdruck: "", caDatei: "", ordner: "/gibt/es/nicht") == nil)
        // eine festgenagelte Vorgabe gilt nur fuer genau ihre Adresse
        let f = Base64.kodiere([UInt8](repeating: 3, count: 32))
        let eingebaut = try #require(Kanalvertrauen.fuer(kanal: "https://gitlab.example:43001/a/freigaben.json", fingerabdruck: "", caDatei: "",
                                                        ordner: "/gibt/es/nicht", vorgaben: ["https://gitlab.example:43001/a/freigaben.json": f]))
        #expect(eingebaut.quelle == .vorgabe && eingebaut.fingerabdruck == f && eingebaut.rechner == "gitlab.example" && eingebaut.port == 43001)
        #expect(Kanalvertrauen.fuer(kanal: "https://gitlab.example:43001/anderes/freigaben.json", fingerabdruck: "", caDatei: "", ordner: "/gibt/es/nicht",
                                    vorgaben: ["https://gitlab.example:43001/a/freigaben.json": f]) == nil)
        try await mitTempVerzeichnis { v in
            let (m, s, _) = try await Self.kanal(v)
            defer { Task { await s.stoppen() } }
            let a = Self.aktualisierer(s, v) { $0.kanalVorgaben = [$0.kanal: m.schluesselKennung] }
            #expect(a.kanalvertrauen?.quelle == .vorgabe)
            let st = await a.pruefen()
            #expect(st.grund == nil && st.detailCode == nil && st.kanalVertrauen?.quelle == "vorgabe")
            #expect(s.abrufe.withLockedValue { $0 } == ["/liste.json"])
            // Konfiguration geht vor
            let k = Self.aktualisierer(s, v) { $0.kanalVorgaben = [$0.kanal: m.schluesselKennung]; $0.kanalFingerabdruck = m.schluesselKennung }
            #expect(k.kanalvertrauen?.quelle == .konfiguration)
            // gewechselter Schluessel gegen die Vorgabe: derselbe Code wie sonst, mit dem erwarteten Wert
            let anderer = Base64.kodiere([UInt8](repeating: 9, count: 32))
            let w = Self.aktualisierer(s, v) { $0.kanalVorgaben = [$0.kanal: anderer] }
            let sw = await w.pruefen()
            #expect(sw.detailCode == "kanal_zertifikat_gewechselt" && sw.detailWerte?["erwartet"] == .text(anderer))
            // der Browser geht vor (ein Mensch bestaetigt nach dem Wechsel neu), danach DELETE: wieder die Vorgabe
            try Kanalvertrauen.speichern(.init(kanal: w.umgebung.kanal, fingerabdruck: m.schluesselKennung, gesetztAm: "2026-11-13T06:00:00Z", von: "tok-1"),
                                         ordner: w.umgebung.ordner)
            #expect(w.kanalvertrauen?.quelle == .web)
            Kanalvertrauen.entfernen(ordner: w.umgebung.ordner)
            #expect(w.kanalvertrauen?.quelle == .vorgabe)
        }
    }

    /// Bestaetigter Schluessel, Kanal zeigt einen anderen: eigener Code mit beiden Fingerabdruecken, kein Abruf.
    @Test func gewechselterSchluessel() async throws {
        try await mitTempVerzeichnis { v in
            let (m, s, _) = try await Self.kanal(v)
            defer { Task { await s.stoppen() } }
            let anderer = Base64.kodiere([UInt8](repeating: 7, count: 32))
            let a = Self.aktualisierer(s, v) { $0.kanalFingerabdruck = anderer }
            #expect(a.kanalvertrauen?.quelle == .konfiguration)
            let st = await a.pruefen()
            #expect(st.detailCode == "kanal_zertifikat_gewechselt")
            #expect(st.detailWerte?["erwartet"] == .text(anderer) && st.detailWerte?["fingerabdruck"] == .text(m.schluesselKennung))
            #expect(st.detail?.contains("sonst nichts tun") == true)
            #expect(s.abrufe.withLockedValue { $0 }.isEmpty)
        }
    }

    /// CA-Datei nur fuer den Kanal (hier ein selbst signiertes CA-Zertifikat wie von `openssl req -x509`): volle Pruefung
    /// mit Namen (127.0.0.1 steht im Zertifikat); ein Blatt ohne CA:TRUE taugt nicht als Wurzel; fehlt die Datei, eigener Code.
    @Test func caDatei() async throws {
        try await mitTempVerzeichnis { v in
            let (_, s, pem) = try await Self.kanal(v, ca: true)
            defer { Task { await s.stoppen() } }
            let a = Self.aktualisierer(s, v) { $0.kanalCA = pem }
            let st = await a.pruefen()
            #expect(st.grund == nil && st.kanalVertrauen?.art == "ca_datei" && st.kanalVertrauen?.caDatei == pem, "\(st.detail ?? "")")
            let b = Self.aktualisierer(s, v + "/b") { $0.kanalCA = v + "/fehlt.pem" }
            let sb = await b.pruefen()
            #expect(sb.detailCode == "kanal_ca_datei_fehlt" && sb.grund == .kanalNichtErreichbar)
        }
    }

    @Test func konfigurationPrueftFingerabdruckUndPfad() throws {
        var k = Konfiguration()
        k.aktualisierungKanalFingerabdruck = "zu-kurz"
        #expect(throws: KonfigurationsFehler.self) { try k.pruefen() }
        k.aktualisierungKanalFingerabdruck = Base64.kodiere([UInt8](repeating: 1, count: 32))
        #expect(throws: Never.self) { try k.pruefen() }
        k.aktualisierungKanalCA = "relativ.pem"
        #expect(throws: KonfigurationsFehler.self) { try k.pruefen() }
        #expect(Kanalvertrauen.gueltigerFingerabdruck("rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ="))
        #expect(!Kanalvertrauen.gueltigerFingerabdruck("43:BE:AF:58"))
    }

    /// Ueber die API wie der Web-Client: Zertifikat ansehen, Fingerabdruck bestaetigen (nur der gesehene), Stand mit
    /// `kanal_vertrauen`, Entfernen; nur mit `verwalten`.
    @Test func ueberDieAPI() async throws {
        try await mitTempVerzeichnis { tv in
            let (m, s, _) = try await Self.kanal(tv)
            defer { Task { await s.stoppen() } }
            try await HTTPTests.mitServer(anpassen: { d, v in d.aktualisierer = Self.aktualisierer(s, v) }) { u in
                let z = try JSON.dekodieren(KanalZertifikat.self, try await HTTPTests.curl(u, "/api/v1/aktualisierung/kanal/zertifikat").koerper)
                #expect(z.fingerabdruck == m.schluesselKennung && !z.vertraut)
                func put(_ f: String) async throws -> HTTPTests.Antwort {
                    try await HTTPTests.curl(u, "/api/v1/aktualisierung/kanal/vertrauen", ["-X", "PUT", "-H", "content-type: application/json", "-d", "{\"fingerabdruck\": \"\(f)\"}"])
                }
                let falsch = try await put(Base64.kodiere([UInt8](repeating: 9, count: 32)))
                #expect(falsch.status == 409 && String(decoding: falsch.koerper, as: UTF8.self).contains("kanal_fingerabdruck_passt_nicht"))
                #expect(try await put("kein-fingerabdruck").status == 400)
                let gut = try await put(m.schluesselKennung)
                #expect(gut.status == 200)
                let st = try JSON.dekodieren(Aktualisierung.self, gut.koerper)
                #expect(st.grund == nil && st.kanalVertrauen?.art == "fingerabdruck" && st.kanalVertrauen?.quelle == "web")
                let weg = try await HTTPTests.curl(u, "/api/v1/aktualisierung/kanal/vertrauen", ["-X", "DELETE"])
                let nachher = try JSON.dekodieren(Aktualisierung.self, weg.koerper)
                #expect(weg.status == 200 && nachher.kanalVertrauen?.art == "system")
            }
        }
    }
}
