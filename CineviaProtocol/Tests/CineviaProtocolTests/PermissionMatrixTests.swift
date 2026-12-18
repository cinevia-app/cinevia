#if canImport(Foundation)
import CineviaProtocol
import Foundation
import Testing

/// protocol/permissions.md is the output of `PermissionMatrix.markdown()`.
@Suite struct PermissionMatrixPageTests {
    @Test func pageCurrent() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../protocol/permissions.md")
        let expected = PermissionMatrix.markdown()
        if ProcessInfo.processInfo.environment["CINEVIA_GOLDEN"] == "write" { try expected.write(to: path, atomically: true, encoding: .utf8) }
        #expect((try? String(contentsOf: path, encoding: .utf8)) == expected, "permissions.md out of date: CINEVIA_GOLDEN=write swift test --filter PermissionMatrix")
    }

    @Test func expectations() {
        let z = PermissionMatrix.Row("DELETE", "/devices/{device_id}", .ownOrManage(.read))
        #expect(z.expected(nil) == .status(401) && z.expected([.play]) == .status(403))
        #expect(z.expected([.read]) == .status(403) && z.expected([.read, .manage]) == .through)
        #expect(z.example(device: "ger-9") == "/devices/ger-9")
        // every operation exactly once
        let key = PermissionMatrix.lines.map { $0.method + " " + $0.path }
        #expect(Set(key).count == key.count)
    }
}
#endif
