import Foundation

/// Freigabeliste der Selbstaktualisierung (docs/betrieb.md "Aktualisieren ohne Handarbeit"): JSON unter
/// `aktualisierungKanal`, je Version die Archive der Plattformen mit Groesse, SHA-256 und Ed25519-Signatur.
/// Die Liste selbst ist nicht signiert; signiert ist je Archiv die Nachricht aus `nachricht(...)`, sie bindet
/// Version, Plattform, Pruefsumme und Groesse. Ein Archiv laesst sich so weder umbenennen noch als andere
/// Version ausgeben.
///
/// ```json
/// {"format": 1, "freigaben": [{"version": "0.3.1", "datum": "2026-11-20", "hinweis": "...",
///   "archive": [{"plattform": "linux-aarch64", "url": "https://.../filmhort-0.3.1-linux-aarch64.tar.gz",
///                "sha256": "<64 hex>", "groesse": 51234567, "signatur": "<base64, 64 Bytes>"}]}]}
/// ```
enum Freigabeliste {
    struct Liste: Codable, Equatable {
        var format: Int
        var freigaben: [Eintrag]
    }

    struct Eintrag: Codable, Equatable {
        var version: String
        var datum: String?
        var hinweis: String?
        var archive: [Archiv]
    }

    struct Archiv: Codable, Equatable, Sendable {
        var plattform: String
        var url: String
        var sha256: String
        var groesse: Int
        var signatur: String
    }

    /// Hoechstgroesse der Liste und eines Archivs.
    static let listeHoechstens = 1 << 20
    static let archivHoechstens = 512 << 20

    /// Vertrauenswuerdige Schluessel (Ed25519, oeffentlich). Zwei, damit ein Wechsel ohne Bruch geht: Freigaben
    /// werden mit dem ersten signiert; der zweite liegt getrennt verwahrt bereit. Wechsel: eine Version mit
    /// dem zweiten an erster Stelle und einem neuen zweiten ausliefern (mit dem alten ersten signiert), danach
    /// nur noch mit dem zweiten signieren. Die geheimen Schluessel liegen nicht im Repo (docs/offen.md).
    static let schluessel: [[UInt8]] = Probe.wert("FILMHORT_PROBE_SCHLUESSEL").map { $0.split(separator: ",").compactMap { basis64(String($0)) } } ?? [
        basis64("fEM56OpbDkBuAK4pq9jOuwwS+/b2VcdildiGiDxnFVo=")!,
        basis64("rBDR5Ag5bhkmqQ7UaSjo+jkyXiRQm+EtgXS5haqjXAI=")!,
    ]

    /// Archivname je Plattform: `filmhort-<version>-<plattform>.tar.gz` (scripts/baue-linux.sh).
    static var plattform: String {
        if let p = Probe.wert("FILMHORT_PROBE_PLATTFORM") { return p }
        #if os(Linux)
        let system = "linux"
        #elseif os(macOS)
        let system = "macos"
        #else
        let system = "anderes"
        #endif
        #if arch(arm64)
        return system + "-aarch64"
        #elseif arch(x86_64)
        return system + "-x86_64"
        #else
        return system + "-anderes"
        #endif
    }

    static func nachricht(version: String, plattform: String, sha256: String, groesse: Int) -> [UInt8] {
        // Signierter Text: bleibt beim alten Namen (Server-Sitzung 77), sonst passten vorhandene Signaturen nicht mehr.
        Array("\(Produkt.alteKennung)-freigabe 1\n\(version)\n\(plattform)\n\(sha256.lowercased())\n\(groesse)\n".utf8)
    }

    static func signaturGueltig(_ a: Archiv, version: String, schluessel: [[UInt8]]) -> Bool {
        guard let s = basis64(a.signatur), s.count == 64 else { return false }
        let n = nachricht(version: version, plattform: a.plattform, sha256: a.sha256, groesse: a.groesse)
        return schluessel.contains { Ed25519.pruefe(signatur: s, nachricht: n, schluessel: $0) }
    }

    static func signieren(_ a: inout Archiv, version: String, seed: [UInt8]) {
        let n = nachricht(version: version, plattform: a.plattform, sha256: a.sha256, groesse: a.groesse)
        a.signatur = Data(Ed25519.signiere(n, seed: seed)).base64EncodedString()
    }

    enum Fehler: Error, Equatable { case format(String) }

