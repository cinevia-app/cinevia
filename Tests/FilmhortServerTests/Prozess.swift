import Foundation

/// Warten auf Hilfsprozesse (curl, ffmpeg, ffprobe, hdiutil), ohne einen Thread zu blockieren.
///
/// `waitUntilExit()` haelt einen Thread des kooperativen Pools fest. Laufen genug Tests parallel
/// (der Pool hat so viele Threads wie Kerne), findet der Server im selben Prozess keinen Thread mehr
/// fuer seine Antworten, und curl, auf das die Tests warten, kommt nie zurueck: der ganze Lauf haengt
/// (Server-Sitzung 4, Block 2, beim ersten vollen Lauf mit den neuen HLS- und Stromtests).
extension Process {
    /// Starten und auf das Ende warten.
    func laufenLassen() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            terminationHandler = { _ in c.resume() }
            do { try run() } catch {
                terminationHandler = nil
                c.resume(throwing: error)
            }
        }
    }

    /// Beenden, sicher auch unter Linux: dort kommt SIGTERM bei curl nicht an (die Kinder erben im Testprozess
    /// eine Signalmaske, in der es blockiert ist), curl lief dann bis `--max-time` weiter (GitHub-CI, Release 1).
    /// Erst TERM, nach einer Sekunde KILL.
    func beenden() async {
        guard isRunning else { return }
        terminate()
        let ende = Date().addingTimeInterval(1)
        while isRunning, Date() < ende { try? await Task.sleep(for: .milliseconds(10)) }
        if isRunning { kill(processIdentifier, SIGKILL) }
        await beendet()
    }

    /// Ein schon gestarteter Prozess: nachsehen statt blockieren.
    func beendet() async {
        while isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
