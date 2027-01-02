import Foundation
import Testing

@testable import CineviaProtocol

#if canImport(CryptoKit)
import CryptoKit
#endif

/// Test data from protocol/openapi.yaml (scripts/examples.rb).
struct TestData: Decodable {
    struct Example: Decodable {
        var place: String
        var type: String
        var value: JSONValue
    }

    var source_sha256: String
    var schemas: [String]
    var enums: [String: [String]]
    var fields: [String: [String]]
    var errorCodes: [String]
    var reasonCodes: [String]
    var examples: [Example]

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    static func load() throws -> TestData {
        try JSONDecoder().decode(TestData.self, from: Data(contentsOf: folder.appendingPathComponent("Examples.json")))
    }
}

/// Decodes `value` as `T` and encodes it again; returns the result as a JSON value.
func roundTrip<T: Codable>(_ type: T.Type, _ value: JSONValue) throws -> JSONValue {
    let object = try WireProtocol.decode(T.self, off: value.data())
    return try JSONValue.readInto(WireProtocol.encode(object))
}

/// Schema name -> round trip. Contains every schema of the description.
let types: [String: @Sendable (JSONValue) throws -> JSONValue] = [
    "Problem": { try roundTrip(Problem.self, $0) },
    "Cursor": { try roundTrip(Cursor.self, $0) },
    "MessageValues": { try roundTrip([String: JSONValue].self, $0) },
    "Permission": { try roundTrip(Permission.self, $0) },
    "ServerInfo": { try roundTrip(ServerDetails.self, $0) },
    "Last": { try roundTrip(Last.self, $0) },
    "Health": { try roundTrip(Health.self, $0) },
    "Setup": { try roundTrip(Setup.self, $0) },
    "Update": { try roundTrip(Update.self, $0) },
    "UpdateInstall": { try roundTrip(UpdateInstall.self, $0) },
    "ChannelTrust": { try roundTrip(ChannelTrust.self, $0) },
    "ChannelCertificate": { try roundTrip(ChannelCertificate.self, $0) },
    "ChannelTrustSet": { try roundTrip(ChannelTrustSet.self, $0) },
    "RestartAnnouncement": { try roundTrip(RestartAnnouncement.self, $0) },
    "UpdateState": { try roundTrip(UpdateState.self, $0) },
    "UpdateMethod": { try roundTrip(UpdateMethod.self, $0) },
    "UpdateReason": { try roundTrip(UpdateReason.self, $0) },
    "Approval": { try roundTrip(Approval.self, $0) },
    "HealthReason": { try roundTrip(HealthReason.self, $0) },
    "SetupRequest": { try roundTrip(SetupRequest.self, $0) },
    "SetupResult": { try roundTrip(SetupResult.self, $0) },
    "Drives": { try roundTrip(Drives.self, $0) },
    "Drive": { try roundTrip(Drive.self, $0) },
    "SourceCreation": { try roundTrip(SourceCreation.self, $0) },
    "PairingWaiting": { try roundTrip(PairingWaiting.self, $0) },
    "PairingRequest": { try roundTrip(PairingRequest.self, $0) },
    "PairingProcess": { try roundTrip(PairingProcess.self, $0) },
    "Invitation": { try roundTrip(Invitation.self, $0) },
    "InvitationCreation": { try roundTrip(InvitationCreation.self, $0) },
    "NewInvitation": { try roundTrip(NewInvitation.self, $0) },
    "InvitationChallenge": { try roundTrip(InvitationChallenge.self, $0) },
    "InvitationRedemption": { try roundTrip(InvitationRedemption.self, $0) },
    "InvitationResult": { try roundTrip(InvitationResult.self, $0) },
    "MachineStatus": { try roundTrip(MachineStatus.self, $0) },
    "ServerLink": { try roundTrip(ServerLink.self, $0) },
    "SourceDisk": { try roundTrip(SourceDisk.self, $0) },
    "DiskProbe": { try roundTrip(DiskProbe.self, $0) },
    "DiskProbeList": { try roundTrip(DiskProbeList.self, $0) },
    "TransferProbe": { try roundTrip(TransferProbe.self, $0) },
    "PlayerStatus": { try roundTrip(PlayerStatus.self, $0) },
    "Demand": { try roundTrip(Demand.self, $0) },
    "PerformanceRun": { try roundTrip(PerformanceRun.self, $0) },
    "PerformanceMeasurement": { try roundTrip(PerformanceMeasurement.self, $0) },
    "PerformanceFinding": { try roundTrip(PerformanceFinding.self, $0) },
    "PerformancePlayable": { try roundTrip(PerformanceResult.Playable.self, $0) },
    "PerformanceResult": { try roundTrip(PerformanceResult.self, $0) },
    "PlaybackSample": { try roundTrip(PlaybackSample.self, $0) },
    "PlaybackStall": { try roundTrip(PlaybackStall.self, $0) },
    "PlaybackLog": { try roundTrip(PlaybackLog.self, $0) },
    "PerformanceReport": { try roundTrip(PerformanceReport.self, $0) },
    "PerformanceReportList": { try roundTrip(PerformanceReportList.self, $0) },
    "AwayInfo": { try roundTrip(AwayInfo.self, $0) },
    "AwayOffer": { try roundTrip(AwayOffer.self, $0) },
    "AwayPass": { try roundTrip(AwayPass.self, $0) },
    "AwayChange": { try roundTrip(AwayChange.self, $0) },
    "AwayCheck": { try roundTrip(AwayCheck.self, $0) },
    "PairingResult": { try roundTrip(PairingResult.self, $0) },
    "PairingConfirmation": { try roundTrip(PairingConfirmation.self, $0) },
    "Token": { try roundTrip(Token.self, $0) },
    "TokenCreation": { try roundTrip(TokenCreation.self, $0) },
    "NewToken": { try roundTrip(NewToken.self, $0) },
    "MatchStatus": { try roundTrip(MatchStatus.self, $0) },
    "ConversionStatus": { try roundTrip(ConversionStatus.self, $0) },
    "TitleKind": { try roundTrip(TitleKind.self, $0) },
    "TitleSummary": { try roundTrip(TitleSummary.self, $0) },
    "SeriesReference": { try roundTrip(SeriesReference.self, $0) },
    "Title": { try roundTrip(Title.self, $0) },
    "Identity": { try roundTrip(Identity.self, $0) },
    "Evidence": { try roundTrip(Evidence.self, $0) },
    "IdentityChange": { try roundTrip(IdentityChange.self, $0) },
    "CheckItem": { try roundTrip(CheckItem.self, $0) },
    "ResultReference": { try roundTrip(ResultReference.self, $0) },
    "SearchResult": { try roundTrip(SearchResult.self, $0) },
    "Metadata": { try roundTrip(Title.Metadata.self, $0) },
    "Genre": { try roundTrip(Genre.self, $0) },
    "GenreList": { try roundTrip(GenreList.self, $0) },
    "CatalogExport": { try roundTrip(ExportFile.self, $0) },
    "Series": { try roundTrip(Series.self, $0) },
    "SeriesList": { try roundTrip(SeriesList.self, $0) },
    "ReviewList": { try roundTrip(ReviewList.self, $0) },
    "Sidecar": { try roundTrip(Sidecar.self, $0) },
    "SidecarTitle": { try roundTrip(SidecarTitle.self, $0) },
    "FileKind": { try roundTrip(FileKind.self, $0) },
    "File": { try roundTrip(File.self, $0) },
    "FileIntegrity": { try roundTrip(FileIntegrity.self, $0) },
    "Location": { try roundTrip(Location.self, $0) },
    "Tech": { try roundTrip(Tech.self, $0) },
    "Container": { try roundTrip(Container.self, $0) },
    "VideoCodec": { try roundTrip(VideoCodec.self, $0) },
    "HDR": { try roundTrip(HDR.self, $0) },
    "AudioCodec": { try roundTrip(AudioCodec.self, $0) },
    "SubtitleFormat": { try roundTrip(SubtitleFormat.self, $0) },
    "AudioTrack": { try roundTrip(AudioTrack.self, $0) },
    "SubtitleTrack": { try roundTrip(SubtitleTrack.self, $0) },
    "SubtitleImages": { try roundTrip(SubtitleImages.self, $0) },
    "Chapter": { try roundTrip(ChapterInfo.self, $0) },
    "Source": { try roundTrip(Source.self, $0) },
    "OrphanedSidecar": { try roundTrip(OrphanedSidecar.self, $0) },
    "KeptFiles": { try roundTrip(KeptFiles.self, $0) },
    "SourceLink": { try roundTrip(SourceLink.self, $0) },
    "OrphanedSidecarItem": { try roundTrip(OrphanedSidecar.Entry.self, $0) },
    "SourceFindings": { try roundTrip(SourceFindings.self, $0) },
    "Still": { try roundTrip(Still.self, $0) },
    "StillList": { try roundTrip(StillList.self, $0) },
    "StillDiscarded": { try roundTrip(StillDiscarded.self, $0) },
    "SourceFinding": { try roundTrip(SourceFinding.self, $0) },
    "Cleanup": { try roundTrip(Cleanup.self, $0) },
    "MediaKind": { try roundTrip(MediaKind.self, $0) },
    "SourceItem": { try roundTrip(SourceItem.self, $0) },
    "SourceContent": { try roundTrip(SourceContent.self, $0) },
    "DiscImageFolder": { try roundTrip(DiscImageFolder.self, $0) },
    "Me": { try roundTrip(Me.self, $0) },
    "AuditItem": { try roundTrip(AuditItem.self, $0) },
    "ScanRequest": { try roundTrip(ScanRequest.self, $0) },
    "DeviceKind": { try roundTrip(DeviceKind.self, $0) },
    "Capabilities": { try roundTrip(Capabilities.self, $0) },
    "CapabilityRule": { try roundTrip(CapabilityRule.self, $0) },
    "RuleCondition": { try roundTrip(RuleCondition.self, $0) },
    "RuleOutcome": { try roundTrip(RuleOutcome.self, $0) },
    "Device": { try roundTrip(Device.self, $0) },
    "DeviceChange": { try roundTrip(DeviceChange.self, $0) },
    "PlaybackState": { try roundTrip(PlaybackState.self, $0) },
    "PlaybackStart": { try roundTrip(PlaybackStart.self, $0) },
    "ControlCommand": { try roundTrip(ControlCommand.self, $0) },
    "CommandAck": { try roundTrip(CommandAck.self, $0) },
    "PlaybackProgress": { try roundTrip(PlaybackProgress.self, $0) },
    "ListItem": { try roundTrip(ListItem.self, $0) },
    "ListChanged": { try roundTrip(ListChanged.self, $0) },
    "Profile": { try roundTrip(Profile.self, $0) },
    "ChildChange": { try roundTrip(ChildChange.self, $0) },
    "ChildCreation": { try roundTrip(ChildCreation.self, $0) },
    "ChildRelease": { try roundTrip(ChildRelease.self, $0) },
    "ChildDayRule": { try roundTrip(ChildDayRule.self, $0) },
    "ChildTimes": { try roundTrip(ChildTimes.self, $0) },
    "ChildToday": { try roundTrip(ChildToday.self, $0) },
    "ChildTodayChange": { try roundTrip(ChildTodayChange.self, $0) },
    "KidsArea": { try roundTrip(KidsArea.self, $0) },
    "KidsAreaChange": { try roundTrip(KidsAreaChange.self, $0) },
    "KidsUnlock": { try roundTrip(KidsUnlock.self, $0) },
    "ReleaseChange": { try roundTrip(ReleaseChange.self, $0) },
    "ReleaseEntry": { try roundTrip(ReleaseEntry.self, $0) },
    "UnratedEntry": { try roundTrip(UnratedEntry.self, $0) },
    "ProfileCreation": { try roundTrip(ProfileCreation.self, $0) },
    "ProfileChange": { try roundTrip(ProfileChange.self, $0) },
    "ProfileSelection": { try roundTrip(ProfileSelection.self, $0) },
    "ProfileChanged": { try roundTrip(ProfileChanged.self, $0) },
    "ProgressMessage": { try roundTrip(ProgressMessage.self, $0) },
    "Offset": { try roundTrip(Offset.self, $0) },
    "OffsetMessage": { try roundTrip(OffsetMessage.self, $0) },
    "NegotiateRequest": { try roundTrip(NegotiateRequest.self, $0) },
    "NegotiateResponse": { try roundTrip(NegotiateResponse.self, $0) },
    "Offer": { try roundTrip(Offer.self, $0) },
    "Reason": { try roundTrip(Reason.self, $0) },
    "JobKind": { try roundTrip(JobKind.self, $0) },
    "JobStatus": { try roundTrip(JobStatus.self, $0) },
    "JobCreation": { try roundTrip(JobCreation.self, $0) },
    "JobBatch": { try roundTrip(JobBatch.self, $0) },
    "BatchResult": { try roundTrip(BatchResult.self, $0) },
    "Enqueue": { try roundTrip(Enqueue.self, $0) },
    "EnqueueResult": { try roundTrip(EnqueueResult.self, $0) },
    "Settings": { try roundTrip(ServerSettings.self, $0) },
    "BackupChecked": { try roundTrip(BackupChecked.self, $0) },
    "IngestStatus": { try roundTrip(IngestStatus.self, $0) },
    "SettingsChange": { try roundTrip(SettingsChange.self, $0) },
    "JobOverview": { try roundTrip(JobOverview.self, $0) },
    "Job": { try roundTrip(Job.self, $0) },
    "JobClaim": { try roundTrip(JobClaim.self, $0) },
    "ConverterStatus": { try roundTrip(ConverterStatus.self, $0) },
    "JobMessage": { try roundTrip(JobMessage.self, $0) },
    "Event": { try roundTrip(Event.self, $0) },
    "List<Chapter>": { try roundTrip(Listing<ChapterInfo>.self, $0) },
    "List<PairingWaiting>": { try roundTrip(Listing<PairingWaiting>.self, $0) },
    "CheckReport": { try roundTrip(CheckReport.self, $0) },
    "List<CheckReport>": { try roundTrip(Listing<CheckReport>.self, $0) },
    "List<AuditItem>": { try roundTrip(Listing<AuditItem>.self, $0) },
    "List<Job>": { try roundTrip(Listing<Job>.self, $0) },
    "List<File>": { try roundTrip(Listing<File>.self, $0) },
    "List<PlaybackProgress>": { try roundTrip(Listing<PlaybackProgress>.self, $0) },
    "List<Device>": { try roundTrip(Listing<Device>.self, $0) },
    "List<ListItem>": { try roundTrip(Listing<ListItem>.self, $0) },
    "List<Profile>": { try roundTrip(Listing<Profile>.self, $0) },
    "List<Source>": { try roundTrip(Listing<Source>.self, $0) },
    "List<Token>": { try roundTrip(Listing<Token>.self, $0) },
    "List<SubtitleTrack>": { try roundTrip(Listing<SubtitleTrack>.self, $0) },
    "CheckLevel": { try roundTrip(CheckLevel.self, $0) },
    "CheckResult": { try roundTrip(CheckResult.self, $0) },
    "CheckSummary": { try roundTrip(CheckSummary.self, $0) },
    "Duplicates": { try roundTrip(Duplicates.self, $0) },
    "ImageAttribution": { try roundTrip(ImageAttribution.self, $0) },
    "DuplicatesDecision": { try roundTrip(DuplicatesDecision.self, $0) },
    "DuplicatesResult": { try roundTrip(DuplicatesResult.self, $0) },
]

