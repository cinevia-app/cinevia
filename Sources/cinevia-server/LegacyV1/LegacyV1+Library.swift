/// Names inside media libraries written by servers before 2.0.0. Media folders are never renamed (they
/// may be read-only or shared); the server reads the old names and writes only the new ones.
extension LegacyV1 {
    static let sidecarSuffix = ".mediathek.json"   // wire-compat for app build 18, remove after 2.0.0
    /// `format` of sidecars written before 2.0.0 (server 2.0.0 refused them as "not readable").
    static let sidecarFormatName = "mediathek-sidecar"   // wire-compat for app build 18, remove after 2.0.0
    /// `format` of catalog exports written before 2.0.1 (backups keep `export.json`).
    static let exportFormatName = "\(productId)-export"   // wire-compat for app build 18, remove after 2.0.0
    /// Domain of the media access signature (`z1_...` in stream URLs) before 2.0.1; URLs live 6 hours.
    static let mediaAccessDomain = "\(productId)-zugang|"   // wire-compat for app build 18, remove after 2.0.0
    static let conversionFolders = [".umwandlungen"]   // wire-compat for app build 18, remove after 2.0.0
    static let orphanedFolders = [".verwaist"]   // wire-compat for app build 18, remove after 2.0.0
}
