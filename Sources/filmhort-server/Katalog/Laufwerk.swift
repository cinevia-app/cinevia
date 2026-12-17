#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Laufwerk: Art des Dateisystems unter einem Pfad: Netzlaufwerke (NFS, SMB, ...) melden Aenderungen anderer
/// Rechner nicht ueber kqueue oder inotify, dort bleibt der Zeitplan (docs/offen.md 39 und 50).
///
/// macOS: `statfs` (`MNT_LOCAL` und `f_fstypename`). Linux: `/proc/self/mountinfo`, der laengste
/// Einhaengepunkt vor dem Pfad; Text statt `struct statfs`, dessen Aufbau je Architektur und libc
/// (musl im statischen Bau) wechselt.
enum Laufwerk {
    /// Typen, die als Netzlaufwerk gelten (Linux-Namen aus mountinfo, macOS aus `f_fstypename`).
    static let netzTypen: Set<String> = [
        "nfs", "nfs4", "cifs", "smb3", "smbfs", "afpfs", "webdav", "davfs", "9p", "ceph", "glusterfs", "afs",
        "fuse.sshfs", "sshfs", "fuse.glusterfs", "fuse.rclone", "fuse.s3fs", "fuse.davfs", "lustre", "gpfs",
    ]

    /// Typ des Netzlaufwerks unter `pfad`, oder `nil` fuer ein lokales Dateisystem.
    struct Pruefer {
        #if !canImport(Darwin)
        let einhaengungen: [(punkt: String, typ: String)]
        #endif

        init() {
            #if !canImport(Darwin)
            let text = Posix.lesen("/proc/self/mountinfo", hoechstens: 4 << 20).map { String(decoding: $0, as: UTF8.self) } ?? ""
            einhaengungen = Laufwerk.mountinfo(text)
            #endif
        }

        func netz(_ pfad: String) -> String? {
            #if canImport(Darwin)
            var s = statfs()
            guard statfs(pfad, &s) == 0 else { return nil }
            let typ = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if s.f_flags & UInt32(MNT_LOCAL) == 0 || netzTypen.contains(typ) { return typ.isEmpty ? "netz" : typ }
            return nil
            #else
            guard let t = Laufwerk.typ(Laufwerk.echt(pfad), einhaengungen), netzTypen.contains(t) else { return nil }
            return t
            #endif
        }
    }

    /// Einhaengepunkte und Typen aus `/proc/self/mountinfo` (Feld 5 und das erste nach ` - `).
    static func mountinfo(_ text: String) -> [(punkt: String, typ: String)] {
        text.split(separator: "\n").compactMap { zeile in
            let teile = zeile.split(separator: " ", omittingEmptySubsequences: false)
            guard teile.count > 6, let trenner = teile.firstIndex(of: "-"), trenner + 1 < teile.count else { return nil }
            return (entschluesseln(String(teile[4])), String(teile[trenner + 1]))
        }
    }

    /// Typ des laengsten Einhaengepunkts, unter dem `pfad` liegt (der letzte gewinnt bei gleichem Punkt).
    static func typ(_ pfad: String, _ einhaengungen: [(punkt: String, typ: String)]) -> String? {
        var best: (Int, String)?
        for (p, t) in einhaengungen where p == "/" || pfad == p || pfad.hasPrefix(p + "/") {
            if best == nil || p.count >= best!.0 { best = (p.count, t) }
        }
        return best?.1
    }

    /// mountinfo schreibt Leerzeichen, Tab, Zeilenumbruch und `\` oktal (`\040`).
    static func entschluesseln(_ s: String) -> String {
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

    /// Pfad ohne Links (`realpath`), sonst wie gegeben.
    static func echt(_ pfad: String) -> String {
        guard let r = realpath(pfad, nil) else { return pfad }
        defer { free(r) }
        return String(cString: r)
    }
}
