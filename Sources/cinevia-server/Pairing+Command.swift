import ArgumentParser
import CineviaProtocol
import NIOHTTP1

/// `cinevia-server pairing` and `web-link` (server session 86, owner feedback 16.12.: a new user is supposed to enter a code
/// and does not know where it comes from). Both query the running server on this machine with the key from
/// `<data>/place.key` (PlaceKey.swift); hence with sudo.
struct PairingCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pairing",
        abstract: "Pair devices: show waiting devices with their code (default) and approve them.",
        subcommands: [Show.self, Confirm.self], defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show", abstract: "Show waiting devices with code, identifier and remaining time.")
        @OptionGroup var place: LocalServer.Place
        @Flag(name: .customLong("wait"), help: "Wait up to 5 minutes for a device to show up.") var waitFor = false

        func run() async throws {
            let s = try place.connectTo()
            let end = Posix.now + 300
            var list = try await s.waiting()
            if list.isEmpty && waitFor {
                print("Waiting for a device (at most 5 minutes, cancel with Ctrl+C) ...")
                while list.isEmpty && Posix.now < end {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    list = try await s.waiting()
                }
            }
            print(PairingCommand.text(list, now: Posix.now))
        }
    }

    struct Confirm: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "confirm",
            abstract: "Approve a waiting device; it then pairs by itself, without any input on the device.")
        @OptionGroup var place: LocalServer.Place
        @Argument(help: "The six-digit code from 'pairing' (spaces allowed).") var code: String

        func run() async throws {
            let c = code.filter { $0.isNumber }
            guard c.count == 6 else { throw ValidationError("The code has six digits, e.g. 381204") }
            let s = try place.connectTo()
            guard let k = try await s.waiting().first(where: { $0.code == c }) else {
                print("No waiting device with the code \(c). Maybe expired (5 minutes) or already paired.")
                print("Show waiting devices: sudo \(Product.identifier)-server pairing")
                throw ExitCode(1)
            }
            let a = try await s.request("/pairing/\(k.id)/approve", method: .POST, body: [])
            guard a.status == 200 else {
                print("Not approved: \(LocalServer.errorText(a))")
                throw ExitCode(1)
            }
            print("Approved: \(PairingCommand.device(k)), identifier \(k.identifier ?? "-").")
            print("The device pairs by itself within the next few seconds. If it keeps asking for a code,")
            print("enter \(PairingCommand.code(c)) there (older app).")
        }
    }

    /// For non-experts: per device name, code, identifier, remaining time, then what to do.
    static func text(_ list: [PairingWaiting], now: Int64) -> String {
        guard !list.isEmpty else {
            return """
                No device is waiting for pairing right now.

                How it works: in the app on the TV or phone, choose this server and tap "Pair".
                Then this command shows the code:
                  sudo \(Product.identifier)-server pairing --wait
                """
        }
        var z = [list.count == 1 ? "One device wants to pair:" : "\(list.count) devices want to pair:", ""]
        for k in list {
            let rest = max(0, (TimeFormat.fromISO(k.validUntil) ?? now) - now)
            z.append("  \(device(k))")
            z.append("    Code:       \(code(k.code))")
            if let n = k.identifier { z.append("    Identifier: \(n)  (if the device shows an identifier, it must match)") }
            z.append("    Valid:      \(remainingTime(rest)) left" + (k.approved == true ? ", already approved" : ""))
            z.append("")
        }
        let earliest = list[0].code
        z.append("Next steps:")
        z.append("  - enter the code on the device, or")
        z.append("  - approve it here (the device then pairs by itself):")
        z.append("      sudo \(Product.identifier)-server pairing confirm \(earliest)")
        z.append("An unknown device? Do nothing, the request expires after 5 minutes.")
        return z.joined(separator: "\n")
    }

    static func device(_ k: PairingWaiting) -> String {
        let kind: String = switch k.deviceKind?.rawValue {
        case "tv": "TV"
        case "phone": "phone"
        case "tablet": "tablet"
        case "web": "browser"
        case "computer": "computer"
        case "script": "script"
        case let x?: x
        case nil: "device"
        }
        return "\"\(k.deviceName ?? "unnamed")\" (\(kind)\(k.platform.map { ", " + $0 } ?? ""))"
    }

    /// "381 204": in two halves it is easier to read off.
    static func code(_ c: String) -> String {
        c.count == 6 ? String(c.prefix(3)) + " " + String(c.suffix(3)) : c
    }

    static func remainingTime(_ s: Int64) -> String {
        s >= 90 ? "\((s + 30) / 60) minutes" : s >= 60 ? "1 minute" : "\(s) seconds"
    }
}

