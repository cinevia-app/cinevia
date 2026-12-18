import CineviaProtocol
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An event as it appeared in the stream (WHATWG SSE: `id`, `event`, `data`).
public struct SSEEvent: Sendable {
    public var id: String?
    public var type: String?
    public var data: String

    /// `data` as an `Event` per openapi.yaml, nil if unreadable.
    public var event: Event? { try? WireProtocol.decoder.decode(Event.self, from: Data(data.utf8)) }
}

/// Open event stream. Reads via a data task with delegate instead of `URLSession.bytes`,
/// so that it also works with FoundationNetworking on Linux (Docker image).
public final class EventStream: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var list: [String] = []
    private var finished = false
    var task: URLSessionDataTask?
    /// Collect bytes instead of splitting them into lines (`Client.limited`).
    let raw: Bool
    private var errorValue: Error?

    init(raw: Bool = false) { self.raw = raw }

    var rawData: Data { lock.withLock { buffer } }
    var rawLength: Int { lock.withLock { buffer.count } }
    /// Error of the data task if it ended without a response.
    var failure: Error? { lock.withLock { errorValue } }

    public var status: Int { (task?.response as? HTTPURLResponse)?.statusCode ?? 0 }
    public var contentType: String {
        let h = task?.response as? HTTPURLResponse
        return (h?.value(forHTTPHeaderField: "Content-Type") ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }
    public var isFinished: Bool { lock.withLock { finished } }
    public var lines: [String] { lock.withLock { list } }
    public var events: [SSEEvent] { Self.parse(lines) }

    func extra(_ d: Data) {
        lock.withLock {
            buffer.append(d)
            if raw { return }
            while let i = buffer.firstIndex(of: 0x0A) {
                var z = buffer[buffer.startIndex..<i]
                if z.last == 0x0D { z = z.dropLast() }
                list.append(String(decoding: z, as: UTF8.self))
                buffer = Data(buffer[(i + 1)...])
            }
        }
    }

    func end(_ failure: Error? = nil) { lock.withLock { finished = true; errorValue = failure } }

    /// Waits until `to` is satisfied, the stream ends or the time is up.
    @discardableResult
    public func waitFor(_ seconds: Double, to: ([SSEEvent]) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if to(events) { return true }
            if isFinished { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return to(events)
    }

    /// Waits for the response headers.
    func waitOnHeader(_ seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, task?.response == nil, !isFinished {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    public func closeHandle() { task?.cancel() }

    /// SSE lines into events; comments (`:`) are dropped, `data` may span several lines.
    static func parse(_ lines: [String]) -> [SSEEvent] {
        var off: [SSEEvent] = []
        var id: String?, type: String?, data: [String] = []
        for z in lines {
            if z.isEmpty {
                if !data.isEmpty { off.append(SSEEvent(id: id, type: type, data: data.joined(separator: "\n"))) }
                id = nil; type = nil; data = []
                continue
            }
            if z.hasPrefix(":") { continue }
            let (field, value): (Substring, Substring)
            if let d = z.firstIndex(of: ":") {
                field = z[..<d]
                var w = z[z.index(after: d)...]
                if w.first == " " { w = w.dropFirst() }
                value = w
            } else { (field, value) = (Substring(z), "") }
            switch field {
            case "id": id = String(value)
            case "event": type = String(value)
            case "data": data.append(String(value))
            default: break
            }
        }
        return off
    }
}

/// Delegate of the stream session: distributes data to the open streams, TLS as for the client.
final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var client: Client?
    private let lock = NSLock()
    private var streams: [Int: EventStream] = [:]

    func register(_ s: EventStream, for t: URLSessionDataTask) { lock.withLock { streams[t.taskIdentifier] = s } }
    private func stream(_ t: URLSessionTask) -> EventStream? { lock.withLock { streams[t.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        stream(dataTask)?.extra(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let s = lock.withLock { streams.removeValue(forKey: task.taskIdentifier) }
        s?.end(error)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let client else { return completionHandler(.performDefaultHandling, nil) }
        client.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}
