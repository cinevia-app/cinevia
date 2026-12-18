@testable import ExampleCatalog
import CineviaMCP
@testable import CineviaProtocol
import Foundation
import Testing

/// Tools and resources against the types from CineviaProtocol: schemas and CodingKeys name
/// the same fields, and every output can be read into its type and written back unchanged.
@Suite("Tools and CineviaProtocol")
struct ToolDataTests {
    typealias W = ToolData

    struct Types {
        let input: [String]
        let output: [String]
        let roundTrip: @Sendable (JSONValue) throws -> JSONValue
    }

    static func fields<K: CodingKey & CaseIterable>(_: K.Type) -> [String] { K.allCases.map(\.stringValue) }

    static func roundTrip<T: Codable>(_: T.Type) -> @Sendable (JSONValue) throws -> JSONValue {
        { try JSONValue.off($0.asValue(T.self)) }
    }

    static let types: [String: Types] = [
        W.Name.titleSearch: .init(input: fields(W.TitleSearchInput.CodingKeys.self), output: fields(SearchResult.CodingKeys.self),
                                  roundTrip: roundTrip(W.TitleSearchOutput.self)),
        W.Name.titleCheck: .init(input: fields(W.TitleCheckInput.CodingKeys.self), output: fields(W.TitleCheckOutput.CodingKeys.self),
                                   roundTrip: roundTrip(W.TitleCheckOutput.self)),
        W.Name.matchSet: .init(input: fields(W.MatchSetInput.CodingKeys.self), output: fields(W.MatchOutput.CodingKeys.self),
                                      roundTrip: roundTrip(W.MatchOutput.self)),
        W.Name.matchConfirm: .init(input: fields(W.MatchConfirmInput.CodingKeys.self), output: fields(W.MatchOutput.CodingKeys.self),
                                           roundTrip: roundTrip(W.MatchOutput.self)),
        W.Name.sourceScan: .init(input: fields(W.SourceScanInput.CodingKeys.self), output: fields(W.JobOutput.CodingKeys.self),
                                    roundTrip: roundTrip(W.JobOutput.self)),
        W.Name.playbackStart: .init(input: fields(W.PlaybackStartInput.CodingKeys.self), output: fields(W.PlaybackStartOutput.CodingKeys.self),
                                        roundTrip: roundTrip(W.PlaybackStartOutput.self)),
        W.Name.playbackControl: .init(input: fields(W.PlaybackControlInput.CodingKeys.self), output: fields(W.PlaybackControlOutput.CodingKeys.self),
                                        roundTrip: roundTrip(W.PlaybackControlOutput.self)),
        W.Name.openMatches: .init(input: fields(W.OpenMatchesInput.CodingKeys.self), output: fields(ReviewList.CodingKeys.self),
                                        roundTrip: roundTrip(W.OpenMatchesOutput.self)),
        W.Name.jobCreate: .init(input: fields(W.JobCreateInput.CodingKeys.self), output: fields(W.JobOutput.CodingKeys.self),
                                     roundTrip: roundTrip(W.JobOutput.self)),
        W.Name.jobsCreate: .init(input: fields(JobBatch.CodingKeys.self), output: fields(BatchResult.CodingKeys.self),
                                       roundTrip: roundTrip(BatchResult.self)),
        W.Name.settingsRead: .init(input: [], output: fields(ServerSettings.CodingKeys.self), roundTrip: roundTrip(ServerSettings.self)),
        // tmdb_key not via MCP (server session 65): the tool rejects it, the schema does not name it
        W.Name.settingsSet: .init(input: fields(SettingsChange.CodingKeys.self).filter { $0 != "tmdb_key" }, output: fields(ServerSettings.CodingKeys.self),
                                          roundTrip: roundTrip(ServerSettings.self)),
        W.Name.enqueueDVDs: .init(input: fields(Enqueue.CodingKeys.self), output: fields(EnqueueResult.CodingKeys.self),
                                    roundTrip: roundTrip(EnqueueResult.self)),
        W.Name.sourceCleanUp: .init(input: fields(SourceCleanUpInput.CodingKeys.self), output: fields(Cleanup.CodingKeys.self),
                                       roundTrip: roundTrip(Cleanup.self)),
        W.Name.jobsOverview: .init(input: [], output: fields(JobOverview.CodingKeys.self), roundTrip: roundTrip(JobOverview.self)),
        W.Name.jobCancel: .init(input: fields(W.JobIdInput.CodingKeys.self), output: fields(W.JobOutput.CodingKeys.self),
                                       roundTrip: roundTrip(W.JobOutput.self)),
        W.Name.jobRetry: .init(input: fields(W.JobIdInput.CodingKeys.self), output: fields(W.JobRetryOutput.CodingKeys.self),
                                         roundTrip: roundTrip(W.JobRetryOutput.self)),
        W.Name.checkForUpdate: .init(input: fields(W.UpdateCheckInput.CodingKeys.self), output: fields(Update.CodingKeys.self),
                                            roundTrip: roundTrip(Update.self)),
        W.Name.installUpdate: .init(input: fields(UpdateInstall.CodingKeys.self), output: fields(Update.CodingKeys.self),
                                               roundTrip: roundTrip(Update.self)),
        W.Name.sourceContent: .init(input: fields(W.SourceContentInput.CodingKeys.self), output: fields(SourceContent.CodingKeys.self),
                                   roundTrip: roundTrip(SourceContent.self)),
        W.Name.getSourceFindings: .init(input: fields(SourceFindingsInput.CodingKeys.self), output: fields(SourceFindings.CodingKeys.self),
                                    roundTrip: roundTrip(SourceFindings.self)),
        W.Name.stillsOpen: .init(input: fields(StillsOpenInput.CodingKeys.self), output: fields(StillList.CodingKeys.self),
                                       roundTrip: roundTrip(StillList.self)),
        W.Name.stillApprove: .init(input: fields(StillInput.CodingKeys.self), output: fields(Still.CodingKeys.self),
                                         roundTrip: roundTrip(Still.self)),
        W.Name.stillDiscard: .init(input: fields(StillInput.CodingKeys.self), output: fields(StillDiscarded.CodingKeys.self),
                                         roundTrip: roundTrip(StillDiscarded.self)),
        W.Name.checkReportRead: .init(input: fields(W.CheckReportReadInput.CodingKeys.self), output: fields(W.CheckReportReadOutput.CodingKeys.self),
                                        roundTrip: roundTrip(W.CheckReportReadOutput.self)),
        W.Name.genresList: .init(input: fields(W.GenresInput.CodingKeys.self), output: fields(GenreList.CodingKeys.self),
                                      roundTrip: roundTrip(W.GenresOutput.self)),
        W.Name.seriesList: .init(input: fields(W.SeriesInput.CodingKeys.self), output: fields(SeriesList.CodingKeys.self),
                                      roundTrip: roundTrip(W.SeriesOutput.self)),
        W.Name.seriesEpisodes: .init(input: fields(W.SeriesEpisodesInput.CodingKeys.self), output: fields(SearchResult.CodingKeys.self),
                                  roundTrip: roundTrip(W.SeriesEpisodesOutput.self)),
        W.Name.getOffset: .init(input: fields(W.OffsetReadInput.CodingKeys.self), output: fields(Offset.CodingKeys.self),
                                   roundTrip: roundTrip(W.OffsetOutput.self)),
        W.Name.offsetSet: .init(input: fields(W.OffsetSetInput.CodingKeys.self), output: fields(Offset.CodingKeys.self),
                                    roundTrip: roundTrip(W.OffsetOutput.self)),
        W.Name.duplicatesDecide: .init(input: fields(W.DuplicatesInput.CodingKeys.self), output: fields(DuplicatesResult.CodingKeys.self),
                                              roundTrip: roundTrip(W.DuplicatesOutput.self)),
        W.Name.watchlistRead: .init(input: fields(W.WatchlistReadInput.CodingKeys.self), output: fields(Listing<ListItem>.CodingKeys.self),
                                     roundTrip: roundTrip(W.WatchlistReadOutput.self)),
        W.Name.watchlistSet: .init(input: fields(W.WatchlistSetInput.CodingKeys.self), output: fields(W.WatchlistSetOutput.CodingKeys.self),
                                      roundTrip: roundTrip(W.WatchlistSetOutput.self)),
        W.Name.profileList: .init(input: [], output: fields(W.ProfileListOutput.CodingKeys.self),
                                       roundTrip: roundTrip(W.ProfileListOutput.self)),
    ]

