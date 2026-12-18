#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Drive: type of file system under a path: network drives (NFS, SMB, ...) do not report changes from other
/// machines via kqueue or inotify; the schedule stays there (docs/offen.md 39 and 50).
///
/// macOS: `statfs` (`MNT_LOCAL` and `f_fstypename`). Linux: `/proc/self/mountinfo`, the longest
/// mount point before the path; text instead of `struct statfs`, whose layout changes per architecture and libc
/// (musl in the static build).
enum Drive {
    /// Types that count as network drives (Linux names from mountinfo, macOS from `f_fstypename`).
    static let networkTypes: Set<String> = [
        "nfs", "nfs4", "cifs", "smb3", "smbfs", "afpfs", "webdav", "davfs", "9p", "ceph", "glusterfs", "afs",
        "fuse.sshfs", "sshfs", "fuse.glusterfs", "fuse.rclone", "fuse.s3fs", "fuse.davfs", "lustre", "gpfs",
    ]

    /// Type of the network drive under `path`, or `nil` for a local file system.
    struct Checker {
        #if !canImport(Darwin)
        let mounts: [(point: String, type: String)]
        #endif

        init() {
            #if !canImport(Darwin)
            let text = Posix.readFile("/proc/self/mountinfo", atMost: 4 << 20).map { String(decoding: $0, as: UTF8.self) } ?? ""
            mounts = Drive.mountinfo(text)
            #endif
        }

        func network(_ path: String) -> String? {
            #if canImport(Darwin)
            var s = statfs()
            guard statfs(path, &s) == 0 else { return nil }
            let type = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if s.f_flags & UInt32(MNT_LOCAL) == 0 || networkTypes.contains(type) { return type.isEmpty ? "network" : type }
            return nil
            #else
            guard let t = Drive.type(Drive.real(path), mounts), networkTypes.contains(t) else { return nil }
            return t
            #endif
        }
    }

    /// Mount points and types from `/proc/self/mountinfo` (field 5 and the first after ` - `).
    static func mountinfo(_ text: String) -> [(point: String, type: String)] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count > 6, let separator = parts.firstIndex(of: "-"), separator + 1 < parts.count else { return nil }
            return (decrypt(String(parts[4])), String(parts[separator + 1]))
        }
    }

    /// Type of the longest mount point under which `path` lies (the last one wins for the same point).
    static func type(_ path: String, _ mounts: [(point: String, type: String)]) -> String? {
        var best: (Int, String)?
        for (p, t) in mounts where p == "/" || path == p || path.hasPrefix(p + "/") {
            if best == nil || p.count >= best!.0 { best = (p.count, t) }
        }
        return best?.1
    }

    /// mountinfo writes space, tab, newline and `\` in octal (`\040`).
    static func decrypt(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        var r: [UInt8] = []
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] == 0x5C, i + 4 <= b.count, let n = UInt8(String(decoding: b[(i + 1)..<(i + 4)], as: UTF8.self), radix: 8) {
                r.append(n); i += 4
            } else { r.append(b[i]); i += 1 }
        }
        return String(decoding: r, as: UTF8.self)
    }

    /// Path without links (`realpath`), otherwise as given.
    static func real(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }
}
