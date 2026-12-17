// URLSession mit eigenem Delegate (Zertifikat annehmen) gibt es so nur unter Darwin.
#if canImport(Darwin)
import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Leser ueber HTTP Range an `/dateien/{id}/stream` eines laufenden Servers (nur fuer Tests gegen den
/// Pi; nimmt jedes Zertifikat an).
final class RangeLeser: NSObject, Bereichsleser, URLSessionDelegate, @unchecked Sendable {
    let url: URL, token: String, groesse: UInt64
    private var sitzung: URLSession!

    init(_ url: URL, token: String) async throws {
        self.url = url; self.token = token
        var a = URLRequest(url: url)
        a.httpMethod = "HEAD"
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let s = URLSession(configuration: .ephemeral, delegate: Unsicher(), delegateQueue: nil)
        let (_, r) = try await s.data(for: a)
        groesse = UInt64((r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0
        super.init()
        sitzung = s
    }

    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        guard !bereich.isEmpty else { return [] }
        var a = URLRequest(url: url)
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        a.setValue("bytes=\(bereich.lowerBound)-\(bereich.upperBound - 1)", forHTTPHeaderField: "Range")
        let (d, _) = try await sitzung.data(for: a)
        guard d.count == bereich.count else { throw LeseFehler.kurzGelesen(erwartet: bereich.count, erhalten: d.count) }
        return Array(d)
    }

    /// Ganze Antwort einer URL am selben Server (200 erwartet).
    func holen(_ adresse: String, erwartet: Int = 200) async throws -> Data {
        var a = URLRequest(url: URL(string: adresse)!)
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        a.timeoutInterval = 120
        let (d, r) = try await sitzung.data(for: a)
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard status == erwartet else { throw LeseFehler.kurzGelesen(erwartet: erwartet, erhalten: status) }
        return d
    }

    final class Unsicher: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard let t = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: t))
        }
    }
}

/// Blu-ray-Abbilder vom Pi (`PI_URL` wie `https://pi.local:48443`, `PRUEF_TOKEN`, `PI_ABBILDER`
/// mit `dat-296:21`, durch Kommas getrennt): Titelstrom und HLS-Index aus der EP-Map, die ersten
/// Segmente Video mit ffprobe gezaehlt.
@Suite("Abbilder vom Pi", .timeLimit(.minutes(10)))
struct PiAbbildTests {
    static let umgebung = ProcessInfo.processInfo.environment
    static let faelle: [String] = (umgebung["PI_ABBILDER"] ?? "").split(separator: ",").map(String.init)

