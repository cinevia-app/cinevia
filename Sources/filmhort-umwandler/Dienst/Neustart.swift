import FilmhortProtokoll
import Foundation

// MARK: Auftraege ueber einen Neustart des Umwandlers (Server-Sitzung 41, Auftrag 35 Punkt 4)
//
// Stirbt der Umwandler mitten im Auftrag (Stromausfall am Pi, kill -9, OOM), kommt das `wartet` beim
// Beenden nicht mehr an: der Server haelt den Auftrag bis zum Ablauf der Frist fuer `laeuft`, und im
// Ordner des Originals bleibt `<name>.teil` liegen (mit Mount). Deshalb steht jeder laufende Auftrag in
// `<arbeitsordner>/laufend.json`, solange der Umwandler an ihm arbeitet. Beim Start sieht der Umwandler
// nach, was er hinterlassen hat:
//
// - `laeuft` mit Ergebnis (angenommen, nur `fertig` kam nicht mehr an): `fertig` melden.
// - `laeuft` ohne Ergebnis und noch ihm zugeteilt (`laeuft` melden geht): eigenes `.teil` in der Quelle
//   loeschen, dann `wartet` melden. Der Auftrag ist sofort wieder vergebbar statt nach der Frist; fertige
//   Abschnitte (`auf-<n>.video/`) bleiben im Arbeitsordner fuer die Fortsetzung.
// - `fertig`, `fehler`, `abgebrochen` oder unbekannt (404): eigenes `.teil` loeschen, Vermerk weg. Die
//   Reste im Arbeitsordner raeumt `arbeitsordnerAufraeumen`.
// - einem anderen Umwandler zugeteilt oder `wartet`: nichts anfassen (er schreibt dasselbe `.teil` neu),
//   der Vermerk bleibt bis zum naechsten Durchgang.
// - Server nicht erreichbar: alles bleibt, naechster Versuch beim stuendlichen Aufraeumen.

struct LaufendVermerk: Codable, Equatable, Sendable {
    var auftrag: String
    /// Vom Umwandler selbst geschriebene halbe Ergebnisdatei in der Quelle (Mount), voller Pfad.
    var teil: String?
}

extension Dienst {
    static let vermerkSperre = NSLock()
    var vermerkPfad: String { server.arbeitsordner + "/laufend.json" }

    func vermerke() -> [LaufendVermerk] {
        Self.vermerkSperre.lock(); defer { Self.vermerkSperre.unlock() }
        return lesen()
    }

    private func lesen() -> [LaufendVermerk] {
        guard let d = FileManager.default.contents(atPath: vermerkPfad) else { return [] }
        return (try? JSONDecoder().decode([LaufendVermerk].self, from: d)) ?? []
    }

    /// Vermerk setzen oder aendern (nil: entfernen).
    func vermerke(_ auftrag: String, _ neu: LaufendVermerk?) {
        Self.vermerkSperre.lock(); defer { Self.vermerkSperre.unlock() }
        var alle = lesen().filter { $0.auftrag != auftrag }
        if let neu { alle.append(neu) }
        do {
            if alle.isEmpty {
                if FileManager.default.fileExists(atPath: vermerkPfad) { try FileManager.default.removeItem(atPath: vermerkPfad) }
            } else {
                try FileManager.default.createDirectory(atPath: server.arbeitsordner, withIntermediateDirectories: true)
                try JSONEncoder().encode(alle).write(to: URL(fileURLWithPath: vermerkPfad), options: .atomic)
            }
        } catch { protokoll("\(vermerkPfad): \(error)") }
    }

    /// Hinterlassene Auftraege klaeren; nur zwischen zwei Auftraegen aufrufen (sonst gaebe er den eigenen
    /// laufenden frei). Liefert, was mit welchem Auftrag geschah, nil ohne Server (dann beim naechsten Mal).
    @discardableResult
    func vermerkeKlaeren() async -> [String: String]? {
        var ergebnis: [String: String] = [:]
        for v in vermerke() {
            let a: Auftrag?
            do {
                let r = try await server.anfrage("GET", "/auftraege/\(v.auftrag)", maxZeit: 30)
                if r.status == 404 { a = nil } else if r.status == 200, let x = try? Protokoll.decoder.decode(Auftrag.self, from: r.daten) { a = x } else { return nil }
            } catch { return nil }   // Server nicht erreichbar: beim naechsten Mal
            func teilWeg() {
                guard let t = v.teil, t.hasSuffix(".teil"), FileManager.default.fileExists(atPath: t) else { return }
                do { try FileManager.default.removeItem(atPath: t); protokoll("\(v.auftrag): halbes Ergebnis \(t) geloescht") } catch {
                    protokoll("\(v.auftrag): \(t) nicht geloescht: \(error)")
                }
            }
            guard let a, ![.fertig, .fehler, .abgebrochen].contains(a.status) else {
                teilWeg()
                vermerke(v.auftrag, nil)
                ergebnis[v.auftrag] = a?.status.rawValue ?? "unbekannt"
                continue
            }
            guard a.status == .laeuft else { continue }
            if let e = a.ergebnisDateiId {
                let m = AuftragMeldung(status: .fertig, meldung: "Fertig (nach dem Neustart des Umwandlers gemeldet)", ergebnisDateiId: e)
                let r = try? await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt", json: try Protokoll.encoder.encode(m), maxZeit: 30)
                if let r, (200..<300).contains(r.status) {
                    protokoll("\(a.id): Ergebnis \(e) war schon angenommen, fertig gemeldet")
                    vermerke(v.auftrag, nil)
                    ergebnis[v.auftrag] = "fertig gemeldet"
                } else if r?.status == 409 {
                    vermerke(v.auftrag, nil)   // nicht mehr seiner; die Frist am Server macht ihn fertig
                    ergebnis[v.auftrag] = "fremd"
                }
                continue
            }
            // Noch seiner? `laeuft` melden geht nur mit dem zugeteilten Token
            let halt = AuftragMeldung(status: .laeuft, meldung: "Umwandler neu gestartet, gibt den Auftrag frei")
            guard let r = try? await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt", json: try Protokoll.encoder.encode(halt), maxZeit: 30) else { continue }
            guard (200..<300).contains(r.status) else {
                if r.status == 409 || r.status == 404 { vermerke(v.auftrag, nil); ergebnis[v.auftrag] = "fremd" }
                continue
            }
            teilWeg()
            let frei = AuftragMeldung(status: .wartet, meldung: "Umwandler neu gestartet, wartet auf Wiederaufnahme")
            let f = try? await server.anfrage("PUT", "/auftraege/\(a.id)/fortschritt", json: try Protokoll.encoder.encode(frei), maxZeit: 30)
            if let f, (200..<300).contains(f.status) {
                protokoll("\(a.id): lief beim Ende des letzten Umwandlers, am Server freigegeben")
                vermerke(v.auftrag, nil)
                ergebnis[v.auftrag] = "freigegeben"
            }
        }
        return ergebnis
    }
}
