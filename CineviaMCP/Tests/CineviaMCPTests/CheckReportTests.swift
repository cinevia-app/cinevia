@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// `GET`/`PUT /titles/{title_id}/check-reports` in the example catalog: replacing by key, rules for
/// `result` and `menus`, `last_check` in the title, event `title.changed`.
@Suite("Check reports")
struct CheckReportTests {
    static func code(_ f: () async throws -> Void) async -> String? {
        do { try await f(); return nil } catch let e as ToolError { return e.data?["code"]?.text ?? "without code" } catch { return "\(error)" }
    }

    static func report(_ result: CheckResult = .passed, version: String = "1.2.0 (412)",
                        at: Timestamp = "2026-11-08T21:00:00Z") -> CheckReport {
        CheckReport(fileId: "dat-0001", checkedAt: at, device: .init(model: "Shield TV Pro", kind: .tv),
                     software: .init(name: "Cinevia", version: version, system: "Android TV 12", engine: "ExoPlayer"),
                     levels: [.inner], result: result)
    }

    @Test func exampleReportAndFilter() async throws {
        let k = Catalog(scanStep: .zero)
        let all = try await k.checkReports("tit-0001")
        #expect(all.map(\.id) == ["pb-0001"])
        #expect(try await k.checkReports("tit-0001", model: "Shield TV Pro").isEmpty)
        #expect(try await k.checkReports("tit-0001", fileId: "dat-0001").count == 1)
        #expect(await k.title("tit-0001")?.lastCheck?.reportId == "pb-0001")
        #expect(await k.title("tit-0004")?.lastCheck == nil)
        #expect(await Self.code { _ = try await k.checkReports("tit-9999") } == "not_found")
    }

    @Test func reportReplacedAfterKey() async throws {
        let k = Catalog(scanStep: .zero)
        let before = await k.lastEventID
        let (a, new) = try await k.reportCheckReport("tit-0001", Self.report())
        #expect(new && a.id != nil && a.titleId == "tit-0001")
        #expect(await k.title("tit-0001")?.lastCheck?.reportId == a.id)
        #expect(await k.events(after: before)?.map(\.type).contains(.titleChanged) == true)

        var later = Self.report(at: "2026-11-08T22:00:00Z")
        later.levels = [.inner, .outer]
        let (b, new2) = try await k.reportCheckReport("tit-0001", later)
        #expect(!new2 && b.id == a.id && b.levels == [.inner, .outer])

        let (c, new3) = try await k.reportCheckReport("tit-0001", Self.report(version: "1.2.1 (420)"))
        #expect(new3 && c.id != a.id)
        #expect(try await k.checkReports("tit-0001").count == 3)
        #expect(try await k.checkReports("tit-0001").first?.id == b.id)
    }

    @Test func rulesForResultMenusAndVariant() async throws {
        let k = Catalog(scanStep: .zero)
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-0001", Self.report(.deviations)) } == "invalid_request")
        var b = Self.report()
        b.deviations = [.init(feature: "duration", expected: .number(6721), actual: .number(6719))]
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-0001", b) } == "invalid_request")
        var m = Self.report()
        m.menus = .passed
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-0001", m) } == "invalid_request")
        var f = Self.report()
        f.fileId = "dat-0004"
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-0001", f) } == "invalid_request")
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-9999", Self.report()) } == "not_found")
        // not_checked is allowed without deviations
        var n = Self.report(.notChecked)
        n.notChecked = [.init(feature: "playback", reason: "Device not reachable")]
        #expect(await Self.code { _ = try await k.reportCheckReport("tit-0001", n) } == nil)
    }
}