    func tools() -> [Tool] { Tools.all(Catalog(scanStep: .zero)) }

    @Test func everyToolHasTypes() {
        #expect(Set(tools().map(\.name)) == Set(W.Name.all))
        #expect(Set(Self.types.keys) == Set(W.Name.all))
    }

    /// Input schema and input type know exactly the same fields (otherwise an argument would get lost).
    @Test(arguments: W.Name.all) func inputSchemaEqualCodingKeys(_ name: String) throws {
        let w = try #require(tools().first { $0.name == name })
        let schema = Set(w.inputSchema["properties"]?.object?.keys.map { $0 } ?? [])
        #expect(schema == Set(try #require(Self.types[name]).input), "\(name)")
    }

    /// Every field of the output schema exists in the output type (the type may have more, e.g. `next`).
    @Test(arguments: W.Name.all) func outputSchemaInCodingKeys(_ name: String) throws {
        let w = try #require(tools().first { $0.name == name })
        let schema = Set(w.outputSchema?["properties"]?.object?.keys.map { $0 } ?? [])
        #expect(!schema.isEmpty)
        #expect(schema.subtracting(try #require(Self.types[name]).output).isEmpty, "\(name)")
    }

    /// Flow through the tools; every structuredContent is read and written again.
    @Test func outputsRunThroughTheTypes() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        let calls: [(String, JSONValue)] = [
            ("search_titles", ["search": "divide"]),
            ("search_titles", [:]),
            ("check_title", ["title_id": "tit-0001"]),
            ("check_title", ["title_id": "tit-0005"]),
            ("open_matches", [:]),
            ("set_match", ["title_id": "tit-0004", "tmdb_id": 38541, "note": "Test"]),
            ("set_match", ["title_id": "tit-0003", "tmdb_id": 1399, "series": ["title": "Game of Thrones", "season": 1, "episode": 2]]),
            ("confirm_match", ["title_id": "tit-0004", "despite_conflict": true]),
            ("scan_source", ["source_id": "qu-raid-zuhause"]),
            ("start_playback", ["title_id": "tit-0001", "device": "Living Room"]),
            ("control_playback", ["device": "Living Room", "command": "relative", "seconds": -30]),
            ("control_playback", ["device": "Living Room", "command": "stop"]),
            ("create_job", ["kind": "conversion", "title_id": "tit-0004"]),
            ("create_jobs", ["kind": "convert_video", "title_ids": ["tit-0004", "tit-0001"]]),
            ("get_check_reports", ["title_id": "tit-0001"]),
            ("get_check_reports", ["title_id": "tit-0004"]),
            ("search_titles", ["sort": "year", "descending": true, "limit": 2, "from": 1]),
            ("search_titles", ["genre": "Q471839", "language": "en"]),
            ("check_title", ["title_id": "tit-0001", "language": "en"]),
            ("list_genres", [:]),
            ("list_genres", ["language": "en"]),
            ("list_series", [:]),
            ("get_offset", ["file_id": "dat-0003"]),
            ("set_offset", ["file_id": "dat-0003", "audio_ms": -120]),
            ("set_watchlist", ["title_id": "tit-0001", "watchlisted": true]),
            ("get_watchlist", [:]),
            ("get_offset", ["file_id": "dat-0003"]),
        ]
        let schemas = Dictionary(uniqueKeysWithValues: tools().map { ($0.name, $0.outputSchema) })
        for (name, arguments) in calls {
            let r = try await u.tool(name, arguments)
            #expect(r["isError"]?.bool == false, "\(name): \(r["content"]?.jsonText() ?? "")")
            let content = try #require(r["structuredContent"], "\(name)")
            let back = try #require(Self.types[name]).roundTrip(content)
            #expect(content.deviation(from: back) == nil, "\(name): \(content.deviation(from: back) ?? "")")
            if let s = schemas[name] ?? nil { #expect(SchemaChecker.check(content, against: s).isEmpty, "\(name)") }
        }
    }