    @Test(.enabled(if: !faelle.isEmpty && umgebung["PI_URL"] != nil && umgebung["PRUEF_TOKEN"] != nil), arguments: faelle)
    func abbildVomPi(_ fall: String) async throws {
        let teile = fall.split(separator: ":")
        let id = String(teile[0]), playlist = Int(teile[1])!
        let roh = try await RangeLeser(URL(string: Self.umgebung["PI_URL"]! + "/api/v1/dateien/\(id)/stream")!, token: Self.umgebung["PRUEF_TOKEN"]!)
        let l = Zwischenspeicher(roh, blockgroesse: 1 << 20, hoechstensBloecke: 96)
        let fs = try await Abbild.oeffnen(l)
        let dateien = try await AbbildDateien.oeffnen(fs)
        let disc = try await BlurayDisc.open(dateien)
        let p = try #require(disc.playlists.first { Int($0.name.prefix { $0 != "." }) == playlist })
        let t = try await Titelstrom.bluray(dateien, disc, playlist: p)
        let dauer = Double(p.duration) / 1e9
        print("\(id) \(p.name): \(p.items.count) PlayItems \(p.items.map(\.clip)), \(t.groesse) Bytes, \(t.abschnitte.count) Abschnitte, \(dauer) s")
        #expect(t.teile.count == p.items.count && t.groesse > 0)
        // Titelstrom des Pi: an jeder Clipgrenze 4 MiB davor und danach wie lokal, und ffprobe liest das Stueck
        if Self.umgebung["PI_TITELSTROM"] != nil {
            let ts = try await RangeLeser(URL(string: Self.umgebung["PI_URL"]! + "/api/v1/dateien/\(id)/titelstrom")!, token: Self.umgebung["PRUEF_TOKEN"]!)
            #expect(ts.groesse == t.groesse, "Titelstrom \(ts.groesse) statt \(t.groesse)")
            let lokal = t.leser(l)
            for teil in t.teile.dropFirst().prefix(4) {
                let b = teil.von - min(teil.von, 4 << 20)..<min(t.groesse, teil.von + (4 << 20))
                let pi = try await ts.lies(b)
                #expect(pi == (try await lokal.lies(b)), "Clipgrenze bei \(teil.von)")
                let pfad = FileManager.default.temporaryDirectory.path + "/titelstrom-\(id)-\(teil.von).m2ts"
                try Data(pi).write(to: URL(fileURLWithPath: pfad))
                defer { try? FileManager.default.removeItem(atPath: pfad) }
                let n = try await Self.bilder(pfad)
                print("\(id) Titelstrom an Clip \(teil.clip) (Byte \(teil.von)): \(n) Bilder in 8 MiB")
                #expect(n > 0)
            }
        }

        let i = try await HLS.abbildIndex(l, playlist: playlist)
        let summe = i.abschnitte.map { Double($0.ende - $0.start) / 1e9 }.reduce(0, +)
        print("\(id): \(i.abschnitte.count) Segmente, \(summe) s, Ton \(i.ton.map(\.codecs)), \(i.videoCodecs)")
        #expect(abs(summe - dauer) < 0.05, "\(summe) statt \(dauer)")
        // Segmente an jeder Clipgrenze und am Anfang: Bilder wie EXTINF
        var pruefen = [0]
        for k in 1..<max(1, i.teile?.count ?? 1) { if let n = i.abschnitte.firstIndex(where: { $0.teil == k }) { pruefen += [n - 1, n] } }
        let o = try HLSTests.ordner()
        // PI_BEHALTEN: Segmente zum Nachsehen liegen lassen
        defer { if Self.umgebung["PI_BEHALTEN"] == nil { try? FileManager.default.removeItem(atPath: o) } else { print("Segmente in \(o)") } }
        let rate = i.video.bilddauer.map { 1e9 / Double($0) } ?? 24000.0 / 1001
        for n in pruefen.prefix(6) {
            let b = try HLS.initSegment(i, "v") + (try await HLS.segment(i, "v", n, l))
            let pfad = o + "/v\(n).mp4"
            try Data(b).write(to: URL(fileURLWithPath: pfad))
            let soll = Double(i.abschnitte[n].ende - i.abschnitte[n].start) / 1e9 * rate
            let ist = try await Self.bilder(pfad)
            print("\(id) Segment \(n) (PlayItem \(i.abschnitte[n].teil)): \(ist) Bilder, EXTINF ergibt \(soll)")
            #expect(abs(Double(ist) - soll) <= 3, "Segment \(n): \(ist) Bilder statt \(soll)")
        }
        // Ton: Segment 1 jeder Spur, Rahmen wie EXTINF (AC-3 und AC-3-Kern aus TrueHD: 1536 Proben)
        let n = min(1, i.abschnitte.count - 1)
        for t in i.ton {
            let b = try HLS.initSegment(i, "a\(t.spur.nummer)") + (try await HLS.segment(i, "a\(t.spur.nummer)", n, l))
            let pfad = o + "/a\(t.spur.nummer).mp4"
            try Data(b).write(to: URL(fileURLWithPath: pfad))
            let ist = try await Self.bilder(pfad)
            let je = Double(t.probenJeRahmen) / (t.spur.audio?.abtastrate ?? 48000)
            let soll = Double(i.abschnitte[n].ende - i.abschnitte[n].start) / 1e9 / je
            print("\(id) Ton \(t.spur.nummer) (\(t.codecs)): \(ist) Rahmen in Segment \(n), EXTINF ergibt \(soll)")
            #expect(abs(Double(ist) - soll) <= 2, "Spur \(t.spur.nummer): \(ist) statt \(soll)")
        }
    }