func key<K: CodingKey & CaseIterable>(_: K.Type) -> [String] { K.allCases.map(\.stringValue).sorted() }

/// Object path of the description -> field names of the Swift type.
let fields: [String: [String]] = [
    "Problem": key(Problem.CodingKeys.self),
    "Problem.fields[]": key(Problem.FieldError.CodingKeys.self),
    "ServerInfo": key(ServerDetails.CodingKeys.self),
    "ServerInfo.software": key(Program.CodingKeys.self),
    "Last": key(Last.CodingKeys.self),
    "Health": key(Health.CodingKeys.self),
    "SetupRequest": key(SetupRequest.CodingKeys.self),
    "Update": key(Update.CodingKeys.self),
    "UpdateInstall": key(UpdateInstall.CodingKeys.self),
    "ChannelTrust": key(ChannelTrust.CodingKeys.self),
    "ChannelCertificate": key(ChannelCertificate.CodingKeys.self),
    "ChannelTrustSet": key(ChannelTrustSet.CodingKeys.self),
    "RestartAnnouncement": key(RestartAnnouncement.CodingKeys.self),
    "Approval": key(Approval.CodingKeys.self),
    "SetupResult": key(SetupResult.CodingKeys.self),
    "Drives": key(Drives.CodingKeys.self),
    "Drive": key(Drive.CodingKeys.self),
    "Drive.suggestions[]": key(Drive.Suggestion.CodingKeys.self),
    "SourceCreation": key(SourceCreation.CodingKeys.self),
    "PairingWaiting": key(PairingWaiting.CodingKeys.self),
    "PairingRequest": key(PairingRequest.CodingKeys.self),
    "PairingRequest.client": key(Program.CodingKeys.self),
    "PairingProcess": key(PairingProcess.CodingKeys.self),
    "Invitation": key(Invitation.CodingKeys.self),
    "InvitationCreation": key(InvitationCreation.CodingKeys.self),
    "NewInvitation": key(NewInvitation.CodingKeys.self),
    "InvitationChallenge": key(InvitationChallenge.CodingKeys.self),
    "InvitationRedemption": key(InvitationRedemption.CodingKeys.self),
    "InvitationResult": key(InvitationResult.CodingKeys.self),
    "MachineStatus": key(MachineStatus.CodingKeys.self),
    "ServerLink": key(ServerLink.CodingKeys.self),
    "SourceDisk": key(SourceDisk.CodingKeys.self),
    "DiskProbe": key(DiskProbe.CodingKeys.self),
    "DiskProbeList": key(DiskProbeList.CodingKeys.self),
    "TransferProbe": key(TransferProbe.CodingKeys.self),
    "PlayerStatus": key(PlayerStatus.CodingKeys.self),
    "Demand": key(Demand.CodingKeys.self),
    "PerformanceRun": key(PerformanceRun.CodingKeys.self),
    "PerformanceMeasurement": key(PerformanceMeasurement.CodingKeys.self),
    "PerformanceFinding": key(PerformanceFinding.CodingKeys.self),
    "PerformancePlayable": key(PerformanceResult.Playable.CodingKeys.self),
    "PerformanceResult": key(PerformanceResult.CodingKeys.self),
    "PlaybackSample": key(PlaybackSample.CodingKeys.self),
    "PlaybackStall": key(PlaybackStall.CodingKeys.self),
    "PlaybackLog": key(PlaybackLog.CodingKeys.self),
    "PerformanceReport": key(PerformanceReport.CodingKeys.self),
    "PerformanceReportList": key(PerformanceReportList.CodingKeys.self),
    "AwayInfo": key(AwayInfo.CodingKeys.self),
    "AwayOffer": key(AwayOffer.CodingKeys.self),
    "AwayPass": key(AwayPass.CodingKeys.self),
    "AwayChange": key(AwayChange.CodingKeys.self),
    "AwayCheck": key(AwayCheck.CodingKeys.self),
    "PairingResult": key(PairingResult.CodingKeys.self),
    "PairingConfirmation": key(PairingConfirmation.CodingKeys.self),
    "Token": key(Token.CodingKeys.self),
    "TokenCreation": key(TokenCreation.CodingKeys.self),
    "NewToken": key(NewToken.CodingKeys.self),
    "TitleSummary": key(TitleSummary.CodingKeys.self),
    "SeriesReference": key(SeriesReference.CodingKeys.self),
    "Title": key(Title.CodingKeys.self),
    "Title.images": key(Title.Images.CodingKeys.self),
    "ImageAttribution": key(ImageAttribution.CodingKeys.self),
    "Metadata": key(Title.Metadata.CodingKeys.self),
    "Genre": key(Genre.CodingKeys.self),
    "GenreList": key(GenreList.CodingKeys.self),
    "CatalogExport": key(ExportFile.CodingKeys.self),
    "Identity": key(Identity.CodingKeys.self),
    "Evidence": key(Evidence.CodingKeys.self),
    "IdentityChange": key(IdentityChange.CodingKeys.self),
    "CheckItem": key(CheckItem.CodingKeys.self),
    "ResultReference": key(ResultReference.CodingKeys.self),
    "CheckItem.candidates[]": key(CheckItem.Candidate.CodingKeys.self),
    "CheckItem.candidates[].reasons[]": key(CheckItem.Candidate.Reason.CodingKeys.self),
    "SearchResult": key(SearchResult.CodingKeys.self),
    "Series": key(Series.CodingKeys.self),
    "Series.seasons[]": key(Series.Season.CodingKeys.self),
    "Metadata.families[]": key(GenreFamilyShort.CodingKeys.self),
    "SeriesList": key(SeriesList.CodingKeys.self),
    "ReviewList": key(ReviewList.CodingKeys.self),
    "ReviewList.per_status": key(ReviewList.PerStatus.CodingKeys.self),
    "Duplicates": key(Duplicates.CodingKeys.self),
    "DuplicatesDecision": key(DuplicatesDecision.CodingKeys.self),
    "DuplicatesResult": key(DuplicatesResult.CodingKeys.self),
    "Sidecar": key(Sidecar.CodingKeys.self),
    "Sidecar.file": key(Sidecar.SidecarFile.CodingKeys.self),
    "Sidecar.file.conversion": key(Sidecar.SidecarConversion.CodingKeys.self),
    "Sidecar.file.tech": key(Tech.CodingKeys.self),
    "SidecarTitle": key(SidecarTitle.CodingKeys.self),
    "File": key(File.CodingKeys.self),
    "FileIntegrity": key(FileIntegrity.CodingKeys.self),
    "FileIntegrity.damage[]": key(FileIntegrity.Damage.CodingKeys.self),
    "Location": key(Location.CodingKeys.self),
    "Tech": key(Tech.CodingKeys.self),
    "Tech.playlist": key(Tech.Playlist.CodingKeys.self),
    "Tech.video": key(Tech.Video.CodingKeys.self),
    "AudioTrack": key(AudioTrack.CodingKeys.self),
    "SubtitleTrack": key(SubtitleTrack.CodingKeys.self),
    "SubtitleImages": key(SubtitleImages.CodingKeys.self),
    "SubtitleImages.resolution": key(Resolution.CodingKeys.self),
    "SubtitleImages.items[]": key(SubtitleImages.Entry.CodingKeys.self),
    "Chapter": key(ChapterInfo.CodingKeys.self),
    "Source": key(Source.CodingKeys.self),
    "Source.bandwidth[]": key(Source.Bandwidth.CodingKeys.self),
    "OrphanedSidecar": key(OrphanedSidecar.CodingKeys.self),
    "KeptFiles": key(KeptFiles.CodingKeys.self),
    "SourceLink": key(SourceLink.CodingKeys.self),
    "OrphanedSidecarItem": key(OrphanedSidecar.Entry.CodingKeys.self),
    "SourceFindings": key(SourceFindings.CodingKeys.self),
    "Still": key(Still.CodingKeys.self),
    "StillList": key(StillList.CodingKeys.self),
    "StillDiscarded": key(StillDiscarded.CodingKeys.self),
    "SourceFinding": key(SourceFinding.CodingKeys.self),
    "SourceFinding.candidate": key(SourceFinding.Candidate.CodingKeys.self),
    "Cleanup": key(Cleanup.CodingKeys.self),
    "Cleanup.remains[]": key(Cleanup.Remains.CodingKeys.self),
    "SourceItem": key(SourceItem.CodingKeys.self),
    "SourceContent": key(Listing<SourceItem>.CodingKeys.self),
    "DiscImageFolder": key(DiscImageFolder.CodingKeys.self),
    "Me": key(Me.CodingKeys.self),
    "AuditItem": key(AuditItem.CodingKeys.self),
    "DiscImageFolder.items[]": key(DiscImageFolder.Entry.CodingKeys.self),
    "ScanRequest": key(ScanRequest.CodingKeys.self),
    "Capabilities": key(Capabilities.CodingKeys.self),
    "Capabilities.max_resolution": key(Resolution.CodingKeys.self),
    "CapabilityRule": key(CapabilityRule.CodingKeys.self),
    "RuleCondition": key(RuleCondition.CodingKeys.self),
    "RuleCondition.from_resolution": key(Resolution.CodingKeys.self),
    "RuleOutcome": key(RuleOutcome.CodingKeys.self),
    "Device": key(Device.CodingKeys.self),
    "DeviceChange": key(DeviceChange.CodingKeys.self),
    "PlaybackState": key(PlaybackState.CodingKeys.self),
    "PlaybackStart": key(PlaybackStart.CodingKeys.self),
    "ControlCommand": key(ControlCommand.CodingKeys.self),
    "CommandAck": key(CommandAck.CodingKeys.self),
    "PlaybackProgress": key(PlaybackProgress.CodingKeys.self),
    "ListItem": key(ListItem.CodingKeys.self),
    "ListItem.title": key(TitleSummary.CodingKeys.self),
    "ListChanged": key(ListChanged.CodingKeys.self),
    "Profile": key(Profile.CodingKeys.self),
    "ChildChange": key(ChildChange.CodingKeys.self),
    "ChildCreation": key(ChildCreation.CodingKeys.self),
    "ChildRelease": key(ChildRelease.CodingKeys.self),
    "ChildDayRule": key(ChildDayRule.CodingKeys.self),
    "ChildTimes": key(ChildTimes.CodingKeys.self),
    "ChildToday": key(ChildToday.CodingKeys.self),
    "ChildTodayChange": key(ChildTodayChange.CodingKeys.self),
    "KidsArea": key(KidsArea.CodingKeys.self),
    "KidsAreaChange": key(KidsAreaChange.CodingKeys.self),
    "KidsUnlock": key(KidsUnlock.CodingKeys.self),
    "ReleaseChange": key(ReleaseChange.CodingKeys.self),
    "ReleaseEntry": key(ReleaseEntry.CodingKeys.self),
    "UnratedEntry": key(UnratedEntry.CodingKeys.self),
    "ProfileCreation": key(ProfileCreation.CodingKeys.self),
    "ProfileChange": key(ProfileChange.CodingKeys.self),
    "ProfileSelection": key(ProfileSelection.CodingKeys.self),
    "ProfileChanged": key(ProfileChanged.CodingKeys.self),
    "ProgressMessage": key(ProgressMessage.CodingKeys.self),
    "Offset": key(Offset.CodingKeys.self),
    "OffsetMessage": key(OffsetMessage.CodingKeys.self),
    "NegotiateRequest": key(NegotiateRequest.CodingKeys.self),
    "NegotiateResponse": key(NegotiateResponse.CodingKeys.self),
    "NegotiateResponse.rejected[]": key(NegotiateResponse.Rejection.CodingKeys.self),
    "NegotiateResponse.suggestion": key(NegotiateResponse.Suggestion.CodingKeys.self),
    "Offer": key(Offer.CodingKeys.self),
    "Offer.audio[]": key(Offer.Audio.CodingKeys.self),
    "Offer.subtitles[]": key(Offer.Subtitle.CodingKeys.self),
    "Reason": key(Reason.CodingKeys.self),
    "JobCreation": key(JobCreation.CodingKeys.self),
    "JobBatch": key(JobBatch.CodingKeys.self),
    "BatchResult": ["items", "new", "rejected"],
    "BatchResult.rejected[]": key(BatchResult.Rejection.CodingKeys.self),
    "Enqueue": ["cap", "parameter", "probe", "thumbnails"],
    "EnqueueResult": key(EnqueueResult.CodingKeys.self),
    "EnqueueResult.title[]": key(EnqueueResult.Entry.CodingKeys.self),
    "EnqueueResult.rejected[]": key(BatchResult.Rejection.CodingKeys.self),
    "EnqueueResult.skipped[]": key(EnqueueResult.Skipped.CodingKeys.self),
    "Settings": key(ServerSettings.CodingKeys.self),
    "Settings.backup_restored": key(BackupRestored.CodingKeys.self),
    "BackupChecked": key(BackupChecked.CodingKeys.self),
    "IngestStatus": key(IngestStatus.CodingKeys.self),
    "SettingsChange": key(SettingsChange.CodingKeys.self),
    "JobOverview": key(JobOverview.CodingKeys.self),
    "JobOverview.free[]": key(JobOverview.Free.CodingKeys.self),
    "JobOverview.integrity": key(JobOverview.IntegrityStatus.CodingKeys.self),
    "JobOverview.companion_audio": key(JobOverview.CompanionAudioStatus.CodingKeys.self),
    "JobCreation.target": key(ConversionTarget.CodingKeys.self),
    "JobCreation.target.max_resolution": key(Resolution.CodingKeys.self),
    "Job": key(Job.CodingKeys.self),
    "Job.result": key(Job.Outcome.CodingKeys.self),
    "JobClaim": key(JobClaim.CodingKeys.self),
    "ConverterStatus": key(ConverterStatus.CodingKeys.self),
    "JobClaim.supports": key(JobClaim.Can.CodingKeys.self),
    "JobClaim.supports.resolution_max": key(Resolution.CodingKeys.self),
    "JobClaim.converter": key(Program.CodingKeys.self),
    "ConverterStatus.converter": key(Program.CodingKeys.self),
    "JobMessage": key(JobMessage.CodingKeys.self),
    "Event": key(Event.CodingKeys.self),
    "CheckReport": key(CheckReport.CodingKeys.self),
    "CheckReport.device": key(CheckReport.Device.CodingKeys.self),
    "CheckReport.software": key(CheckReport.Software.CodingKeys.self),
    "CheckReport.deviations[]": key(CheckReport.Deviation.CodingKeys.self),
    "CheckReport.not_checked[]": key(CheckReport.NotChecked.CodingKeys.self),
    "CheckSummary": key(CheckSummary.CodingKeys.self),
]

