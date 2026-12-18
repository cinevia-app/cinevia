import Foundation
import Testing
@testable import cinevia_server

/// The switches of the approval probe only take effect in a build with `-DAPPROVAL_PROBE` (scripts/approval-probe.sh).
@Suite("Approval probe only in the probe build", .serialized)
struct ProbeTests {
    @Test func normalBuildIgnoresTheEnvironment() {
        setenv("CINEVIA_PROBE_KEY", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", 1)
        setenv("CINEVIA_PROBE_VERSION", "9.9.9", 1)
        setenv("CINEVIA_PROBE_PLATFORM", "linux-aarch64", 1)
        defer { unsetenv("CINEVIA_PROBE_KEY"); unsetenv("CINEVIA_PROBE_VERSION"); unsetenv("CINEVIA_PROBE_PLATFORM") }
        #expect(!Probe.active && Probe.value("CINEVIA_PROBE_VERSION") == nil)
        #expect(Product.version == Version.number)
        #expect(ApprovalList.key.count == 2 && ApprovalList.key.allSatisfy { $0.count == 32 && $0 != [UInt8](repeating: 0, count: 32) })
        #if os(macOS)
        #expect(ApprovalList.platform.hasPrefix("macos-"))
        #endif
    }

    /// No build for delivery or CI sets the switch.
    @Test func noReleaseBuildSetsTheSwitch() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        for file in ["scripts/build-linux.sh", ".gitlab-ci.yml", "Dockerfile", "Dockerfile.dist", "Package.swift", "scripts/install-server.sh", "scripts/update.sh"] {

            let text = (try? String(contentsOfFile: root + "/" + file, encoding: .utf8)) ?? ""
            #expect(!text.contains("APPROVAL_PROBE"), "\(file)")
        }
    }
}