    /// Dasselbe ueber `/hls/` des Pi: EXTINF und Tonspuren wie im lokal berechneten Index, die
    /// Segmente an den Clipgrenzen Byte fuer Byte gleich, Bilder wie EXTINF.
    @Test(.enabled(if: !faelle.isEmpty && umgebung["PI_URL"] != nil && umgebung["PRUEF_TOKEN"] != nil), arguments: faelle)
    func hlsVomPi(_ fall: String) async throws {
        let teile = fall.split(separator: ":")
        let id = String(teile[0]), playlist = Int(teile[1])!
        let basis = Self.umgebung["PI_URL"]! + "/api/v1/dateien/\(id)", token = Self.umgebung["PRUEF_TOKEN"]!
        let roh = try await RangeLeser(URL(string: basis + "/stream")!, token: token)
        let l = Zwischenspeicher(roh, blockgroesse: 1 << 20, hoechstensBloecke: 96)
        let i = try await HLS.abbildIndex(l, playlist: playlist)
        if i.ton.isEmpty {
            // nur DTS-HD (Arbitrage): kein HLS, 501 mit Code fuer den Ton
            let f = try JSONSerialization.jsonObject(with: try await roh.holen(basis + "/hls/master.m3u8", erwartet: 501)) as? [String: Any]
            print("\(id) /hls/: 501 \(f?["detail_code"] ?? "-"): \(f?["detail"] ?? "-")")
            #expect(f?["code"] as? String == "nicht_unterstuetzt")
            return
        }
        let master = String(decoding: try await roh.holen(basis + "/hls/master.m3u8"), as: UTF8.self)
        for t in i.ton { #expect(master.contains("a\(t.spur.nummer).m3u8"), "Spur \(t.spur.nummer) fehlt im master") }
        let v = String(decoding: try await roh.holen(basis + "/hls/v.m3u8"), as: UTF8.self)
        let extinf = v.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.map { Double($0.dropFirst(8).dropLast())! }
        #expect(extinf.count == i.abschnitte.count)
        let lokal = i.abschnitte.map { Double($0.ende - $0.start) / 1e9 }
        #expect(zip(extinf, lokal).allSatisfy { abs($0 - $1) < 0.002 }, "EXTINF weicht ab")
        var pruefen = [0]
        for k in 1..<max(1, i.teile?.count ?? 1) { if let n = i.abschnitte.firstIndex(where: { $0.teil == k }) { pruefen += [n - 1, n] } }
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let initV = try await roh.holen(basis + "/hls/v-init.mp4")
        #expect(Array(initV) == (try HLS.initSegment(i, "v")))
        let rate = i.video.bilddauer.map { 1e9 / Double($0) } ?? 24000.0 / 1001
        for n in pruefen.prefix(6) {
            let seg = try await roh.holen(basis + "/hls/v-\(n).m4s")
            #expect(Array(seg) == (try await HLS.segment(i, "v", n, l)), "Segment \(n) anders als lokal")
            let pfad = o + "/pi-v\(n).mp4"
            try (initV + seg).write(to: URL(fileURLWithPath: pfad))
            let ist = try await Self.bilder(pfad), soll = extinf[n] * rate
            print("\(id) /hls/ Segment \(n): \(seg.count) Bytes, \(ist) Bilder, EXTINF \(extinf[n]) s")
            #expect(abs(Double(ist) - soll) <= 3)
        }
        for t in i.ton {
            let a = try await roh.holen(basis + "/hls/a\(t.spur.nummer)-\(min(1, i.abschnitte.count - 1)).m4s")
            #expect(Array(a) == (try await HLS.segment(i, "a\(t.spur.nummer)", min(1, i.abschnitte.count - 1), l)), "Ton \(t.spur.nummer) anders")
        }
    }

    static func bilder(_ pfad: String) async throws -> Int {
        let ff = testWerkzeug("ffprobe")!
        let pr = Process(), aus = Pipe()
        pr.executableURL = URL(fileURLWithPath: ff)
        pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", pfad]
        let fehler = Pipe()
        pr.standardOutput = aus
        pr.standardError = fehler
        try pr.run()
        await pr.beendet()
        let text = String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(text.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) ?? "") else {
            print("ffprobe \(pfad): \(text) / \(String(decoding: fehler.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).prefix(300))")
            return -1
        }
        return n
    }
}
#endif
