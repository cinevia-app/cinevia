import CineviaProtocol

/// `?angle=` on the title stream, chapters, subtitles and HLS (server session 29, list 29 item 7):
/// angles start at 1; without the parameter, the first one. How many there are is in `tech.playlist.angle`;
/// a value outside of that (also a non-number, or anything other than 1 for files without angles) is
/// a `400` with `field_invalid` for `angle` and the range.
struct AngleChoice: Error, Sendable, Equatable {
    /// How many angles there are (at least 1).
    var count: Int

    /// The value from the query; a non-number becomes 0 and then fails in `check`.
    static func readFile(_ query: Query) -> Int { query.earliest("angle").map { Int($0) ?? 0 } ?? 1 }

    /// Throws if `angle` is not between 1 and `count` (nil: 1 angle).
    static func check(_ angle: Int, count: Int?) throws {
        let n = max(count ?? 1, 1)
        guard (1...n).contains(angle) else { throw AngleChoice(count: n) }
    }

    var message: Message { Message("range_between", ["from": .whole(1), "to": .whole(count)]) }
}
