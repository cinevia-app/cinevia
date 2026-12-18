#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaProtocol

/// `GET /setup/drives` (server session 31): mounted drives excluding the system's own, and per
/// drive the folders with the most videos and disc images. With this the web client suggests sources
/// during setup without the user having to know any paths.
enum DriveSearch {
    /// File systems that can hold movies (Linux names from mountinfo, macOS from `f_fstypename`).
    static let realTypes: Set<String> = Set([
        "ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs", "jfs", "reiserfs", "zfs", "exfat", "vfat", "msdos", "fat",
        "ntfs", "ntfs3", "fuseblk", "fuse.exfat", "fuse.ntfs-3g", "hfsplus", "hfs", "apfs", "udf",
    ]).union(Drive.networkTypes)
    /// System mount points (and everything below them, except `/run/media` and `/media`).
    static let system = ["/", "/boot", "/efi", "/usr", "/var", "/etc", "/opt", "/tmp", "/proc", "/sys", "/dev", "/run",
                         "/snap", "/srv/docker", "/var/lib", "/home", "/root", "/System", "/private"]
    static let allowedUnderSystem = ["/run/media/", "/media/", "/mnt/", "/srv/", "/Volumes/"]
    static let depth = 3
    static let atMostItems = 20_000
    static let atMostSuggestions = 8
    static let suffixes = MediaKind.video.union(MediaKind.discImage)
    /// Folders without movies (trash, system folders of Windows and macOS).
    static let skip: Set<String> = ["lost+found", "$RECYCLE.BIN", "System Volume Information", "RECYCLER", "@eaDir"]

    /// A mount point qualifies: a real file system, not the system itself.
    static func comesInQuestion(_ point: String, type: String) -> Bool {
        guard realTypes.contains(type) || type.hasPrefix("fuse.") && type != "fuse.portal" && type != "fuse.gvfsd-fuse" else { return false }
        if allowedUnderSystem.contains(where: { point.hasPrefix($0) }) { return true }
        if ["/media", "/mnt", "/srv"].contains(point) { return true }
        return !system.contains { point == $0 || ($0 != "/" && point.hasPrefix($0 + "/")) }
    }

    /// Mount points with type: on Linux from `/proc/self/mountinfo`, on macOS the items in `/Volumes`
    /// excluding the startup volume.
    static func mountPoints() -> [(point: String, type: String)] {
        #if canImport(Darwin)
        var start = stat()
        guard stat("/", &start) == 0 else { return [] }
        return Posix.items("/Volumes").compactMap { name in
            let p = "/Volumes/" + name
            var st = stat(), s = statfs()
            guard !Posix.isLink(p), stat(p, &st) == 0, st.st_dev != start.st_dev, statfs(p, &s) == 0 else { return nil }
            let type = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (p, type)
        }
        #else
        let text = Posix.readFile("/proc/self/mountinfo", atMost: 4 << 20).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Drive.mountinfo(text)
        #endif
    }

    /// Suggestions for all drives and `searchPlaces` (configuration `setupSearchPlaces`).
    static func drives(mounts: [(point: String, type: String)] = mountPoints(), searchPlaces: [String] = [],
                          isSource: (String) -> Bool) -> [CineviaProtocol.Drive] {
        var watched = Set<String>()
        var targets: [(String, String?)] = []
        for (p, t) in mounts where comesInQuestion(p, type: t) && !watched.contains(p) {
            // Mounted below another candidate (bind mount, sub-drive): its own item
            watched.insert(p)
            targets.append((p, t))
        }
        for s in searchPlaces.map(Posix.absolute) where !watched.contains(s) && Posix.info(s)?.isDirectory == true {
            watched.insert(s)
            targets.append((s, nil))
        }
        return targets.map { path, type in
            var v = statvfs()
            let ok = statvfs(path, &v) == 0
            let discoveries = search(path)
            let suggestions = suggest(path, discoveries).map {
                CineviaProtocol.Drive.Suggestion(path: $0.path, videos: $0.videos, isSource: isSource($0.path))
            }
            return CineviaProtocol.Drive(path: path, filesystem: type ?? "folder",
                                              size: ok ? Int64(v.f_blocks) * Int64(v.f_frsize) : nil,
                                              freeSpace: ok ? Int64(v.f_bavail) * Int64(v.f_frsize) : nil,
                                              isSource: isSource(path), suggestions: suggestions)
        }
    }

    /// Videos per folder (including all subfolders down to `depth`), absolute paths. Hidden items,
    /// links to folders and `skip` are left out; at most `atMost` items.
    static func search(_ root: String, depth: Int = depth, atMost: Int = atMostItems) -> [String: Int] {
        var number: [String: Int] = [:]
        var open: [(String, Int)] = [(root, 0)]
        var read = 0
        while !open.isEmpty, read < atMost {
            let (folder, t) = open.removeFirst()
            for name in Posix.items(folder) where !name.hasPrefix(".") && !skip.contains(name) {
                read += 1
                if read > atMost { break }
                let p = folder == "/" ? "/" + name : folder + "/" + name
                guard let i = Posix.info(p, episodeLinks: false) else { continue }
                if i.isDirectory {
                    // Disc folders (VIDEO_TS, BDMV) count as one video; their content is not counted again
                    if name == "VIDEO_TS" || name == "BDMV" { count(folder, root, &number); continue }
                    if t + 1 < depth { open.append((p, t + 1)) }
                } else if i.isFile, let point = name.lastIndex(of: "."), suffixes.contains(name[name.index(after: point)...].lowercased()) {
                    count(folder, root, &number)
                }
            }
        }
        return number
    }

    /// Counts a hit in the folder and in every folder above it up to the root.
    private static func count(_ folder: String, _ root: String, _ number: inout [String: Int]) {
        var o = folder
        while true {
            number[o, default: 0] += 1
            guard o != root, o.count > root.count, let s = o.lastIndex(of: "/") else { break }
            o = s == o.startIndex ? "/" : String(o[..<s])
        }
    }

    /// The drive itself (if it has videos), then the folders with the most. A subfolder is dropped
    /// when a folder above it (below the drive) has the same videos: the higher one also picks up
    /// movies added next to it later.
    static func suggest(_ root: String, _ number: [String: Int]) -> [(path: String, videos: Int)] {
        guard let all = number[root], all > 0 else { return [] }
        let folder = number.filter { $0.key != root && $0.value > 0 }
        let narrow = folder.filter { k, v in
            !folder.contains { k.hasPrefix($0.key + "/") && $0.value == v }
        }
        let sorted = narrow.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return [(root, all)] + sorted.prefix(atMostSuggestions - 1).map { ($0.key, $0.value) }
    }
}