/// `cinevia-server web-link`: one-time link for the web interface, without a token and without setup in the browser.
struct WebLinkCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "web-link",
        abstract: "Print a one-time link for the web interface (valid for 15 minutes, with all permissions).")
    @OptionGroup var place: LocalServer.Place

    func run() async throws {
        let s = try place.connectTo()
        let to = TimeFormat.iso(Posix.now + 900)
        let a = try await s.request("/tokens", method: .POST,
                                    body: JSON.encode(TokenCreation(name: "One-time link (web-link)", permissions: AccessGrant.permissionsSetup, validUntil: to)))
        guard a.status == 201, let t = try? JSON.decode(NewToken.self, a.body) else {
            print("No link: \(LocalServer.errorText(a))")
            throw ExitCode(1)
        }
        let schema = s.tls ? "https" : "http"
        let computer = MDNSResponder.interfaces().map { $0.address.map(String.init).joined(separator: ".") }
        let targets = (computer + ["\(Posix.hostname).local"]).map { "\(schema)://\($0):\(s.port)/web/#/login/\(t.token)" }
        print("Open this link in the browser (valid for 15 minutes and only once):")
        print("")
        print("  \(targets[0])")
        if targets.count > 1 {
            print("")
            print("If it does not work, one of these:")
            for z in targets.dropFirst() { print("  \(z)") }
        }
        if s.tls {
            print("")
            print("The browser warns about the certificate (self-signed): choose \"Proceed anyway\" once.")
        }
        print("The browser then gets its own access and shows the pairings under #/pairing.")
    }
}

/// The running server on this machine, addressed with the place key.
struct LocalServer {
    var base: String
    var key: String
    var tls: Bool
    var port: Int

    struct Place: ParsableArguments {
        @Option(help: "Data directory of the server (default as for the service).") var data: String?
        @Option(help: "Configuration file (default /etc/\(Product.identifier)/configuration.json, otherwise <data>/configuration.json).") var configuration: String?

        func connectTo() throws -> LocalServer {
            let o = Configuration.placeForCommand(data: data, configuration: configuration)
            guard let read = PlaceKey.readFile(o.data) else {
                if o.withoutPermission || (!Posix.isRoot && Posix.info(o.data + "/" + PlaceKey.filename) != nil) {
                    print("This only works with sudo:  sudo \(Product.identifier)-server \(CommandLine.arguments.dropFirst().joined(separator: " "))")
                } else {
                    print("No running server found with \(o.data).")
                    print("Is it running? sudo systemctl status \(Product.identifier)-server  (start: sudo systemctl start \(Product.identifier)-server)")
                }
                throw ExitCode(1)
            }
            let k = (try? Configuration.readFile(o.file)) ?? nil ?? Configuration()
            let address = read.address ?? PlaceKey.address(tls: k.tls, computer: k.address, port: k.port)
            let port = Fetch.parse(address)?.port ?? k.port
            return LocalServer(base: address + "/api/\(Product.apiVersion)", key: read.key,
                                 tls: address.hasPrefix("https:"), port: port)
        }
    }

    func request(_ path: String, method: HTTPMethod = .GET, body: [UInt8]? = nil) async throws -> Fetch.Response {
        var header = [("Authorization", "Bearer " + key), ("Accept", "application/json")]
        if body != nil { header.append(("Content-Type", "application/json")) }
        do {
            return try await Fetch.fetch(base + path, header: header, atMost: 1 << 20, timeout: .seconds(10), withoutCheck: true,
                                         method: method, body: body)
        } catch {
            print("The server does not respond (\(base)): \(error)")
            print("Is it running? sudo systemctl status \(Product.identifier)-server")
            throw ExitCode(1)
        }
    }

    func waiting() async throws -> [PairingWaiting] {
        let a = try await request("/pairing")
        guard a.status == 200, let l = try? JSON.decode(Listing<PairingWaiting>.self, a.body) else {
            print("Pairings not read: \(Self.errorText(a))")
            if a.status == 401 { print("Restarted? Then simply repeat the command.") }
            throw ExitCode(1)
        }
        return l.items
    }

    static func errorText(_ a: Fetch.Response) -> String {
        if let f = try? JSON.decode(Problem.self, a.body) { return "\(a.status) \(f.detail ?? f.title)" }
        return "\(a.status) \(String(decoding: a.body.prefix(200), as: UTF8.self))"
    }
}
