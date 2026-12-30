#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif
import CineviaProtocol

/// Key for the command line on the server machine (server session 86): `cinevia-server pairing` and `web-link`
/// ask the running server, because waiting pairings live only in its memory. On every start the server puts
/// a new key into `<data>/place.key` (0600, only the service user and root can read it). It is valid only
/// for requests from the same machine without proxy headers and only for the few endpoints in `allowed`; this way the
/// command line never writes to the database (as root it would otherwise create files the service does not own).
enum PlaceKey {
    static let filename = "place.key"
    static let prefix = "mhl_"

    /// New key, written to `<data>/place.key`; the second line holds the address at which the server
    /// answers on this machine (port and TLS also from the command line, not only from configuration.json).
    static func create(_ dataDirectory: String, address: String) throws -> String {
        let s = prefix + hex(try P256.randomBytes(32)).lowercased()
        let path = dataDirectory + "/" + filename, tmp = path + ".new"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PosixError.file(tmp, errno) }
        _ = fchmod(fd, 0o600)
        let b = Array((s + "\n" + address + "\n").utf8)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixError.file(tmp, e) }
        guard rename(tmp, path) == 0 else { let e = errno; unlink(tmp); throw PosixError.file(path, e) }
        return s
    }

    /// Key and address of the running server, nil without the file or without read permission.
    static func readFile(_ dataDirectory: String) -> (key: String, address: String?)? {
        guard let t = Posix.text(dataDirectory + "/" + filename, atMost: 1024) else { return nil }
        let z = t.split(separator: "\n").map { $0.withoutBorder(" \r\t") }
        guard let s = z.first, s.hasPrefix(prefix) else { return nil }
        return (s, z.count > 1 && !z[1].isEmpty ? z[1] : nil)
    }

    /// `https://127.0.0.1:8443`: for `::` or `0.0.0.0` the loopback address, otherwise the bound one. IPv6 without brackets
    /// (`Fetch.parse` splits off the port at the last colon).
    static func address(tls: Bool, computer: String, port: Int) -> String {
        let r = ["::", "0.0.0.0", ""].contains(computer) ? "127.0.0.1" : computer
        return "\(tls ? "https" : "http")://\(r):\(port)"
    }

    /// The token under which requests with the key run (not in the database; audit and log name it).
    static let token = AccessGrant.Token(number: 0, name: "Command line on the server", device: nil, permissions: [.manage], created: 0)

    /// What the command line may do: read and approve waiting pairings, create a token for the one-time link, replace a
    /// forgotten parent PIN.
    static func allowed(_ target: Target, _ m: HTTPMethodName) -> Bool {
        switch (target, m) {
        case (.pairing, "GET"), (.pairingApprove, "POST"), (.tokens, "POST"), (.kids, "GET"), (.kids, "PATCH"): true
        default: false
        }
    }
    typealias HTTPMethodName = String

    /// From the same machine: the peer is a loopback address or the connection's own address.
    static func fromSameMachine(peer: String?, own: String?) -> Bool {
        guard let g = peer else { return false }
        if g == "::1" || g.hasPrefix("127.") || g.hasPrefix("::ffff:127.") { return true }
        return g == own
    }
}
