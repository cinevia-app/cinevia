import FilmhortProtokoll
import Foundation

/// Weg `selbst` der Selbstaktualisierung: Archiv entpacken, Binaries gegen ihre `.sha256` pruefen, die neue
/// Fassung proben (`--version`), dann Server, Umwandler (wenn er neben dem Server liegt) und Web-Client
/// tauschen. Das Vorige bleibt als `.alt` liegen; scheitert ein Schritt oder die Probe danach, kommt alles
/// zurueck. Blockierend (Prozesse, Dateien); `Aktualisierer` ruft es ausserhalb des kooperativen Pools.
struct Selbsttausch {
    struct Fehler: Error {
        var grund: AktualisierungGrund
        var text: String
    }

    let umgebung: Aktualisierer.Umgebung
    let ziel: String
    let plattform: String
    let archiv: String

    private var entpackt: String { umgebung.ordner + "/entpackt" }

    func ausfuehren() throws {
        let fm = FileManager.default
        try? fm.removeItem(atPath: entpackt)
        try Posix.ordnerAnlegen(entpackt)
        defer { try? fm.removeItem(atPath: entpackt) }
        guard let tar = ["/usr/bin/tar", "/bin/tar"].first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw Fehler(grund: .einspielenNichtMoeglich, text: "tar fehlt")
        }
        let t = try Aktualisierer.ausfuehren(tar, ["-xzf", archiv, "-C", entpackt], zeitlimit: 300)
        guard t.status == 0 else { throw Fehler(grund: .freigabeUngueltig, text: "Archiv laesst sich nicht entpacken: \(t.ausgabe.suffix(300))") }
        // Das Archiv ist signiert; trotzdem nichts tauschen, was ueber einen Link oder eine Sonderdatei woandershin zeigt.
        if let fremd = Self.unerlaubt(unter: entpackt).first {
            throw Fehler(grund: .freigabeUngueltig, text: "Archiv enthaelt \(fremd) (Link oder Sonderdatei)")
        }
        // Archive vor der Umbenennung (Server-Sitzung 77) heissen filmhort-<version>-<plattform> mit filmhort-server-... darin
        let k = [Produkt.kennung, Produkt.alteKennung].first { fm.fileExists(atPath: entpackt + "/\($0)-\(ziel)-\(plattform)") } ?? Produkt.kennung
        let oben = entpackt + "/\(k)-\(ziel)-\(plattform)"
        let server = oben + "/\(k)-server-\(plattform)"
        guard fm.fileExists(atPath: server) else { throw Fehler(grund: .freigabeUngueltig, text: "Archiv ohne \(Posix.dateiname(server))") }
        try pruefsumme(server)
        let umwandlerNeu = oben + "/\(k)-umwandler-\(plattform)"
        if fm.fileExists(atPath: umwandlerNeu) { try pruefsumme(umwandlerNeu) }
        try probe(server, als: "neue")

