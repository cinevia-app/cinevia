import CineviaProtocol
import NIOConcurrencyHelpers
import NIOHTTP1

/// Where a connection came in. `away` is the separate port that may be reachable from the internet (configuration
/// `awayPort`, off by default). Everything not listed here does not exist on that port: setup, pairing, tokens, sources,
/// settings, update, jobs, devices, MCP, web client and the v1 API.
enum Entrance: Sendable { case home, away }

extension Target {
    /// Routes of the away port: read the catalog, play, own playback position and lists.
    func reachableAway(_ m: HTTPMethod) -> Bool {
        let reads = m == .GET || m == .HEAD
        switch self {
        case .server, .titleList, .genres, .series, .seriesEpisodes, .seriesImage, .title, .variants, .image, .file,
             .stream, .hls, .content, .titleStream, .chapters, .offset, .subtitles, .subtitleTrack, .subtitleImage,
             .continueWatching, .list, .me: return reads
        case .titleProgress, .listItem: return reads || m == .PUT || m == .DELETE
        case .negotiate, .meRenew, .invitationChallenge, .invitationRedeem: return m == .POST
        default: return false
        }
    }
}

extension Target {
    /// The only thing that answers on the away port without a token: redeeming an invitation.
    var isInvitation: Bool { self == .invitationChallenge || self == .invitationRedeem }
}

extension AccessGrant.Token {
    /// Permissions that count on the away port, whatever else the token may do at home.
    static let permissionsAway: [Permission] = [.read, .play]

    /// The token as it applies at this entrance; nil if it is not released for it.
    func at(_ e: Entrance) -> AccessGrant.Token? {
        guard e == .away else { return self }
        guard away else { return nil }
        var t = self
        t.permissions = permissions.filter(Self.permissionsAway.contains)
        return t
    }
}

extension RequestHandler {
    /// A file as this entrance shows it: away the file name, but not the folders of the storage at home.
    func shown(_ f: File) -> File {
        guard entrance == .away else { return f }
        var f = f
        for i in f.locations.indices {
            f.locations[i].path = f.locations[i].path.split(separator: "/").last.map(String.init) ?? ""
            f.locations[i].lastSeen = nil
        }
        return f
    }
}

/// Requests without a valid token on the away port reach log and audit at most once a minute, all networks together:
/// otherwise strangers could fill the audit log until the real history drops out of it.
final class StrangerLog: Sendable {
    static let distance: Double = 60
    private let snapshot = NIOLockedValueBox((next: -Double.infinity, kept: 0))

    /// Number of entries left out since the last one; nil: leave this one out too.
    func due(now: Double = RequestLimit.clock()) -> Int? {
        snapshot.withLockedValue { s in
            guard now >= s.next else { s.kept += 1; return nil }
            defer { s = (now + Self.distance, 0) }
            return s.kept
        }
    }
}

extension Connections {
    /// Limits of the away port: separate from the home port, so that strangers cannot use up the connections at home.
    static func awayDefault() -> Connections {
        Connections(perClient: 16, total: 192, idle: .seconds(60), byNetwork: true, strangers: (atMost: 64, time: .seconds(20)))
    }
}
