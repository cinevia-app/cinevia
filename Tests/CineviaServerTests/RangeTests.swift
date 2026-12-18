import Testing
@testable import cinevia_server

@Suite("Range evaluation (RFC 9110)", .timeLimit(.minutes(3)))
struct RangeTests {
    func a(_ h: String?, _ g: UInt64 = 1000) -> RangeRequest { RangeRequest.evaluate(h, size: g) }

    @Test func singleRange() {
        #expect(a("bytes=0-499") == .part(0...499))
        #expect(a("bytes=500-999") == .part(500...999))
        #expect(a("bytes=0-0") == .part(0...0))
        #expect(a("bytes=999-999") == .part(999...999))
    }

    @Test func endIsCapped() {
        #expect(a("bytes=500-5000") == .part(500...999))
        #expect(a("bytes=0-18446744073709551615") == .part(0...999))
        #expect(a("bytes=0-99999999999999999999999") == .part(0...999))
    }

    @Test func openEnd() {
        #expect(a("bytes=900-") == .part(900...999))
        #expect(a("bytes=0-") == .part(0...999))
    }

    @Test func suffix() {
        #expect(a("bytes=-100") == .part(900...999))
        #expect(a("bytes=-5000") == .part(0...999))
        #expect(a("bytes=-0") == .unsatisfiable)
    }

    @Test func unsatisfiable() {
        #expect(a("bytes=1000-") == .unsatisfiable)
        #expect(a("bytes=1000-2000") == .unsatisfiable)
        #expect(a("bytes=0-", 0) == .unsatisfiable)
        #expect(a("bytes=-10", 0) == .unsatisfiable)
        #expect(a("bytes=5000-6000, 7000-") == .unsatisfiable)
    }

    @Test func invalidMeansWholeFile() {
        #expect(a(nil) == .whole)
        #expect(a("") == .whole)
        #expect(a("bytes") == .whole)
        #expect(a("bytes=") == .whole)
        #expect(a("items=0-10") == .whole)
        #expect(a("bytes=abc") == .whole)
        #expect(a("bytes=10-5") == .whole)
        #expect(a("bytes=-") == .whole)
        #expect(a("bytes=+1-5") == .whole)
        #expect(a("bytes=1--5") == .whole)
        #expect(a("bytes=0-10, x") == .whole)
    }

    @Test func spelling() {
        #expect(a("Bytes=0-9") == .part(0...9))
        #expect(a("  bytes = 0-9 ") == .part(0...9))
        #expect(a("bytes=0-9,") == .part(0...9))
        #expect(a("bytes=, 0-9") == .part(0...9))
    }

    @Test func multipleRanges() {
        // Overlapping or adjacent: one range
        #expect(a("bytes=0-99, 50-199") == .part(0...199))
        #expect(a("bytes=100-199, 0-99") == .part(0...199))
        #expect(a("bytes=0-99, 100-") == .part(0...999))
        #expect(a("bytes=0-99, 2000-3000") == .part(0...99))  // second unsatisfiable, dropped
        // Separate: the first range of the request (with everything attached to it)
        #expect(a("bytes=0-99, 200-299") == .part(0...99))
        #expect(a("bytes=0-0, -1") == .part(0...0))
        #expect(a("bytes=500-509, 0-9") == .part(500...509))
        #expect(a("bytes=500-509, 0-9, 510-519") == .part(500...519))
        #expect(a("bytes=2000-3000, 700-799, 0-9") == .part(700...799))  // first unsatisfiable
    }

    @Test func over4GB() {
        let g: UInt64 = 50 * 1 << 30
        #expect(a("bytes=5000000000-", g) == .part(5_000_000_000...(g - 1)))
        #expect(a("bytes=-1048576", g) == .part((g - 1_048_576)...(g - 1)))
    }

    @Test func ifRange() {
        let etag = "\"10-20\"", date = "Sun, 08 Nov 2026 15:00:00 GMT"
        #expect(RequestHandler.ifRangeMatches("\"10-20\"", etag: etag, changed: date))
        #expect(!RequestHandler.ifRangeMatches("\"10-21\"", etag: etag, changed: date))
        #expect(!RequestHandler.ifRangeMatches("W/\"10-20\"", etag: etag, changed: date))
        #expect(RequestHandler.ifRangeMatches(date, etag: etag, changed: date))
        #expect(!RequestHandler.ifRangeMatches("Sun, 08 Nov 2026 15:00:01 GMT", etag: etag, changed: date))
    }

    @Test func timeFormats() {
        #expect(TimeFormat.http(1_794_150_000) == "Sun, 08 Nov 2026 15:00:00 GMT")
        #expect(TimeFormat.http(0) == "Thu, 01 Jan 1970 00:00:00 GMT")
        #expect(TimeFormat.iso(1_794_150_000) == "2026-11-08T15:00:00Z")
    }
}
