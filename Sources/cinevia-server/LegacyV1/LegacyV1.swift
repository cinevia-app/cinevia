/// Compatibility layer for app build 18 and for data written by servers before 2.0.0.
///
/// Everything German that the server still has to understand lives in this folder: the `/api/v1` wire
/// translation, the German message catalog, the old MCP tool names and resource URIs, old file names and
/// old keys in stored JSON. Each German string carries the marker comment below. Remove this folder after
/// 2.0.0, once no app build 18 is in use and every data folder has been migrated.
enum LegacyV1 {
    /// The release after which this layer goes away.
    static let removeAfter = "2.0.0"
}
