import CineviaProtocol
import NIOConcurrencyHelpers

/// Which converters last reported with `POST /jobs/claim`, per token in memory
/// (server session 33, list 32 item 11). A converter without ffmpeg reports every 5 minutes with
/// `supports.kinds: []` and `missing: ["ffmpeg"]`; the server shows it in `GET /jobs/overview` and as
/// reason `converter_without_tool` in `GET /health`. After a server restart the list is missing
/// until the converters report again (at most 5 minutes).
final class ConverterMessages: Sendable {
    struct Message: Sendable, Equatable {
        var name: String
        var converter: Program?
        var last: Int64
        var kinds: [JobKind]
        var missing: [String]
    }

    /// A report counts this long (the converter without a tool reports every 5 minutes, with a tool
    /// it keeps the claim open almost all the time).
    static let valid: Int64 = 15 * 60

    private let inner = NIOLockedValueBox<[Int64: Message]>([:])

    /// Remembers a token's claim. Returns true if what is missing has changed (for the log).
    @discardableResult
    func report(token: Int64, name: String, converter: Program?, kinds: [JobKind], missing: [String], now: Int64) -> Bool {
        inner.withLockedValue { m in
            let before = m[token]
            m[token] = Message(name: name, converter: converter, last: now, kinds: kinds, missing: missing)
            return (before.map { now - $0.last > Self.valid ? [] : $0.missing } ?? []) != missing
        }
    }

    /// Reports of the last 15 minutes, by name.
    func current(now: Int64) -> [Message] {
        inner.withLockedValue { m in
            m = m.filter { now - $0.value.last <= Self.valid }
            return m.values.sorted { ($0.name, $0.last) < ($1.name, $1.last) }
        }
    }

    /// Can a converter that last reported do nothing at all because of a missing tool (`missing`
    /// and empty `kinds`)? If only a tool for a kind it does not offer anyway is missing (tesseract for
    /// `recognize_subtitles`, server session 34), that is no reason in `/health`.
    func withoutTool(now: Int64) -> Bool { current(now: now).contains { !$0.missing.isEmpty && $0.kinds.isEmpty } }

    func statuses(now: Int64) -> [ConverterStatus]? {
        let a = current(now: now)
        guard !a.isEmpty else { return nil }
        return a.map { ConverterStatus(name: $0.name, converter: $0.converter, last: TimeFormat.iso($0.last), kinds: $0.kinds,
                                      missing: $0.missing.isEmpty ? nil : $0.missing) }
    }
}