        let ordner = Posix.elternordner(umgebung.programm)
        var getauscht: [(ziel: String, alt: String)] = []
        func zurueck() {
            for g in getauscht.reversed() {
                try? fm.removeItem(atPath: g.ziel)
                _ = rename(g.alt, g.ziel)
            }
        }
        do {
            try tausche(server, nach: umgebung.programm, &getauscht)
            // Neben dem Server: cinevia-umwandler, auf einem noch nicht umgezogenen Rechner filmhort-umwandler
            let umwandler = [Produkt.kennung, Produkt.alteKennung].map { ordner + "/\($0)-umwandler" }
                .first { fm.fileExists(atPath: $0) } ?? ordner + "/\(Produkt.kennung)-umwandler"
            if fm.fileExists(atPath: umwandlerNeu), fm.fileExists(atPath: umwandler), Posix.beschreibbar(umwandler) {
                try tausche(umwandlerNeu, nach: umwandler, &getauscht)
            }
            if let w = umgebung.webOrdner, fm.fileExists(atPath: oben + "/web"),
               Posix.beschreibbar(Posix.elternordner(w)) {
                try tausche(oben + "/web", nach: w, &getauscht)
            }
            try probe(umgebung.programm, als: "eingesetzte")
        } catch let f as Fehler {
            zurueck()
            throw f
        } catch {
            zurueck()
            throw Fehler(grund: .einspielenFehlgeschlagen, text: "\(error)")
        }
    }

    /// Eintraege unter `wurzel`, die weder Ordner noch regulaere Datei sind (ohne Links zu folgen), relativ.
    static func unerlaubt(unter wurzel: String, _ rel: String = "") -> [String] {
        var r: [String] = []
        for name in Posix.eintraege(rel.isEmpty ? wurzel : wurzel + "/" + rel) {
            let n = rel.isEmpty ? name : rel + "/" + name
            guard let i = Posix.info(wurzel + "/" + n, folgeLinks: false) else { r.append(n); continue }
            if i.istVerzeichnis { r += unerlaubt(unter: wurzel, n) } else if !i.istDatei { r.append(n) }
        }
        return r
    }

    /// `<datei>.sha256` im Archiv (`<hex>  <name>`, scripts/baue-linux.sh).
    private func pruefsumme(_ datei: String) throws {
        let name = Posix.dateiname(datei)
        guard let b = Posix.lesen(datei + ".sha256", hoechstens: 4096),
              let erwartet = String(decoding: b, as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map({ $0.lowercased() }) else {
            throw Fehler(grund: .freigabeUngueltig, text: "\(name).sha256 fehlt im Archiv")
        }
        var s = SHA256()
        guard let fh = FileHandle(forReadingAtPath: datei) else { throw Fehler(grund: .freigabeUngueltig, text: "\(name) nicht lesbar") }
        defer { try? fh.close() }
        while let d = try? fh.read(upToCount: 1 << 20), !d.isEmpty { s.update(Array(d)) }
        let erhalten = hex(s.finalize()).lowercased()
        guard erhalten == erwartet else {
            throw Fehler(grund: .pruefsummeFalsch, text: Meldung("pruefsumme_falsch", ["erwartet": .text("\(erwartet) (\(name))"), "erhalten": .text(erhalten)]).text)
        }
    }

    /// Die Fassung muss starten und `ziel` melden.
    private func probe(_ programm: String, als: String) throws {
        let ergebnis: (status: Int32, ausgabe: String)
        do { ergebnis = try Aktualisierer.ausfuehren(programm, ["--version"], zeitlimit: 30) } catch {
            throw Fehler(grund: .neueFassungStartetNicht, text: "\(als) Fassung: \(error)")
        }
        guard ergebnis.status == 0, ergebnis.ausgabe.ohneRand(" \t\n\r") == ziel else {
            throw Fehler(grund: .neueFassungStartetNicht,
                         text: Meldung("neue_fassung_startet_nicht", ["version": .text(ziel)]).text
                            + " (\(als): Status \(ergebnis.status), \(ergebnis.ausgabe.ohneRand(" \t\n\r").prefix(200)))")
        }
    }

    /// Kopiert `quelle` neben `ziel` (`.neu`), legt `ziel` als `.alt` ab und setzt `.neu` an seine Stelle.
    private func tausche(_ quelle: String, nach ziel: String, _ getauscht: inout [(ziel: String, alt: String)]) throws {
        let fm = FileManager.default
        let neu = ziel + ".neu", alt = ziel + ".alt"
        try? fm.removeItem(atPath: neu)
        try fm.copyItem(atPath: quelle, toPath: neu)
        var istOrdner: ObjCBool = false
        if fm.fileExists(atPath: neu, isDirectory: &istOrdner), !istOrdner.boolValue { chmod(neu, 0o755) }
        try? fm.removeItem(atPath: alt)
        guard rename(ziel, alt) == 0 else { let e = errno; try? fm.removeItem(atPath: neu); throw PosixFehler.datei(ziel, e) }
        guard rename(neu, ziel) == 0 else { let e = errno; _ = rename(alt, ziel); throw PosixFehler.datei(neu, e) }
        getauscht.append((ziel, alt))
    }
}
