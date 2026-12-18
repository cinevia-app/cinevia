import CineviaProtocol
import Foundation

/// Method `self` of self-update: unpack the archive, check the binaries against their `.sha256`, probe the new
/// version (`--version`), then swap server, converter (if it sits next to the server) and web client.
/// The previous one stays as `.old`; if a step or the probe afterwards fails, everything is put
/// back. Blocking (processes, files); `Updater` calls it outside the cooperative pool.
struct SelfSwap {
    struct Problem: Error {
        var reason: UpdateReason
        var text: String
    }

    let environment: Updater.Environment
    let target: String
    let platform: String
    let archive: String

    private var unpacked: String { environment.folder + "/unpacked" }

    func run() throws {
        let fm = FileManager.default
        try? fm.removeItem(atPath: unpacked)
        try Posix.folderCreate(unpacked)
        defer { try? fm.removeItem(atPath: unpacked) }
        guard let tar = ["/usr/bin/tar", "/bin/tar"].first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw Problem(reason: .installNotPossible, text: "tar missing")
        }
        let t = try Updater.run(tar, ["-xzf", archive, "-C", unpacked], timeout: 300)
        guard t.status == 0 else { throw Problem(reason: .approvalInvalid, text: "archive cannot be unpacked: \(t.output.suffix(300))") }
        // The archive is signed; still, swap nothing that points elsewhere via a link or a special file.
        if let foreign = Self.forbidden(under: unpacked).first {
            throw Problem(reason: .approvalInvalid, text: "archive contains \(foreign) (link or special file)")
        }
        // Archives from before the rename (server session 77) are named filmhort-<version>-<platform> with filmhort-server-... inside   // language-check: german-data
        let k = [Product.identifier, LegacyV1.productId].first { fm.fileExists(atPath: unpacked + "/\($0)-\(target)-\(platform)") } ?? Product.identifier
        let up = unpacked + "/\(k)-\(target)-\(platform)"
        let server = up + "/\(k)-server-\(platform)"
        guard fm.fileExists(atPath: server) else { throw Problem(reason: .approvalInvalid, text: "archive without \(Posix.filename(server))") }
        try checksum(server)
        // Converter in the archive: <id>-converter-<platform>, in older archives <id>-umwandler-<platform>   // language-check: german-data
        let converterNew = ["converter", LegacyV1.converterSuffix].map { up + "/\(k)-\($0)-\(platform)" }
            .first { fm.fileExists(atPath: $0) } ?? up + "/\(k)-converter-\(platform)"
        if fm.fileExists(atPath: converterNew) { try checksum(converterNew) }
        try probe(server, asValue: "new")

        let folder = Posix.parentFolder(environment.program)
        var swapped: [(target: String, old: String)] = []
        func back() {
            for g in swapped.reversed() {
                try? fm.removeItem(atPath: g.target)
                _ = rename(g.old, g.target)
            }
        }
        do {
            try swap(server, after: environment.program, &swapped)
            // Next to the server: cinevia-converter, or a legacy name (cinevia-umwandler, filmhort-umwandler on a machine not yet migrated)   // language-check: german-data
            let converter = [Product.identifier, LegacyV1.productId].flatMap { id in ["converter", LegacyV1.converterSuffix].map { folder + "/\(id)-\($0)" } }
                .first { fm.fileExists(atPath: $0) } ?? folder + "/\(Product.identifier)-converter"
            if fm.fileExists(atPath: converterNew), fm.fileExists(atPath: converter), Posix.writable(converter) {
                try swap(converterNew, after: converter, &swapped)
            }
            if let w = environment.webFolder, fm.fileExists(atPath: up + "/web"),
               Posix.writable(Posix.parentFolder(w)) {
                try swap(up + "/web", after: w, &swapped)
            }
            try probe(environment.program, asValue: "installed")
        } catch let f as Problem {
            back()
            throw f
        } catch {
            back()
            throw Problem(reason: .installFailed, text: "\(error)")
        }
    }

    /// Items under `root` that are neither a folder nor a regular file (without following links), relative.
    static func forbidden(under root: String, _ rel: String = "") -> [String] {
        var r: [String] = []
        for name in Posix.items(rel.isEmpty ? root : root + "/" + rel) {
            let n = rel.isEmpty ? name : rel + "/" + name
            guard let i = Posix.info(root + "/" + n, episodeLinks: false) else { r.append(n); continue }
            if i.isDirectory { r += forbidden(under: root, n) } else if !i.isFile { r.append(n) }
        }
        return r
    }

    /// `<file>.sha256` in the archive (`<hex>  <name>`, scripts/build-linux.sh).
    private func checksum(_ file: String) throws {
        let name = Posix.filename(file)
        guard let b = Posix.readFile(file + ".sha256", atMost: 4096),
              let expected = String(decoding: b, as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map({ $0.lowercased() }) else {
            throw Problem(reason: .approvalInvalid, text: "\(name).sha256 missing from archive")
        }
        var s = SHA256()
        guard let fh = FileHandle(forReadingAtPath: file) else { throw Problem(reason: .approvalInvalid, text: "\(name) not readable") }
        defer { try? fh.close() }
        while let d = try? fh.read(upToCount: 1 << 20), !d.isEmpty { s.update(Array(d)) }
        let preserved = hex(s.finalize()).lowercased()
        guard preserved == expected else {
            throw Problem(reason: .checksumWrong, text: Message("checksum_wrong", ["expected": .text("\(expected) (\(name))"), "received": .text(preserved)]).text)
        }
    }

    /// The version must start and report `target`.
    private func probe(_ program: String, asValue: String) throws {
        let result: (status: Int32, output: String)
        do { result = try Updater.run(program, ["--version"], timeout: 30) } catch {
            throw Problem(reason: .newVersionFailsToStart, text: "\(asValue) version: \(error)")
        }
        guard result.status == 0, result.output.withoutBorder(" \t\n\r") == target else {
            throw Problem(reason: .newVersionFailsToStart,
                         text: Message("new_version_fails_to_start", ["version": .text(target)]).text
                            + " (\(asValue): Status \(result.status), \(result.output.withoutBorder(" \t\n\r").prefix(200)))")
        }
    }

    /// Copies `source` next to `target` (`.new`), moves `target` aside as `.old` and puts `.new` in its place.
    private func swap(_ source: String, after target: String, _ swapped: inout [(target: String, old: String)]) throws {
        let fm = FileManager.default
        let new = target + ".new", old = target + ".old"
        try? fm.removeItem(atPath: new)
        try fm.copyItem(atPath: source, toPath: new)
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: new, isDirectory: &isFolder), !isFolder.boolValue { chmod(new, 0o755) }
        try? fm.removeItem(atPath: old)
        guard rename(target, old) == 0 else { let e = errno; try? fm.removeItem(atPath: new); throw PosixError.file(target, e) }
        guard rename(new, target) == 0 else { let e = errno; _ = rename(old, target); throw PosixError.file(new, e) }
        swapped.append((target, old))
    }
}
