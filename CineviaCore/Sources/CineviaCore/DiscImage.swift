/// Opens a disc image (.iso, .img) and picks the filesystem: UDF first (Blu-ray, UHD,
/// DVD bridge), otherwise ISO 9660.
public enum DiscImage {
    public static func openFile(_ reader: any RangeReader, strict: Bool = false) async throws -> any Filesystem {
        do {
            return try await UDF.openFile(reader, strict: strict)
        } catch DiscImageError.noKnownFilesystem {
            return try await ISO9660.openFile(reader)
        }
    }
}
