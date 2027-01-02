#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import NIOConcurrencyHelpers
import NIOCore

/// Distributor for `GET /events` (SSE). Keeps the events of the last 10 minutes for
/// `Last-Event-ID`. IDs increase strictly monotonically, also across restarts: the counter starts at the
/// start time in milliseconds, so an ID from an earlier run is always smaller than everything in
/// memory and leads to `stream.gap`.
final class Events: @unchecked Sendable {
    struct Entry: Sendable {
        var number: UInt64
        var time: Int64
        var type: String
        /// Only for the streams of this device (`device.command`); nil = for all.
        var onlyFor: Int64?
        /// Fully encoded SSE block (`id:`, `event:`, `data:`, empty line).
        var block: [UInt8]
        /// The block for a profile with an age rating, where the data contain free text that may name a film; nil: the same.
        var limited: [UInt8]? = nil
    }

    typealias Recipient = @Sendable ([UInt8]) -> Void
    /// Gets both forms of such an event and picks one: the profile may change while the stream is open.
    typealias Choice = @Sendable (_ full: [UInt8], _ limited: [UInt8]) -> Void

    struct Subscription {
        var types: [String]
        var loop: EventLoop
        var sendMessage: Recipient
        /// Without it an event with two forms goes out in the limited one.
        var choose: Choice? = nil
        /// Token and device with which the stream was opened. A device counts as connected
        /// as long as one of its streams is open.
        var token: Int64? = nil
        var device: Int64? = nil
        /// Ends the stream (token revoked, device unpaired).
        var closeNow: (@Sendable () -> Void)? = nil

        func will(_ e: Entry) -> Bool { (e.onlyFor == nil || e.onlyFor == device) && Events.matches(e.type, types) }
    }

    let retain: Int64
    let atMost: Int
    private let lock = NIOLock()
    private var next: UInt64
    private var ring: [Entry] = []
    private var subscriptions: [UInt64: Subscription] = [:]
    private var nextSubscription: UInt64 = 1
    /// Further recipients in the process (MCP resources), with type and data.
    private var observer: [@Sendable (String, [String: JSONValue]) -> Void] = []

    init(start: Int64 = Posix.now, retain: Int64 = 600, atMost: Int = 5000) {
        next = UInt64(max(0, start)) * 1000
        self.retain = retain
        self.atMost = atMost
    }

    static func matches(_ type: String, _ filter: [String]) -> Bool {
        filter.isEmpty || filter.contains { type == $0 || ($0.hasSuffix(".") && type.hasPrefix($0)) || type.hasPrefix($0 + ".") }
    }