func values<T: OpenEnum>(_: T.Type) -> [String] { T.known.map(\.rawValue) }

/// Enum of the description (path) -> known values of the Swift type.
let enums: [String: [String]] = [
    "Permission": values(Permission.self),
    "ServerInfo.extensions[]": values(Extension.self),
    "Invitation.status": values(InvitationStatus.self),
    "AwayCheck.status": values(AwayCheckStatus.self),
    "PairingProcess.status": values(PairingStatus.self),
    "Setup": values(Setup.self),
    "UpdateState": values(UpdateState.self),
    "UpdateMethod": values(UpdateMethod.self),
    "UpdateReason": values(UpdateReason.self),
    "ChannelTrust.kind": values(ChannelTrustKind.self),
    "ChannelTrust.source": values(ChannelTrustSource.self),
    "HealthReason": values(HealthReason.self),
    "MatchStatus": values(MatchStatus.self),
    "DuplicatesDecision.decision": values(DuplicatesDecision.Choice.self),
    "DuplicatesResult.decision": values(DuplicatesDecision.Choice.self),
    "TitleKind": values(TitleKind.self),
    "Identity.origin": values(Origin.self),
    "Evidence.field": values(EvidenceField.self),
    "Evidence.source": values(Origin.self),
    "CheckItem.candidates[].source": values(Origin.self),
    "FileKind": values(FileKind.self),
    "File.role": values(FileRole.self),
    "File.origin": values(FileOrigin.self),
    "Tech.disc_format": values(DiscFormat.self),
    "Sidecar.file.origin": values(FileOrigin.self),
    "Capabilities.frame_rate_smoothing": values(Smoothing.self),
    "Container": values(Container.self),
    "VideoCodec": values(VideoCodec.self),
    "HDR": values(HDR.self),
    "AudioCodec": values(AudioCodec.self),
    "SubtitleFormat": values(SubtitleFormat.self),
    "SubtitleTrack.offered[]": values(SubtitleOutput.self),
    "Source.kind": values(SourcesKind.self),
    "KeptFiles.reason": values(KeptFilesReason.self),
    "SourceLink.kind": values(SourceLinkKind.self),
    "SourceLink.reason": values(SourceLinkReason.self),
    "MediaKind": values(MediaKind.self),
    "DeviceKind": values(DeviceKind.self),
    "Device.status": values(DeviceStatus.self),
    "PlaybackState.status": values(PlaybackStatus.self),
    "ControlCommand.command": values(DeviceCommand.self),
    "NegotiateResponse.suggestion.action": values(SuggestionAction.self),
    "Offer.kind": values(OfferKind.self),
    "Offer.protocol": values(PlaybackMethod.self),
    "Offer.subtitles[].mode": values(SubtitleGone.self),
    "Offer.suitability": values(Suitability.self),
    "JobKind": values(JobKind.self),
    "JobStatus": values(JobStatus.self),
    "Event.type": values(EventType.self),
    "ProfileChanged.kind": values(ProfileChanged.Kind.self),
    "ChildRelease.rule": values(ReleaseRule.self),
    "ChildTimes.unit": values(TimeUnit.self),
    "ChildToday.reason": values(TimeReason.self),
    "ReleaseChange.rule": values(ReleaseRule.self),
    "ReleaseEntry.rule": values(ReleaseRule.self),
    "CheckLevel": values(CheckLevel.self),
    "CheckResult": values(CheckResult.self),
    "CheckReport.deviations[].severity": values(DeviationSeverity.self),
    "CheckReport.menus": [CheckResult.notChecked.rawValue],
    "Settings.conversion_order": ServerSettings.orders,
    "BackupChecked.result": [BackupChecked.ok, BackupChecked.failure],
    "SettingsChange.conversion_order": ServerSettings.orders,
    "JobOverview.waiting_on": JobOverview.waitReasons,
    "PlayerStatus.link": values(PlayerStatus.Link.self),
    "Demand.kind": values(Demand.Class.self),
    "DiskProbe.failure": ["unreachable", "no_files", "read_error", "timeout"],
    "PerformanceFinding.code": values(PerformanceFinding.Code.self),
    "PerformanceFinding.area": values(PerformanceFinding.Area.self),
    "PerformanceFinding.weight": values(PerformanceFinding.Weight.self),
    "PerformancePlayable.kind": values(Demand.Class.self),
    "PerformancePlayable.grade": values(PerformanceResult.Grade.self),
    "PlaybackStall.cause": values(PlaybackStall.Cause.self),
    "PerformanceReport.kind": values(PerformanceReport.Kind.self),
    "FileIntegrity.state": values(FileIntegrity.State.self),
    "JobOverview.integrity.paused": JobOverview.IntegrityStatus.pausedValues,
    "JobOverview.companion_audio.paused": JobOverview.CompanionAudioStatus.pausedValues,
    "TitleSummary.available_reason": TitleSummary.availableReasons,
    "TitleSummary.formats[]": TitleSummary.formatValues,
    "Still.approval": Still.approvals,
    "TitleSummary.match_reason": values(MatchReason.self),
    "SourceItem.available_reason": TitleSummary.availableReasons,
    "SourceItem.sidecar": SourceItem.sidecarValues,
    "OrphanedSidecarItem.attached[]": OrphanedSidecar.Entry.hangsValues,
    "SourceFinding.reason": SourceFinding.reasonValues,
    "SourceFinding.suggestion": SourceFinding.suggestionValues,
    "SourceFinding.candidate.matches": SourceFinding.Candidate.matchesValues,
]

