/// Names inside media libraries written by servers before 2.0.0. Media folders are never renamed (they
/// may be read-only or shared); the server reads the old names and writes only the new ones.
extension LegacyV1 {
    static let sidecarSuffix = ".mediathek.json"   // wire-compat for app build 18, remove after 2.0.0
    static let conversionFolders = [".umwandlungen"]   // wire-compat for app build 18, remove after 2.0.0
    static let orphanedFolders = [".verwaist"]   // wire-compat for app build 18, remove after 2.0.0
}
