import CineviaProtocol
import Foundation

// MARK: Jobs across a converter restart (server session 41, job 35 item 4)
//
// If the converter dies in the middle of a job (power loss on the Pi, kill -9, OOM), the `waiting` on
// shutdown never arrives: the server holds the job until the `running` deadline expires, and
// `<name>.part` is left in the original's folder (with a mount). Therefore every running job is listed in
// `<work folder>/running.json` while the converter works on it. On start the converter checks
// what it left behind:
//
// - `running` with a result (accepted, only `done` did not arrive): report `done`.
// - `running` without a result and still assigned to it (reporting `running` works): delete its own `.part` in
//   the source, then report `waiting`. The job can be assigned again immediately instead of after the deadline; finished
//   segments (`job-<n>.video/`) stay in the work folder for resuming.
// - `done`, `error`, `canceled` or unknown (404): delete its own `.part`, remove the remark. The
//   leftovers in the work folder are cleaned up by `workFolderCleanUp`.
// - assigned to another converter or `waiting`: touch nothing (it rewrites the same `.part`),
//   the remark stays until the next pass.
// - server unreachable: everything stays; next attempt at the hourly cleanup.

struct RunningRemark: Codable, Equatable, Sendable {
    var job: String
    /// Partial result file written by the converter itself in the source (mount), full path.
    var part: String?
}

extension Service {
    static let remarkLock = NSLock()
    var remarkPath: String { server.workFolder + "/running.json" }

    func remarks() -> [RunningRemark] {
        Self.remarkLock.lock(); defer { Self.remarkLock.unlock() }
        return readFile()
    }

    private func readFile() -> [RunningRemark] {
        guard let d = FileManager.default.contents(atPath: remarkPath) else { return [] }
        return (try? JSONDecoder().decode([RunningRemark].self, from: d)) ?? []
    }

    /// Set or change a remark (nil: remove).
    func remarks(_ job: String, _ new: RunningRemark?) {
        Self.remarkLock.lock(); defer { Self.remarkLock.unlock() }
        var all = readFile().filter { $0.job != job }
        if let new { all.append(new) }
        do {
            if all.isEmpty {
                if FileManager.default.fileExists(atPath: remarkPath) { try FileManager.default.removeItem(atPath: remarkPath) }
            } else {
                try FileManager.default.createDirectory(atPath: server.workFolder, withIntermediateDirectories: true)
                try JSONEncoder().encode(all).write(to: URL(fileURLWithPath: remarkPath), options: .atomic)
            }
        } catch { proto("\(remarkPath): \(error)") }
    }

    /// Resolve jobs left behind; call only between two jobs (otherwise it would release its own
    /// running one). Returns what happened to which job; nil without a server (then next time).
    @discardableResult
    func remarksClarify() async -> [String: String]? {
        var result: [String: String] = [:]
        for v in remarks() {
            let a: Job?
            do {
                let r = try await server.request("GET", "/jobs/\(v.job)", maxTime: 30)
                if r.status == 404 { a = nil } else if r.status == 200, let x = try? WireProtocol.decoder.decode(Job.self, from: r.data) { a = x } else { return nil }
            } catch { return nil }   // server unreachable: next time
            func partGone() {
                guard let t = v.part, t.hasSuffix(".part"), FileManager.default.fileExists(atPath: t) else { return }
                do { try FileManager.default.removeItem(atPath: t); proto("\(v.job): partial result \(t) deleted") } catch {
                    proto("\(v.job): \(t) not deleted: \(error)")
                }
            }
            guard let a, ![.done, .failure, .canceled].contains(a.status) else {
                partGone()
                remarks(v.job, nil)
                result[v.job] = a?.status.rawValue ?? "unknown"
                continue
            }
            guard a.status == .running else { continue }
            if let e = a.resultFileId {
                let m = JobMessage(status: .done, message: "Done (reported after the converter restarted)", resultFileId: e)
                let r = try? await server.request("PUT", "/jobs/\(a.id)/progress", json: try WireProtocol.encoder.encode(m), maxTime: 30)
                if let r, (200..<300).contains(r.status) {
                    proto("\(a.id): result \(e) was already accepted, reported done")
                    remarks(v.job, nil)
                    result[v.job] = "done reported"
                } else if r?.status == 409 {
                    remarks(v.job, nil)   // no longer its own; the server's deadline finishes it
                    result[v.job] = "foreign"
                }
                continue
            }
            // Still its own? Reporting `running` only works with the assigned token
            let halt = JobMessage(status: .running, message: "converter restarted, releasing the job")
            guard let r = try? await server.request("PUT", "/jobs/\(a.id)/progress", json: try WireProtocol.encoder.encode(halt), maxTime: 30) else { continue }
            guard (200..<300).contains(r.status) else {
                if r.status == 409 || r.status == 404 { remarks(v.job, nil); result[v.job] = "foreign" }
                continue
            }
            partGone()
            let freeSpace = JobMessage(status: .waiting, message: "converter restarted, waiting to be resumed")
            let f = try? await server.request("PUT", "/jobs/\(a.id)/progress", json: try WireProtocol.encoder.encode(freeSpace), maxTime: 30)
            if let f, (200..<300).contains(f.status) {
                proto("\(a.id): was running when the last converter ended, released on the server")
                remarks(v.job, nil)
                result[v.job] = "approved"
            }
        }
        return result
    }
}