    /// Liest die Liste und waehlt die hoechste Version ueber `aktuell` mit einem Archiv fuer `plattform`
    /// (Felder geprueft, Signatur noch nicht). `nil`: nichts Neueres.
    static func neueste(_ daten: [UInt8], aktuell: String, plattform: String) throws -> (Eintrag, Archiv)? {
        let l: Liste
        do { l = try JSONDecoder().decode(Liste.self, from: Data(daten)) } catch { throw Fehler.format("kein JSON der Freigabeliste: \(error)") }
        guard l.format == 1 else { throw Fehler.format("Format \(l.format) unbekannt") }
        var beste: (Eintrag, Archiv)?
        for e in l.freigaben where Version.gueltig(e.version) && Version.neuer(e.version, als: aktuell) {
            guard let a = e.archive.first(where: { $0.plattform == plattform }) else { continue }
            if let b = beste, !Version.neuer(e.version, als: b.0.version) { continue }
            guard a.sha256.utf8.count == 64, a.sha256.utf8.allSatisfy(istHex), (1...archivHoechstens).contains(a.groesse),
                  urlGueltig(a.url) else {
                throw Fehler.format("Archiv \(e.version) \(plattform): Felder ungueltig")
            }
            // Was der Server zeigt (`/server`, Web-Client, Log), bleibt kurz und ohne Steuerzeichen.
            var eintrag = e
            eintrag.hinweis = e.hinweis.map(kuerzen)
            eintrag.datum = e.datum.flatMap { datumGueltig($0) ? $0 : nil }
            beste = (eintrag, a)
        }
        return beste
    }

    static func basis64(_ s: String) -> [UInt8]? { Data(base64Encoded: s).map { Array($0) } }

    static let hinweisHoechstens = 500
    static let urlHoechstens = 2048

    private static func istHex(_ c: UInt8) -> Bool { (48...57).contains(c) || (97...102).contains(c) || (65...70).contains(c) }

    /// `http(s)://`, hoechstens 2048 Bytes, nur sichtbares ASCII (keine Leer- und Steuerzeichen).
    static func urlGueltig(_ u: String) -> Bool {
        (u.hasPrefix("https://") || u.hasPrefix("http://")) && u.utf8.count <= urlHoechstens && u.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// `JJJJ-MM-TT`.
    static func datumGueltig(_ d: String) -> Bool {
        let b = Array(d.utf8)
        return b.count == 10 && b[4] == 45 && b[7] == 45 && [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { (48...57).contains(b[$0]) }
    }

    /// Steuerzeichen raus, hoechstens `hinweisHoechstens` Zeichen.
    static func kuerzen(_ s: String) -> String {
        let ohne = String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        return ohne.count > hinweisHoechstens ? String(ohne.prefix(hinweisHoechstens - 1)) + "…" : ohne
    }
}

extension Version {
    /// `1.2.3` oder `1.2.3-rc.1` (SemVer ohne Build-Teil).
    static func gueltig(_ v: String) -> Bool { v.utf8.count <= 64 && teile(v) != nil }

    /// Nur ASCII: Kern aus drei Zahlen ohne fuehrende Null (hoechstens 9 Ziffern), Vorabteil aus Buchstaben und
    /// Ziffern. Kein `+1`, keine Ziffern anderer Schriften: die Version landet in Dateinamen und im `hinweis`-Befehl.
    private static func teile(_ v: String) -> (kern: [Int], vor: [Substring])? {
        guard v.utf8.count <= 64 else { return nil }
        func ziffern(_ t: Substring) -> Bool { !t.isEmpty && t.utf8.count <= 9 && t.utf8.allSatisfy { (48...57).contains($0) } && (t == "0" || t.first != "0") }
        let s = v.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let kt = s[0].split(separator: ".", omittingEmptySubsequences: false)
        guard kt.count == 3, kt.allSatisfy(ziffern) else { return nil }
        let vor = s.count > 1 ? s[1].split(separator: ".", omittingEmptySubsequences: false) : []
        guard s.count == 1 || (!vor.isEmpty && vor.allSatisfy { t in
            !t.isEmpty && t.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
                && (!t.utf8.allSatisfy { (48...57).contains($0) } || ziffern(t))
        }) else { return nil }
        return (kt.map { Int($0)! }, vor)
    }

    /// SemVer-Vorrang: `a > b`? Vorabversionen liegen vor der Version selbst (`0.4.0-rc.1 < 0.4.0`).
    static func neuer(_ a: String, als b: String) -> Bool {
        guard let x = teile(a) else { return false }
        guard let y = teile(b) else { return true }
        if x.kern != y.kern { return x.kern.lexicographicallyPrecedes(y.kern) == false }
        if x.vor.isEmpty || y.vor.isEmpty { return x.vor.isEmpty && !y.vor.isEmpty }
        for (p, q) in zip(x.vor, y.vor) where p != q {
            switch (Int(p), Int(q)) {
            case let (m?, n?): return m > n
            case (nil, _?): return true
            case (_?, nil): return false
            default: return p > q
            }
        }
        return x.vor.count > y.vor.count
    }
}