@Suite("Examples from openapi.yaml")
struct ExampleTests {
    let data: TestData

    init() throws { data = try TestData.load() }

    @Test func testDataAreCurrent() throws {
        #if canImport(CryptoKit)
        let source = TestData.folder.appendingPathComponent("../../../protocol/openapi.yaml").standardized
        let hash = SHA256.hash(data: try Data(contentsOf: source)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == data.source_sha256, "openapi.yaml changed: run ruby scripts/examples.rb")
        #endif
    }

    @Test func everyExampleRunningUnchangedThrough() throws {
        #expect(data.examples.count >= 77)
        for b in data.examples {
            guard let f = types[b.type] else {
                Issue.record("\(b.place): no Swift type for \(b.type)")
                continue
            }
            do {
                let back = try f(b.value)
                if let deviation = b.value.deviation(from: back) {
                    Issue.record("\(b.place) (\(b.type)): \(deviation)")
                }
            } catch {
                Issue.record("\(b.place) (\(b.type)): \(error)")
            }
        }
    }

    @Test func everySchemaHasOneType() {
        let missing = data.schemas.filter { types[$0] == nil }
        #expect(missing.isEmpty, "Without a Swift type: \(missing)")
    }

    @Test func fieldsLikeInTheDescription() {
        for (path, expected) in data.fields.sorted(by: { $0.key < $1.key }) {
            guard let actual = fields[path] else {
                Issue.record("\(path): no Swift type assigned")
                continue
            }
            #expect(actual == expected, "\(path): Swift \(actual), description \(expected)")
        }
        let surplus = Set(fields.keys).subtracting(data.fields.keys)
        #expect(surplus.isEmpty, "Not in the description: \(surplus)")
    }

