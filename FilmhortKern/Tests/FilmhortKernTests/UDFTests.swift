import Testing
@testable import FilmhortKern

@Suite("UDF 2.50 (synthetisch)")
struct UDF250Tests {
    @Test func oeffnetMetadataPartition() async throws {
        let t = UDF250Testabbild()
        let udf = try await UDF.oeffnen(t.abbild, strikt: true)
        #expect(udf.bezeichnung == "TESTFILM_250")
        #expect(udf.revision == 0x0250)
        #expect(udf.blockgroesse == 2048)
        let namen = try await udf.inhalt(von: udf.wurzel).map(\.name)
        #expect(namen == ["BDMV", "Grüße – 日本.txt", "gross.m2ts"])
    }

    @Test func fragmentiertesVerzeichnisMitAED() async throws {
        let t = UDF250Testabbild()
        let udf = try await UDF.oeffnen(t.abbild, strikt: true)
        let stream = try await udf.eintrag(pfad: "/BDMV/STREAM")
        #expect(stream.istVerzeichnis)
        // Verzeichnisdaten liegen in vier Abschnitten (Metadaten-Bloecke 10, 30, 12, 50).
        #expect(stream.abschnitte.count == 4)
        let kinder = try await udf.inhalt(von: stream)
        #expect(kinder.count == UDF250Testabbild.anzahlStreams)
        #expect(kinder.map(\.name) == (0..<UDF250Testabbild.anzahlStreams).map(UDF250Testabbild.streamName))
        for (i, k) in kinder.enumerated() {
            #expect(k.groesse == UInt64(100 + i))
            let erwartet = (UDF250Testabbild.partitionStart + 1000 + UInt64(i)) * 2048
            #expect(k.abschnitte == [Abschnitt(position: erwartet, laenge: UInt64(100 + i))])
        }
        let inhalt = try await udf.datei(kinder[7]).lies(0..<kinder[7].groesse)
        let start = kinder[7].abschnitte[0].position!
        #expect(inhalt == (0..<UInt64(107)).map { DuennesAbbild.muster(start + $0) })
    }

    @Test func klassischerFileEntryUndEingebetteteDaten() async throws {
        let udf = try await UDF.oeffnen(UDF250Testabbild().abbild, strikt: true)
        let index = try await udf.eintrag(pfad: "/BDMV/index.bdmv")
        let d = try await udf.datei(index).lies(0..<8)
        #expect(String(decoding: d, as: UTF8.self) == "INDX0200")
        let text = try await udf.eintrag(pfad: "/Grüße – 日本.txt")
        let t = try await udf.datei(text).lies(0..<text.groesse)
        #expect(String(decoding: t, as: UTF8.self) == "Hallo aus dem File Entry")
    }

    @Test func dateiUeberFuenfGBMitLuecke() async throws {
        let t = UDF250Testabbild()
        let udf = try await UDF.oeffnen(t.abbild, strikt: true)
        let gross = try await udf.eintrag(pfad: "/gross.m2ts")
        #expect(gross.groesse == UDF250Testabbild.grossGroesse)
        let summe = gross.abschnitte.reduce(0) { $0 + $1.laenge }
        #expect(summe == gross.groesse)
        let datei = udf.datei(gross)
        // Stichproben: Anfang, ueber die Luecke, ueber eine Extent-Grenze, hinter 4 GB, Ende.
        let grenze1 = UInt64(UDF250Testabbild.maxExtent)
        let proben: [Range<UInt64>] = [
            0..<4096,
            (grenze1 - 100)..<(grenze1 + 8192 + 100),
            (2 * grenze1 + 8192 - 50)..<(2 * grenze1 + 8192 + 50),
            (4 << 30) + 12345..<((4 << 30) + 12345 + 70000),
            (gross.groesse - 1000)..<gross.groesse,
        ]
        for p in proben {
            let ist = try await datei.lies(p)
            #expect(ist == erwartet(p, t.grossAbschnitte), "Bereich \(p)")
        }
    }

    func erwartet(_ b: Range<UInt64>, _ abschnitte: [(UInt64, UInt64, UInt64?)]) -> [UInt8] {
        b.map { x in
            let a = abschnitte.first { x >= $0.0 && x < $0.0 + $0.1 }!
            return a.2.map { DuennesAbbild.muster($0 + x - a.0) } ?? 0
        }
    }

    @Test func spiegelErsetztKaputteMetadatendatei() async throws {
        let udf = try await UDF.oeffnen(UDF250Testabbild(hauptKaputt: true).abbild, strikt: true)
        #expect(try await udf.eintrag(pfad: "/BDMV/STREAM/00042.m2ts").groesse == 142)
        await #expect(throws: AbbildFehler.self) {
            try await UDF.oeffnen(UDF250Testabbild(spiegelKaputt: true, hauptKaputt: true).abbild)
        }
    }

    @Test func ueberZwischenspeicher() async throws {
        let t = UDF250Testabbild()
        let udf = try await Abbild.oeffnen(Zwischenspeicher(t.abbild, blockgroesse: 16 * 1024))
        #expect(udf.art == .udf)
        #expect(try await udf.alle().count == 3 + 2 + UDF250Testabbild.anzahlStreams)
    }

    @Test func keinUDF() async throws {
        await #expect(throws: AbbildFehler.keinBekanntesDateisystem) {
            try await UDF.oeffnen(Speicherleser([UInt8](repeating: 0, count: 1 << 20)))
        }
    }
}
