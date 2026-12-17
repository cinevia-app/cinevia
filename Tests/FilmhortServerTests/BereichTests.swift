import Testing
@testable import filmhort_server

@Suite("Range-Auswertung (RFC 9110)", .timeLimit(.minutes(3)))
struct BereichTests {
    func a(_ h: String?, _ g: UInt64 = 1000) -> Bereichsanfrage { Bereichsanfrage.auswerten(h, groesse: g) }

    @Test func einzelnerBereich() {
        #expect(a("bytes=0-499") == .teil(0...499))
        #expect(a("bytes=500-999") == .teil(500...999))
        #expect(a("bytes=0-0") == .teil(0...0))
        #expect(a("bytes=999-999") == .teil(999...999))
    }

    @Test func endeWirdGekappt() {
        #expect(a("bytes=500-5000") == .teil(500...999))
        #expect(a("bytes=0-18446744073709551615") == .teil(0...999))
        #expect(a("bytes=0-99999999999999999999999") == .teil(0...999))
    }

    @Test func offenesEnde() {
        #expect(a("bytes=900-") == .teil(900...999))
        #expect(a("bytes=0-") == .teil(0...999))
    }

    @Test func suffix() {
        #expect(a("bytes=-100") == .teil(900...999))
        #expect(a("bytes=-5000") == .teil(0...999))
        #expect(a("bytes=-0") == .unerfuellbar)
    }

    @Test func unerfuellbar() {
        #expect(a("bytes=1000-") == .unerfuellbar)
        #expect(a("bytes=1000-2000") == .unerfuellbar)
        #expect(a("bytes=0-", 0) == .unerfuellbar)
        #expect(a("bytes=-10", 0) == .unerfuellbar)
        #expect(a("bytes=5000-6000, 7000-") == .unerfuellbar)
    }

    @Test func ungueltigHeisstGanzeDatei() {
        #expect(a(nil) == .ganz)
        #expect(a("") == .ganz)
        #expect(a("bytes") == .ganz)
        #expect(a("bytes=") == .ganz)
        #expect(a("items=0-10") == .ganz)
        #expect(a("bytes=abc") == .ganz)
        #expect(a("bytes=10-5") == .ganz)
        #expect(a("bytes=-") == .ganz)
        #expect(a("bytes=+1-5") == .ganz)
        #expect(a("bytes=1--5") == .ganz)
        #expect(a("bytes=0-10, x") == .ganz)
    }

    @Test func schreibweise() {
        #expect(a("Bytes=0-9") == .teil(0...9))
        #expect(a("  bytes = 0-9 ") == .teil(0...9))
        #expect(a("bytes=0-9,") == .teil(0...9))
        #expect(a("bytes=, 0-9") == .teil(0...9))
    }

    @Test func mehrereBereiche() {
        // Ueberlappend oder anschliessend: ein Bereich
        #expect(a("bytes=0-99, 50-199") == .teil(0...199))
        #expect(a("bytes=100-199, 0-99") == .teil(0...199))
        #expect(a("bytes=0-99, 100-") == .teil(0...999))
        #expect(a("bytes=0-99, 2000-3000") == .teil(0...99))  // zweiter unerfuellbar, faellt weg
        // Getrennt: der erste Bereich der Anfrage (mit allem, was an ihm haengt)
        #expect(a("bytes=0-99, 200-299") == .teil(0...99))
        #expect(a("bytes=0-0, -1") == .teil(0...0))
        #expect(a("bytes=500-509, 0-9") == .teil(500...509))
        #expect(a("bytes=500-509, 0-9, 510-519") == .teil(500...519))
        #expect(a("bytes=2000-3000, 700-799, 0-9") == .teil(700...799))  // erster unerfuellbar
    }

    @Test func ueber4GB() {
        let g: UInt64 = 50 * 1 << 30
        #expect(a("bytes=5000000000-", g) == .teil(5_000_000_000...(g - 1)))
        #expect(a("bytes=-1048576", g) == .teil((g - 1_048_576)...(g - 1)))
    }

    @Test func ifRange() {
        let etag = "\"10-20\"", datum = "Sun, 08 Nov 2026 15:00:00 GMT"
        #expect(AnfrageHandler.ifRangePasst("\"10-20\"", etag: etag, geaendert: datum))
        #expect(!AnfrageHandler.ifRangePasst("\"10-21\"", etag: etag, geaendert: datum))
        #expect(!AnfrageHandler.ifRangePasst("W/\"10-20\"", etag: etag, geaendert: datum))
        #expect(AnfrageHandler.ifRangePasst(datum, etag: etag, geaendert: datum))
        #expect(!AnfrageHandler.ifRangePasst("Sun, 08 Nov 2026 15:00:01 GMT", etag: etag, geaendert: datum))
    }

    @Test func zeitformate() {
        #expect(Zeitformat.http(1_794_150_000) == "Sun, 08 Nov 2026 15:00:00 GMT")
        #expect(Zeitformat.http(0) == "Thu, 01 Jan 1970 00:00:00 GMT")
        #expect(Zeitformat.iso(1_794_150_000) == "2026-11-08T15:00:00Z")
    }
}
