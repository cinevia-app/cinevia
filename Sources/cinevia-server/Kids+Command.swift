import ArgumentParser
import CineviaProtocol

/// `cinevia-server kids`: state of the kids area, and a new parent PIN when it was forgotten. Asks the running
/// server like `pairing` (PlaceKey.swift); the only way back if every device is in a child profile.
struct KidsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kids", abstract: "Kids area: show its state (default), set a new parent PIN.",
        subcommands: [Show.self, Pin.self], defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Show whether the kids area is on.")
        @OptionGroup var place: LocalServer.Place

        func run() async throws {
            let a = try await place.connectTo().request("/kids")
            guard a.status == 200, let s = try? JSON.decode(KidsArea.self, a.body) else {
                print("Not read: \(LocalServer.errorText(a))")
                throw ExitCode(1)
            }
            print(s.enabled ? "The kids area is on. Forgotten the PIN? sudo \(Product.identifier)-server kids pin <new PIN>"
                : "The kids area is off. It is switched on in the app, under Settings.")
        }
    }

    struct Pin: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "pin", abstract: "Replace a forgotten parent PIN.")
        @OptionGroup var place: LocalServer.Place
        @Argument(help: "New PIN, 4 to 8 digits.") var pin: String

        func run() async throws {
            let s = try place.connectTo()
            let before = try await s.request("/kids")
            guard before.status == 200, let state = try? JSON.decode(KidsArea.self, before.body) else {
                print("Not read: \(LocalServer.errorText(before))")
                throw ExitCode(1)
            }
            guard state.enabled else {
                print("The kids area is off, there is no parent PIN to replace.")
                throw ExitCode(1)
            }
            let a = try await s.request("/kids", method: .PATCH, body: JSON.encode(KidsAreaChange(pin: pin)))
            guard a.status == 200 else {
                print("Not changed: \(LocalServer.errorText(a))")
                throw ExitCode(1)
            }
            print("The new parent PIN applies from now on, on all devices.")
        }
    }
}
