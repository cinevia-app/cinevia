import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Permission matrix (protocol/permissions.md): every operation without a token and with one token each that has
/// exactly one permission, against the real server; plus: the matrix names exactly the operations from openapi.yaml.
// 776 curl calls: a good 5 min under full test load (server session 81), hence 10
@Suite("Permission matrix", .serialized, .timeLimit(.minutes(10)))
struct PermissionMatrixTests {
    /// Operation -> `x-permission` (empty if none is given).
    static func operations() throws -> [String: String] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/openapi.yaml")
        var path: String?
        var r: [String: String] = [:]
        var op: String?
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("  /") || line.hasPrefix("  \"/"), line.hasSuffix(":"), !line.hasPrefix("   ") {
                path = String(line.dropFirst(2).dropLast()).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                continue
            }
            if let f = line.first, !f.isWhitespace { path = nil }
            for m in ["get", "put", "post", "delete", "patch", "head"] where line.hasPrefix("    \(m):") {
                if let path { op = m.uppercased() + " " + path; r[op!] = "" }
            }
            if let op, line.hasPrefix("      x-permission: ") {
                r[op] = String(line.dropFirst(20)).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        return r
    }

    @Test func coverOpenapi() throws {
        let matrix = Set(PermissionMatrix.lines.map { $0.method + " " + $0.path })
        let ops = try Self.operations()
        let api = Set(ops.keys)
        #expect(api.subtracting(matrix).sorted() == [], "in openapi.yaml, not in the matrix")
        #expect(matrix.subtracting(api).sorted() == [], "in the matrix, not in openapi.yaml")
        // Operations not implemented name the intended permission in openapi.yaml (every operation since 1.0.0-rc.1)
        let different = PermissionMatrix.lines.filter { z in
            let x = ops[z.method + " " + z.path] ?? ""
            if z.registration == .notImplemented { return !Permission.known.contains(Permission(rawValue: x)) }
            return x != (z.xPermission ?? "")
        }
            .map { "\($0.method) \($0.path): x-permission \(ops[$0.method + " " + $0.path] ?? "-") instead of \($0.xPermission ?? "-")" }
        #expect(different.isEmpty, "\(different)")
    }

    @Test func everyRouteEveryPermission() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let now = Posix.now
            var tokens: [(String, Set<Permission>?, String?)] = [("no token", nil, nil)]
            for r in PermissionMatrix.allPermissions {
                // `invite` only counts for a device paired at home
                let device = r == .invite ? try z.deviceCreate(name: "Inviting", kind: "tv", platform: "tvos", client: "", now: now).number : nil
                let (_, hidden) = try z.create(name: "only \(r.rawValue)", permissions: [r], device: device, now: now)
                tokens.append((r.rawValue, [r], hidden))
            }
            // foreign objects for the paths with "own or manage"
            let foreign = try z.deviceCreate(name: "Foreign", kind: "tv", platform: "tvos", client: "", now: now)
            let (foreignToken, _) = try z.create(name: "foreign", permissions: [.read], device: foreign.number, now: now)
            var deviations: [String] = []
            var counted: [Int: Int] = [:]
            for line in PermissionMatrix.lines {
                let path = "/api/v2" + line.example(device: foreign.id, token: foreignToken.id)
                for (name, permissions, hidden) in tokens {
                    var arg = ["-X", line.method, "--max-time", "10"]
                    if line.method == "HEAD" { arg = ["-I", "--max-time", "10"] }
                    // Stream: one byte is enough (206 counts like 200); without a range curl loaded the 5 GB test file until --max-time
                    if line.method == "GET", line.path.hasSuffix("/stream") { arg += ["-r", "0-0"] }
                    if ["PUT", "POST", "PATCH"].contains(line.method) { arg += ["-H", "Content-Type: application/json", "-d", "{}"] }
                    if let hidden { arg += ["-H", "Authorization: Bearer \(hidden)"] }
                    let a = try await H.curl(u, path, arg, register: false, body: false)
                    let expected = line.expected(permissions)
                    counted[a.status, default: 0] += 1
                    if !expected.matches(a.status) { deviations.append("\(line.method) \(path) \(name): \(a.status) instead of \(expected.text)") }
                }
            }
            // Cross-check that requests really were refused: as many 401 and 403 as the matrix expects
            let expected401 = PermissionMatrix.lines.filter { $0.expected(nil) == .status(401) }.count
            let expected403 = PermissionMatrix.lines.map { z in PermissionMatrix.allPermissions.filter { z.expected([$0]) == .status(403) }.count }.reduce(0, +)
            #expect(counted[401] == expected401 && counted[403] == expected403, "401: \(counted[401] ?? 0)/\(expected401), 403: \(counted[403] ?? 0)/\(expected403)")
            print("Permission matrix: \(PermissionMatrix.lines.count) operations x \(tokens.count), status \(counted.sorted { $0.key < $1.key })")
            #expect(deviations.isEmpty, "\(deviations.count) deviations:\n\(deviations.joined(separator: "\n"))")
        }
    }
}