    @Test func enumsComplete() {
        for (path, expected) in data.enums.sorted(by: { $0.key < $1.key }) {
            #expect(enums[path] == expected, "\(path): Swift \(enums[path] ?? []), description \(expected)")
        }
        #expect(Set(enums.keys) == Set(data.enums.keys))
        #expect(values(ErrorCode.self) == data.errorCodes)
        #expect(values(ReasonCode.self) == data.reasonCodes)
    }
}

@Suite("Protocol rules")
struct RuleTests {
    func json(_ s: String) throws -> JSONValue { try JSONValue.readInto(Data(s.utf8)) }

    @Test func unknownEnumValuesRemainPreserved() throws {
        // Conformance G2: a client of today reads values of a later v2.x.
        let raw = try json(#"{"id":"tit-9","kind":"documentation","title":"X","status":"verified","available":true}"#)
        let t = try raw.asValue(TitleSummary.self)
        #expect(t.kind.rawValue == "documentation" && !t.kind.isKnown)
        #expect(t.status.rawValue == "verified")
        #expect(TitleKind.movie.isKnown)
        #expect(try JSONValue.off(t) == raw)
    }

    @Test func unknownFieldsAreIgnores() throws {
        let raw = try json(#"{"number":1,"start":0,"title":"Chapter 1","new_in_v2_3":{"x":1}}"#)
        let k = try raw.asValue(ChapterInfo.self)
        #expect(k == ChapterInfo(number: 1, start: 0, title: "Chapter 1"))
    }

    @Test func nullAndMissingAreEqual() throws {
        let withNull = try json(#"{"track":2,"codec":"ac3","core":null,"language":"de"}"#)
        let a = try withNull.asValue(AudioTrack.self)
        #expect(a.core == nil)
        // The server omits fields without a value.
        #expect(try JSONValue.off(a) == json(#"{"track":2,"codec":"ac3","language":"de"}"#))
    }

    @Test func identityChangeDistinguishesNullAndMissing() throws {
        let a = try json(#"{"tmdb_id":38541,"wikidata_id":null,"locked":true}"#).asValue(IdentityChange.self)
        #expect(a.tmdbId == .set(38541))
        #expect(a.wikidataId == .delete)
        #expect(a.year == .unchanged)
        #expect(a.series == .unchanged)
        #expect(try JSONValue.off(a) == json(#"{"tmdb_id":38541,"wikidata_id":null,"locked":true}"#))
        let empty = IdentityChange(series: nil)
        #expect(try JSONValue.off(empty) == json(#"{"series":null}"#))
    }

    @Test func errorKeepsFurtherFields() throws {
        let raw = try json(#"{"type":"about:blank","title":"Conflict","status":409,"code":"scan_running","job_id":"job-3","new":[1,2]}"#)
        let f = try raw.asValue(Problem.self)
        #expect(f.code == .scanRunning && f.jobId == "job-3")
        #expect(f.further["new"] == [1, 2])
        #expect(try JSONValue.off(f) == raw)
        let new = Problem(status: 404, code: .notFound, detail: "Title tit-9 does not exist")
        #expect(new.title == "Not Found" && new.type == "about:blank")
    }

    @Test func momentsRemainLikeWritten() throws {
        let raw = try json(#"{"command_id":"b","device_id":"g","delivered_at":"2026-11-08T20:15:02.250+01:00"}"#)
        #expect(try JSONValue.off(raw.asValue(CommandAck.self)) == raw)
    }

    @Test func eventDataAsType() throws {
        let e = Event(id: "1", type: .progressChanged, time: "2026-11-08T21:02:11Z",
                         data: ["title_id": "tit-0001", "position": 2712.4, "watched": false, "changed_at": "2026-11-08T21:02:11Z"])
        let f = try e.data(asValue: PlaybackProgress.self)
        #expect(f.position == 2712.4 && f.titleId == "tit-0001")
    }

    @Test func sidecarName() {
        #expect(WireProtocol.sidecarName(for: "The Divide (2011).mkv") == "The Divide (2011).mkv.cinevia.json")
        #expect(Sidecar.formatName == "library-sidecar")
    }

    @Test func checkReportRules() {
        var b = CheckReport(fileId: "dat-0001", checkedAt: "2026-11-08T19:42:00Z",
                             device: .init(model: "Apple TV 4K (3rd generation)"),
                             software: .init(name: "Cinevia", version: "1.2.0 (412)"),
                             levels: [.inner], result: .passed)
        #expect(b.conflict == nil && b.short == nil)
        b.result = .deviations
        #expect(b.conflict != nil)
        b.deviations = [.init(feature: "frame_rate", expected: .number(23.976), actual: .number(59.94))]
        #expect(b.conflict == nil)
        b.menus = .passed
        #expect(b.conflict != nil)
        var c = b
        c.levels = [.outer]
        c.software.system = "tvOS 26.1"
        #expect(c.key == b.key)
        c.software.version = "1.2.1 (420)"
        #expect(c.key != b.key)
        b.id = "pb-0001"
        #expect(b.short?.reportId == "pb-0001" && b.short?.result == .deviations)
    }

    @Test func encodingWithoutSlashMask() throws {
        let k = ChapterInfo(number: 1, start: 0, preview: "/api/v2/files/dat-0001/chapters/1.jpg")
        let text = String(decoding: try WireProtocol.encode(k), as: UTF8.self)
        #expect(text == #"{"number":1,"preview":"/api/v2/files/dat-0001/chapters/1.jpg","start":0}"#)
    }
}

@Suite("Language codes")
struct LanguageCodeTests {
    @Test func normalizedOnBibliographic() {
        for e in ["de", "DE", "deu", "ger", "GER", "de-DE", "de_AT"] { #expect(LanguageCode.normalize(e) == "ger", "\(e)") }
        #expect(LanguageCode.normalize("en") == "eng" && LanguageCode.normalize("eng") == "eng")
        #expect(LanguageCode.normalize("fra") == "fre" && LanguageCode.normalize("fr") == "fre")
        #expect(LanguageCode.normalize("zh-Hans-CN") == "chi")
        #expect(LanguageCode.normalize("iw") == "heb")
        #expect(LanguageCode.normalize("und") == "und" && LanguageCode.normalize("qaa") == "qaa")   // language-check: german-data (ISO 639 "und")
        #expect(LanguageCode.normalize("") == nil)
        #expect(LanguageCode.fromTwoLetters.count == 182)
        #expect(LanguageCode.terminologicalTooBibliographic.count == 20)
        // The B form is unique: every two-letter language has its own code.
        #expect(Set(LanguageCode.fromTwoLetters.values).count == 182)
        #expect(Set(LanguageCode.terminologicalTooBibliographic.values).isSubset(of: Set(LanguageCode.fromTwoLetters.values)))
    }

    @Test func comparisonAndWayBack() {
        #expect(LanguageCode.equal("de", "deu") && LanguageCode.equal("ger", "de-CH") && LanguageCode.equal("EN", "eng"))
        #expect(!LanguageCode.equal("de", "en") && !LanguageCode.equal(nil, "de") && !LanguageCode.equal("", ""))
        #expect(LanguageCode.twoLetters("ger") == "de" && LanguageCode.twoLetters("deu") == "de")
        #expect(LanguageCode.twoLetters("und") == nil)   // language-check: german-data (ISO 639 "und")
    }

    /// Output examples in openapi.yaml name languages in the B form.
    @Test func examplesInBibliographicForm() throws {
        let data = try TestData.load()
        var found = 0
        func check(_ w: JSONValue, _ path: String) {
            switch w {
            case .object(let o):
                for (k, v) in o {
                    if ["language", "audio_language", "subtitle_language"].contains(k), case .text(let t) = v {
                        found += 1
                        #expect(t.count == 3 && LanguageCode.normalize(t) == t, "\(path).\(k) = \(t)")
                    }
                    check(v, "\(path).\(k)")
                }
            case .list(let l): for (i, v) in l.enumerated() { check(v, "\(path)[\(i)]") }
            default: break
            }
        }
        for b in data.examples where !b.place.contains("request") { check(b.value, b.place) }
        #expect(found >= 10)
    }
}
