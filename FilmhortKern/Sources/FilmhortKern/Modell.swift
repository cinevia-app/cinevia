// Zeiten und Kapitel wie in der App (filmhort-app, FilmhortEngine/Modell/MediaModel.swift), damit
// MPLS-Auswertung im Kern und Wiedergabe in der App dieselben Typen benutzen.

/// Zeiten: Nanosekunden.
public typealias Nanoseconds = Int64

public extension Nanoseconds {
    var seconds: Double { Double(self) / 1_000_000_000 }
    static func from(seconds: Double) -> Nanoseconds { Nanoseconds((seconds * 1_000_000_000).rounded()) }
}

public struct Chapter: Sendable, Equatable, Identifiable {
    public var uid: UInt64
    public var start: Nanoseconds
    public var end: Nanoseconds?
    public var title: String?
    public var language: String?
    public var isHidden = false
    public var isEnabled = true
    public var children: [Chapter] = []
    public var id: UInt64 { uid }

    public init(uid: UInt64, start: Nanoseconds, end: Nanoseconds? = nil, title: String? = nil, language: String? = nil,
                isHidden: Bool = false, isEnabled: Bool = true, children: [Chapter] = []) {
        self.uid = uid; self.start = start; self.end = end; self.title = title; self.language = language
        self.isHidden = isHidden; self.isEnabled = isEnabled; self.children = children
    }
}