    /// Sends an event to all matching subscribers; with `onlyFor` only to the streams of this device. `limited`: the data for
    /// profiles with an age rating, if they differ.
    /// Returns the time (RFC 3339) of the event.
    @discardableResult
    func sendMessage(_ type: EventType, _ data: [String: JSONValue], onlyFor: Int64? = nil, limited: [String: JSONValue]? = nil, now: Int64 = Posix.now) -> String {
        let consumer: [Subscription]
        let block: [UInt8]
        lock.lock()
        next += 1
        let n = next
        let time = TimeFormat.iso(now)
        func encoded(_ data: [String: JSONValue]) -> [UInt8] {
            let e = Event(id: String(n), type: type, time: time, data: data)
            let json = (try? WireProtocol.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return Array("id: \(n)\nevent: \(type.rawValue)\ndata: \(json)\n\n".utf8)
        }
        block = encoded(data)
        let short = limited.map(encoded)
        let item = Entry(number: n, time: now, type: type.rawValue, onlyFor: onlyFor, block: block, limited: short)
        ring.append(item)
        let limit = now - retain
        if let i = ring.firstIndex(where: { $0.time >= limit }), i > 0 { ring.removeFirst(i) }
        if ring.count > atMost { ring.removeFirst(ring.count - atMost) }
        consumer = subscriptions.values.filter { $0.will(item) }
        let other = onlyFor == nil ? observer : []
        lock.unlock()
        for a in consumer {
            a.loop.execute {
                guard let short else { return a.sendMessage(block) }
                if let choose = a.choose { choose(block, short) } else { a.sendMessage(short) }
            }
        }
        for b in other { b(type.rawValue, data) }
        return time
    }

    func observe(_ b: @escaping @Sendable (String, [String: JSONValue]) -> Void) {
        lock.withLock { observer.append(b) }
    }

    enum CatchUp: Equatable { case nothing, blocks([[UInt8]]), gap }

    /// Creates a subscription and at the same time fetches the missed events (under the same lock, so that
    /// none gets lost between catching up and subscribing).
    /// `firstStream`: the device of the token was not connected until now. `limited`: catch up in the form for a profile with an
    /// age rating.
    func subscribe(types: [String], last: String?, loop: EventLoop, token: Int64? = nil, device: Int64? = nil, limited: Bool = true,
                    closeNow: (@Sendable () -> Void)? = nil, choose: Choice? = nil,
                    _ sendMessage: @escaping Recipient) -> (subscription: UInt64, catchUp: CatchUp, firstStream: Bool) {
        lock.withLock {
            let id = nextSubscription
            nextSubscription += 1
            let earliest = device.map { g in !subscriptions.values.contains { $0.device == g } } ?? false
            let subscription = Subscription(types: types, loop: loop, sendMessage: sendMessage, choose: choose, token: token, device: device, closeNow: closeNow)
            subscriptions[id] = subscription
            guard let last else { return (id, .nothing, earliest) }
            guard let n = UInt64(last.withoutBorder(" ")) else { return (id, .gap, earliest) }
            if n >= next { return (id, n == next ? .nothing : .gap, earliest) }
            // Gap if the next event after `n` is no longer in the ring
            guard let first = ring.first, first.number <= n + 1 else { return (id, .gap, earliest) }
            return (id, .blocks(ring.filter { $0.number > n && subscription.will($0) }.map { limited ? $0.limited ?? $0.block : $0.block }), earliest)
        }
    }

    /// Returns the device if this was its last open stream.
    @discardableResult
    func unsubscribe(_ subscription: UInt64) -> Int64? {
        lock.withLock {
            guard let a = subscriptions.removeValue(forKey: subscription), let g = a.device else { return nil }
            return subscriptions.values.contains { $0.device == g } ? nil : g
        }
    }

    func connected(_ device: Int64) -> Bool { lock.withLock { subscriptions.values.contains { $0.device == device } } }

    /// Ends all streams of a token or device; they then sign in again after a 401.
    func closeNow(token: Int64? = nil, device: Int64? = nil) {
        let method = lock.withLock {
            subscriptions.values.filter { (token != nil && $0.token == token) || (device != nil && $0.device == device) }
        }
        for a in method { if let z = a.closeNow { a.loop.execute(z) } }
    }

    var subscribers: Int { lock.withLock { subscriptions.count } }

    // MARK: Restart announcement (server session 42)

    /// Announced restart, as long as it is pending: whoever opens their stream only afterwards gets it with the
    /// remaining time right at the start (`announcementBlock`).
    private var announcement: (to: Int64, data: RestartAnnouncement)?

    /// `server.restart_announced` to all streams (any permission; the `types` filter applies as usual).
    func announce(_ a: RestartAnnouncement, now: Int64 = Posix.now) {
        lock.withLock { announcement = (now + Int64(a.seconds), a) }
        if case let .object(o)? = try? JSONValue.off(a) { sendMessage(.serverRestartAnnounced, o, now: now) }
    }

    /// The announced restart does not happen: `server.restart_canceled`.
    func callOff(now: Int64 = Posix.now) {
        let was = lock.withLock { let w = announcement; announcement = nil; return w }
        guard let was else { return }
        sendMessage(.serverRestartCanceled, ["reason": .text(was.data.reason)], now: now)
    }

    /// For a new stream: the pending announcement with the remaining time, if its filter wants it. Does not count.
    func announcementBlock(types: [String], now: Int64 = Posix.now) -> [UInt8]? {
        let (n, a) = lock.withLock { (next, announcement) }
        guard let a, a.to > now, Self.matches(EventType.serverRestartAnnounced.rawValue, types) else { return nil }
        var d = a.data
        d.seconds = Int(a.to - now)
        guard case let .object(o)? = try? JSONValue.off(d) else { return nil }
        let e = Event(id: String(n), type: .serverRestartAnnounced, time: TimeFormat.iso(now), data: o)
        let json = (try? WireProtocol.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Array("id: \(n)\nevent: \(EventType.serverRestartAnnounced.rawValue)\ndata: \(json)\n\n".utf8)
    }

    /// `stream.gap` only to this one client; does not count.
    func gapBlock(now: Int64 = Posix.now) -> [UInt8] {
        let n = lock.withLock { next }
        let e = Event(id: String(n), type: .streamGap, time: TimeFormat.iso(now), data: [:])
        let json = (try? WireProtocol.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Array("id: \(n)\nevent: \(EventType.streamGap.rawValue)\ndata: \(json)\n\n".utf8)
    }
}
