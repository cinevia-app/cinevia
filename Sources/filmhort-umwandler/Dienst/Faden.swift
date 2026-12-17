import Foundation

/// Blockierende Arbeit (Pipes lesen, in eine FIFO schreiben, auf einen Prozess warten) auf einem eigenen Thread.
/// Nicht auf `DispatchQueue.global()`: dessen Pool ist unter Linux auf die Zahl der Kerne begrenzt und waechst
/// nicht, wenn Threads blockieren. Mit Encoder, curl und ffmpeg nebeneinander (Begleitton aus einem Abbild) waren
/// dann alle Threads belegt, die Leser von stderr kamen nie dran, ffmpeg blieb im vollen Pipe-Puffer haengen und
/// der beendete Encoder wurde nie eingesammelt (Linux-Befund Server-Sitzung 78).
enum Faden {
    static func starte(_ name: String, _ arbeit: @escaping @Sendable () -> Void) {
        let t = Thread(block: arbeit)
        t.name = name
        t.start()
    }
}
