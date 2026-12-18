import CineviaMCP
import CineviaProtocol

// MARK: - Check reports (GET/PUT /titles/{id}/check_reports, tool get_check_reports)

extension Catalog {
    /// Reports of a title, newest first, optionally filtered by model and variant.
    public func checkReports(_ titleID: String, model: String? = nil, fileId: String? = nil) throws -> [CheckReport] {
        guard existing[titleID] != nil else { throw failure(404, .notFound, Message("title_unknown", ["title_id": .text(titleID)])) }
        return (reports[titleID] ?? [])
            .filter { model == nil || $0.device.model == model }
            .filter { fileId == nil || $0.fileId == fileId }
            .sorted { $0.checkedAt > $1.checkedAt }
    }

    /// Newest report in short form for `Title.last_check`.
    func lastCheck(_ titleID: String) -> CheckSummary? {
        (reports[titleID] ?? []).max { $0.checkedAt < $1.checkedAt }?.short
    }

    /// `PUT`: creates or replaces (key: variant + model + software + version). `new` for 201.
    public func reportCheckReport(_ titleID: String, _ intake: CheckReport) throws -> (report: CheckReport, new: Bool) {
        guard let t = existing[titleID] else { throw failure(404, .notFound, Message("title_unknown", ["title_id": .text(titleID)])) }
        guard t.variants.contains(intake.fileId) else {
            throw invalid("file_id", Message("file_not_from_title", ["file_id": .text(intake.fileId), "title_id": .text(titleID)]))
        }
        if let w = intake.conflictMessage { throw failure(400, .invalidRequest, w) }
        var b = intake
        b.titleId = titleID
        var list = reports[titleID] ?? []
        let new: Bool
        if let i = list.firstIndex(where: { $0.key == b.key }) {
            b.id = list[i].id
            list[i] = b
            new = false
        } else {
            b.id = newID("pb")
            list.append(b)
            new = true
        }
        reports[titleID] = list
        versions[titleID, default: 1] += 1
        changed(uris(titleID))
        report(.titleChanged, ["title_id": .text(titleID)])
        return (b, new)
    }

    /// Tool `get_check_reports`.
    public func readCheckReports(_ e: W.CheckReportReadInput) throws -> W.CheckReportReadOutput {
        guard existing[e.titleId] != nil else {
            throw ToolError("Title \(e.titleId) does not exist. Use search_titles to find the ID.")
        }
        return W.CheckReportReadOutput(titleId: e.titleId,
                                          reports: try checkReports(e.titleId, model: e.model, fileId: e.fileId),
                                          lastCheck: lastCheck(e.titleId))
    }
}

extension ExampleData {
    /// Like `components/examples/CheckReportAppleTV` in openapi.yaml.
    static let checkReports: [String: [CheckReport]] = [
        "tit-0001": [
            CheckReport(
                id: "pb-0001", titleId: "tit-0001", fileId: "dat-0001", playlists: [],
                checkedAt: "2026-11-08T19:42:00Z", checkPlan: "1",
                device: .init(deviceId: "ger-living-room", model: "Apple TV 4K (3rd generation)", kind: .tv,
                              output: "HDMI, 3840x2160 59.94 Hz, SDR, AV-Receiver"),
                software: .init(name: "Cinevia", version: "1.2.0 (412)", system: "tvOS 26.1", engine: "AVPlayer"),
                levels: [.inner, .referenceComparison], result: .deviations,
                deviations: [
                    .init(feature: "frame_rate", expected: .number(23.976), actual: .number(59.94), severity: .expected,
                          message: "Output not switched to the content frame rate (Match Frame Rate off)"),
                    .init(feature: "subtitle_time", expected: .whole(0), actual: .number(0.48), severity: .must, time: 1312.5, track: 3,
                          message: "PGS subtitles 480 ms late after a seek"),
                ],
                notChecked: [.init(feature: "menu_bdj", reason: "The server does not play disc menus (BD-J)")]),
        ],
    ]
}
