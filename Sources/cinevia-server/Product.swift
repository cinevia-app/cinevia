/// The product name lives only here and in the package and module names. Since server session 77 (owner 14.12.2026)
/// the server is called Cinevia. Whatever clients, signatures or measurement series recognize by the old name keeps
/// the old name (see `LegacyV1.productId` and the comments at those places): the additional Bonjour service
/// (`LegacyV1.bonjourServices`), the header of the signed approval list (`ApprovalList`) and the export format name.
enum Product {
    static let name = "Cinevia"
    /// Lowercase, for paths (/var/lib/<identifier>, ~/.<identifier>) and file names.
    static let identifier = "cinevia"
    static var version: String { Probe.value("CINEVIA_PROBE_VERSION") ?? Version.number }
    /// Bonjour service for discovery on the local network (DNS-SD).
    static let bonjourService = "_\(identifier)._tcp"
    static let apiVersion = "v2"
    /// Default for `updateChannel`: the approval list as an asset of the latest release on GitHub (owner 14.12.2026,
    /// server session 77; the release workflow uploads the list file too). Trust via the system's root certificates.
    /// Another channel (such as a self-hosted GitLab with a self-signed certificate) only via configuration.json:
    /// `updateChannel` and `updateChannelFingerprint` (or `updateChannelCA`), or confirmed in the web client. The server
    /// checks the archives' signature independently of the channel (`ApprovalList.key`).
    static let updateChannel = "https://github.com/cinevia-app/cinevia/releases/latest/download/approvals.json"
}
