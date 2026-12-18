import ArgumentParser
import Foundation

/// `cinevia-server update ...`: check for the helper (as root, with the installed binary)
/// and the owner's tools for keys and approval list (docs/operations.md, section "Update without manual work").
struct UpdateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update", abstract: "Self-update: check an archive, generate keys, write the approval list.",
        subcommands: [CheckCommand.self, LookupKey.self, Listing.self])

    /// For `update.sh --job`: checks archive and job against the keys in this binary.
    struct CheckCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "check", abstract: "Check the archive of a job (size, SHA-256, signature, newer version). Exit 0; 2 signature, 3 checksum, 1 otherwise.")
        @Option(help: "The server's job.json.") var job: String
        @Option(help: "Archive (default: the path in the job).") var archive: String?
        @Flag(help: "Check only the job (version, platform, signature) and print the version.") var onlyVersion = false

        func run() async throws {
            guard let b = Posix.readFile(job, atMost: 64 << 10), let a = try? JSONDecoder().decode(Updater.Job.self, from: Data(b)) else {
                print("job.json not readable: \(job)")
                throw ExitCode(1)
            }
            let path = archive ?? a.archive
            guard Version.valid(a.version), Version.new(a.version, asValue: Product.version) else {
                print("version \(a.version) is not newer than \(Product.version)")
                throw ExitCode(1)
            }
            guard a.platform == ApprovalList.platform else {
                print("platform \(a.platform) does not match \(ApprovalList.platform)")
                throw ExitCode(1)
            }
            let f = ApprovalList.Archive(platform: a.platform, url: "", sha256: a.sha256, size: a.size, signature: a.signature)
            guard ApprovalList.signatureValid(f, version: a.version, key: ApprovalList.key) else {
                print("signature matches no key of this binary")
                throw ExitCode(2)
            }
            if onlyVersion { return print(a.version) }
            let (size, sum) = try Self.sum(path)
            guard size == a.size, sum == a.sha256.lowercased() else {
                print("archive \(path): \(size) bytes, SHA-256 \(sum); expected \(a.size), \(a.sha256)")
                throw ExitCode(3)
            }
            print("ok: \(a.version) \(a.platform), \(size) bytes")
        }

        static func sum(_ path: String) throws -> (Int, String) {
            guard let fh = FileHandle(forReadingAtPath: path) else { throw ValidationError("\(path) not readable") }
            defer { try? fh.close() }
            var s = SHA256()
            var n = 0
            while let d = try fh.read(upToCount: 1 << 20), !d.isEmpty {
                s.update(Array(d))
                n += d.count
            }
            return (n, hex(s.finalize()).lowercased())
        }
    }

    /// New key pair: seed (32 bytes, base64) into a file with mode 600, public key on stdout.
    struct LookupKey: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "key", abstract: "Generate an Ed25519 key pair (secret in --output, public on stdout).")
        @Option(help: "File for the secret key (must not exist).") var output: String

        func run() async throws {
            guard Posix.info(output) == nil else { throw ValidationError("\(output) already exists") }
            var seed = [UInt8](repeating: 0, count: 32)
            guard let z = FileHandle(forReadingAtPath: "/dev/urandom") else { throw ValidationError("/dev/urandom missing") }
            seed = Array(z.readData(ofLength: 32))
            try? z.close()
            guard seed.count == 32 else { throw ValidationError("not enough randomness") }
            let fd = open(output, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw ValidationError("\(output): \(String(cString: strerror(errno)))") }
            let text = Array((Data(seed).base64EncodedString() + "\n").utf8)
            _ = text.withUnsafeBytes { write(fd, $0.baseAddress, text.count) }
            close(fd)
            print(Data(Ed25519.isPublic(seed: seed)).base64EncodedString())
        }
    }

    /// Writes the approval list: new version with signed archives before the items of an old list.
    struct Listing: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Write the approval list with signed archives (stdout).")
        @Option(help: "File with the secret key (from `update key`).") var key: String
        @Option(help: "Version, e.g. 0.3.1.") var version: String
        @Option(help: "Address where the archives are hosted (without file name).") var urlBase: String
        @Option(help: "Short text about the version.") var hint: String?
        @Option(help: "Approval date (YYYY-MM-DD), default today.") var date: String?
        @Option(help: "Previous list whose items are kept (approvals.json, or freigaben.json with --legacy-v1).") var old: String?
        @Flag(name: .customLong("legacy-v1"), help: "Write the list for servers before 2.0 (freigaben.json: old keys and signed text) instead of approvals.json.")
        var legacyV1 = false
        @Argument(help: "Archives cinevia-<version>-<platform>.tar.gz") var archive: [String]

        func run() async throws {
            guard Version.valid(version) else { throw ValidationError("version \(version) invalid") }
            guard let b = Posix.readFile(key, atMost: 4096),
                  let seed = ApprovalList.base64(String(decoding: b, as: UTF8.self).withoutBorder(" \t\n\r")), seed.count == 32 else {
                throw ValidationError("\(key): not a key (32 bytes base64)")
            }
            let isPublic = Ed25519.isPublic(seed: seed)
            if !ApprovalList.key.contains(isPublic) {
                FileHandle.standardError.write(Data("Warning: this key is not in ApprovalList.key; servers will reject the archives.\n".utf8))
            }
            var list = ApprovalList.Listing(format: 1, approvals: [])
            if let old, let a = Posix.readFile(old, atMost: ApprovalList.listAtMost) {
                list = try JSONDecoder().decode(ApprovalList.Listing.self, from: Data(LegacyV1.approvalList(a)))
            }
            var item = ApprovalList.Entry(version: version, date: date ?? String(TimeFormat.iso(Posix.now).prefix(10)), hint: hint, archive: [])
            for path in archive {
                let name = Posix.filename(path)
                let prefix = [Product.identifier, LegacyV1.productId].map { "\($0)-\(version)-" }.first { name.hasPrefix($0) }
                    ?? "\(Product.identifier)-\(version)-"
                guard name.hasPrefix(prefix), name.hasSuffix(".tar.gz") else { throw ValidationError("\(name): expected \(prefix)<platform>.tar.gz") }
                let platform = String(name.dropFirst(prefix.count).dropLast(7))
                let (size, sum) = try CheckCommand.sum(path)
                var a = ApprovalList.Archive(platform: platform, url: urlBase.hasSuffix("/") ? urlBase + name : urlBase + "/" + name,
                                             sha256: sum, size: size, signature: "")
                ApprovalList.sign(&a, version: version, seed: seed, prefix: legacyV1 ? LegacyV1.approvalMessagePrefix : ApprovalList.messagePrefix)
                guard ApprovalList.signatureValid(a, version: version, key: [isPublic]) else { throw ValidationError("signing failed") }
                item.archive.append(a)
            }
            list.approvals.removeAll { $0.version == version }
            list.approvals.insert(item, at: 0)
            if legacyV1 { print(try LegacyV1.approvalListJSON(list)); return }
            let k = JSONEncoder()
            k.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try k.encode(list), as: UTF8.self))
        }
    }
}
