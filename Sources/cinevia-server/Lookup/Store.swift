
/// Cache for external fetches (`lookup.sqlite` in the data directory): responses as
/// text, images as files in `images/`. Same address, same response, until it goes stale
/// (data 30 days, images 180 days, failures 1 day). Secrets (TMDB key) do not belong
/// in the cache key: callers pass `key` without them.
final class Store: @unchecked Sendable {
    let db: Database
    let imagesFolder: String
    let tick = Tick()
    /// Pause after 429/5xx without `Retry-After` and after broken-off or invalid responses (seconds).
    var pauseWithoutSpec = 10
    /// For tests: instead of the network.
    var fetcher: @Sendable (String, [(String, String)], Int64) async throws -> Fetch.Response = { u, k, z in
        try await Fetch.fetch(u, header: k, timeout: .seconds(z))
    }
    var fetches = 0

    static let day: Int64 = 86400

    init(directory: String) throws {
        try Posix.folderCreate(directory)
        db = try Database(path: directory + "/lookup.sqlite")
        imagesFolder = directory + "/images"
        try db.withLock {
            try db.run("""
                CREATE TABLE IF NOT EXISTS fetch (
                    key TEXT PRIMARY KEY,
                    status INTEGER NOT NULL,
                    type TEXT,
                    content TEXT,
                    file TEXT,
                    fetched INTEGER NOT NULL
                )
                """)
        }
    }

    struct Entry: Sendable, Equatable {
        var status: Int
        var type: String?
        var content: String?
        var file: String?
        var fetched: Int64
    }

    func item(_ key: String) throws -> Entry? {
        try db.withLock {
            let s = try db.instruction("SELECT status, type, content, file, fetched FROM fetch WHERE key = ?")
            s.bindTo(1, key)
            guard try s.line() else { return nil }
            return Entry(status: Int(s.number(0)), type: s.textOrNil(1), content: s.textOrNil(2), file: s.textOrNil(3), fetched: s.number(4))
        }
    }

    private func remember(_ key: String, _ e: Entry) throws {
        try db.withLock {
            let s = try db.instruction("INSERT OR REPLACE INTO fetch (key, status, type, content, file, fetched) VALUES (?, ?, ?, ?, ?, ?)")
            s.bindTo(1, key); s.bindTo(2, Int64(e.status)); s.bindTo(3, e.type); s.bindTo(4, e.content); s.bindTo(5, e.file); s.bindTo(6, e.fetched)
            try s.done()
        }
    }

    private func fresh(_ e: Entry, days: Int64, now: Int64) -> Bool {
        now - e.fetched < (e.status == 200 ? days : 1) * Self.day
    }

    /// Text (JSON) of an address; 200 or 404 are remembered, other errors only for one day.
    /// A 200 response whose content fails `valid` (truncated JSON, HTML instead of
    /// JSON), after all attempts.
    struct Invalid: Error, CustomStringConvertible {
        var computer: String, status: Int, type: String?, length: Int, start: String
        var description: String { "\(computer): Status \(status), \(type ?? "no Content-Type"), \(length) bytes, invalid content: \(start)" }
    }

    /// Broken connection, timeout, response too short: try again.
    static func temporary(_ f: Fetch.Problem) -> Bool {
        switch f {
        case .canceled, .time, .incomplete: true
        default: false
        }
    }

    /// The first characters of a body for the log (one line, at most 160 characters).
    static func start(_ b: [UInt8]) -> String {
        String(decoding: b.prefix(160), as: UTF8.self).map { $0.isNewline || $0 == "\t" ? " " : $0 }.reduce(into: "") { $0.append($1) }
    }

    /// `start`: on an error status, the first characters of the body (for the log).
    /// `valid` checks the content of a 200 response: only valid content goes into the cache; an
    /// invalid item there counts as absent; invalid after three attempts: `Invalid`.
    func text(_ url: String, key: String? = nil, header: [(String, String)] = [], distance: Duration = .seconds(1),
              days: Int64 = 30, timeout: Int64 = 30, now: Int64 = Posix.now,
              valid: (@Sendable (String) -> Bool)? = nil) async throws -> (status: Int, text: String?, start: String?) {
        let sch = key ?? url
        if let e = try item(sch), fresh(e, days: days, now: now),
           e.status != 200 || valid == nil || e.content.map({ valid!($0) }) == true {
            return (e.status, e.content, nil)
        }
        let computer = Fetch.parse(url)?.computer ?? ""
        var a = Fetch.Response(status: 0, body: [])
        var text: String?
        for attempt in 0..<3 {
            await tick.waitFor(computer, distance: distance)
            fetches += 1
            do { a = try await fetcher(url, header, timeout) } catch let f as Fetch.Problem where attempt < 2 && Self.temporary(f) {
                // broken connection: treat like 503
                await tick.throttle(computer, pause: pauseWithoutSpec)
                continue
            }
            text = a.status == 200 ? String(decoding: a.body, as: UTF8.self) : nil
            if a.status == 200, let g = valid, let t = text, !g(t) {
                text = nil
                guard attempt < 2 else {
                    throw Invalid(computer: computer, status: a.status, type: a.type, length: a.body.count, start: Self.start(a.body))
                }
                await tick.throttle(computer, pause: a.againAfter ?? pauseWithoutSpec)
                continue
            }
            guard [429, 502, 503, 504].contains(a.status), attempt < 2 else { break }
            await tick.throttle(computer, pause: a.againAfter ?? pauseWithoutSpec)
        }
        // 429/5xx: do not remember, try again on the next run
        if a.status == 200 || a.status == 404 || a.status == 400 {
            try remember(sch, Entry(status: a.status, type: a.type, content: text, fetched: now))
        }
        return (a.status, text, a.status == 200 ? nil : Self.start(a.body))
    }

    /// Image at an address as a file (path and type), or nil (404 and non-images).
    func image(_ url: String, distance: Duration = .milliseconds(200), now: Int64 = Posix.now) async throws -> (path: String, type: String)? {
        if let e = try item(url), fresh(e, days: 180, now: now) {
            guard e.status == 200, let d = e.file, Posix.info(imagesFolder + "/" + d) != nil else {
                if e.status != 200 { return nil }
                return try await newImage(url, distance: distance, now: now)
            }
            return (imagesFolder + "/" + d, e.type ?? "image/jpeg")
        }
        return try await newImage(url, distance: distance, now: now)
    }

    private func newImage(_ url: String, distance: Duration, now: Int64) async throws -> (path: String, type: String)? {
        if let z = Fetch.parse(url) { await tick.waitFor(z.computer, distance: distance) }
        fetches += 1
        let a = try await fetcher(url, [], 30)
        let type = (a.type ?? "").split(separator: ";").first.map { String($0).withoutBorder(" ").lowercased() } ?? ""
        guard a.status == 200, ["image/jpeg", "image/png", "image/webp"].contains(type), !a.body.isEmpty else {
            if a.status == 404 || a.status == 200 { try remember(url, Entry(status: 404, fetched: now)) }
            return nil
        }
        let name = hex(Array(SHA256.hash(Array(url.utf8)).prefix(12))).lowercased() + (type == "image/png" ? ".png" : type == "image/webp" ? ".webp" : ".jpg")
        try Posix.folderCreate(imagesFolder)
        try Posix.writeAtomic(imagesFolder + "/" + name, a.body)
        try remember(url, Entry(status: 200, type: type, file: name, fetched: now))
        return (imagesFolder + "/" + name, type)
    }
}
