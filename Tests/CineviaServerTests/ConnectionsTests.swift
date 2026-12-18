#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import NIOCore
import Testing
@testable import cinevia_server

/// Idle timeout and connection limits per client (docs/offen.md 12, session 4).
@Suite("Connections: limits and idle", .timeLimit(.minutes(3)))
struct ConnectionsTests {
    /// Raw TCP connection; `closed` waits until the server closes (recv returns 0), at most `seconds`.
    final class Raw {
        let fd: Int32
        init(port: Int) throws {
            fd = socket(AF_INET, tcpSocketType, 0)
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(port).bigEndian)
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard r == 0 else { throw POSIXError(.ECONNREFUSED) }
            var t = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        }
        func closed(seconds: Double) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            var b = [UInt8](repeating: 0, count: 64)
            while Date() < end {
                let n = recv(fd, &b, b.count, 0)
                if n == 0 { return true }
                if n < 0, errno != EAGAIN, errno != EWOULDBLOCK { return true }
            }
            return false
        }
        deinit { close(fd) }
    }

    /// true as soon as `condition` holds, false after `seconds`.
    static func waitFor(seconds: Double, _ condition: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func counter() {
        let v = Connections(perClient: 2, total: 3, idle: nil)
        #expect(v.enter("a").0 && v.enter("a").0 && !v.enter("a").0)
        #expect(v.counter.accepted == 2 && v.counter.refused == 1)
        #expect(v.enter("b").0 && !v.enter("c").0)
        v.leave("a")
        #expect(v.open("a") == 1 && v.open == 2 && v.enter("c").0)
    }

    @Test func limitAndIdle() async throws {
        // The limit without idle timeout: otherwise the 1 s idle timeout under load (CI 29421) closed the first
        // connection before the third arrived, and all three fit under the limit
        try await HTTPTests.withServer(adjust: { d, _ in
            d.connections = Connections(perClient: 2, total: 10, idle: nil)
        }) { u in
            let port = try #require(u.channel.localAddress?.port)
            let v = u.services.connections
            let before = v.counter
            // three from the same client: the server accepts two and refuses one immediately
            let raw = try (0..<3).map { _ in try Raw(port: port) }
            #expect(try await Self.waitFor(seconds: 10) { v.counter.accepted - before.accepted == 2 && v.counter.refused - before.refused == 1 },
                    "accepted \(v.counter.accepted - before.accepted), refused \(v.counter.refused - before.refused)")
            #expect(raw.filter { $0.closed(seconds: 2) }.count == 1, "exactly the refused one is closed")
            #expect(v.open == 2, "open: \(v.open)")
        }
        // Idle: the server closes connections without a request, then the limit is free again
        try await HTTPTests.withServer(adjust: { d, _ in
            d.connections = Connections(perClient: 2, total: 10, idle: .seconds(1))
        }) { u in
            let port = try #require(u.channel.localAddress?.port)
            let v = u.services.connections
            // Waiting is on counters that only rise and on the close, never on a point in time: in the full
            // run connections came and went between two queries of `open`, and the 1 s idle timeout also
            // closed a curl connection that was still being set up (curl 55).
            let before = v.counter
            let raw = try (0..<2).map { _ in try Raw(port: port) }
            #expect(try await Self.waitFor(seconds: 10) { v.counter.accepted - before.accepted == 2 },
                    "accepted \(v.counter.accepted - before.accepted)")
            #expect(raw.allSatisfy { $0.closed(seconds: 10) })
            #expect(try await Self.waitFor(seconds: 10) { v.open == 0 }, "open: \(v.open)")
            // the limit is free again: the server accepts two new ones from the same client, none refused
            let middle = v.counter
            let new = try (0..<2).map { _ in try Raw(port: port) }
            #expect(try await Self.waitFor(seconds: 10) { v.counter.accepted - middle.accepted == 2 },
                    "accepted \(v.counter.accepted - middle.accepted)")
            #expect(v.counter.refused == before.refused)
            #expect(new.allSatisfy { $0.closed(seconds: 10) })
            #expect(try await Self.waitFor(seconds: 10) { v.open == 0 }, "open: \(v.open)")
        }
    }
}