    /// Series, episodes, filters and errors of the new tools.
    @Test func newTools() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        let series = try await u.tool("list_series", [:])
        let sid = try #require(series["structuredContent"]?["items"]?.list?.first?["id"]?.text)
        let episodes = try await u.tool("list_episodes", ["series_id": .text(sid), "season": 1])
        #expect(episodes["isError"]?.bool == false)
        let f = try #require(episodes["structuredContent"])
        #expect(f.deviation(from: try Self.types["list_episodes"]!.roundTrip(f)) == nil)
        #expect(f["items"]?.list?.allSatisfy { $0["series"]?["season"]?.whole == 1 } == true)
        for (name, arguments, part) in [
            ("list_episodes", ["series_id": "ser-doesnotexist"] as JSONValue, "does not exist"),
            ("set_offset", ["file_id": "dat-0003"], "audio_ms or subtitle_ms"),
            ("set_offset", ["file_id": "dat-0003", "audio_ms": 9000], "audio_ms"),
            ("get_offset", ["file_id": "dat-9999"], "does not exist"),
            ("search_titles", ["sort": "popular"], "sort"),
            ("search_titles", ["year_from": 2010, "year_to": 2000], "year_from"),
            ("search_titles", ["language": "fr"], "language"),
            ("decide_duplicates", ["title_ids": ["tit-0001", "tit-0002"], "decision": "separated"], "tit-000"),
        ] as [(String, JSONValue, String)] {
            let r = try await u.tool(name, arguments)
            #expect(r["isError"]?.bool == true, "\(name) \(arguments.jsonText())")
            #expect(r["content"]?.jsonText().contains(part) == true, "\(name): \(r["content"]?.jsonText() ?? "")")
        }
    }

    /// Faulty arguments that the schema lets through are reported by reading into the type, with the field path.
    @Test func readErrorNamesField() throws {
        #expect(throws: ToolError.self) { try Tools.readInto(["command": "pause"], W.PlaybackControlInput.self) }
        do {
            _ = try Tools.readInto(["device": "x", "command": "pause", "track": "two"], W.PlaybackControlInput.self)
            Issue.record("should have thrown")
        } catch let f as ToolError {
            #expect(f.message.contains("track"))
        }
    }

    @Test func resourcesRunThroughTheTypes() async throws {
        let k = Catalog(scanStep: .zero)
        let r = CatalogResources(k)
        let cases: [(String, @Sendable (JSONValue) throws -> JSONValue)] = [
            ("cinevia://catalog", Self.roundTrip(W.Catalog.self)),
            ("cinevia://review_list", Self.roundTrip(ReviewList.self)),
            ("cinevia://devices", Self.roundTrip(Listing<Device>.self)),
            ("cinevia://sources", Self.roundTrip(Listing<Source>.self)),
            ("cinevia://jobs", Self.roundTrip(Listing<Job>.self)),
            ("cinevia://titles/tit-0002", Self.roundTrip(Title.self)),
            ("cinevia://files/dat-0003/sidecar", Self.roundTrip(Sidecar.self)),
        ]
        for (uri, roundTrip) in cases {
            let text = try #require(try await r.readInto(uri: uri).first?.text)
            let w = try JSONValue.readInto(Data(text.utf8))
            let back = try roundTrip(w)
            #expect(w.deviation(from: back) == nil, "\(uri): \(w.deviation(from: back) ?? "")")
        }
    }
}
