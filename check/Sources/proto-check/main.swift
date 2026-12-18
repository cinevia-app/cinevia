import Foundation
import Check

// Conformance check of a server, levels A to C (protocol/conformance.md 3.4).
//
//   proto-check --url http://127.0.0.1:8443 [--token mh1_...] [--pairing-log server.log]
//               [--pairing-code 123456] [--insecure | --pin <spki>] [--file dat-1]
//               [--sse-seconds 25] [--level A|B|C] [--only S01,S19] [--report path/without-extension]
//
// Without --token the check pairs by itself (code from --pairing-log or --pairing-code). Levels B and C
// always pair a device (code needed); C needs --token with the maintain permission and briefly changes a
// title (S36, restored afterwards).
// Result: <report>.md and <report>.json; exit 0 if no MUST point deviates, otherwise 1.

func help() -> Never {
    print("""
    proto-check --url <server> [--token T] [--pairing-log FILE] [--pairing-code C]
                [--insecure] [--pin SPKI] [--file ID] [--sse-seconds S] [--level A|B|C] [--only S01,S02]
                [--test-media FOLDER] [--scan] [--snapshot FILE] [--old-snapshot FILE] [--move FOLDER] [--detect] [--assignment] [--restart-probe] [--report PATH] [--quiet]
    The token can also come from the environment variable CHECK_TOKEN.
    """)
    exit(2)
}

var url: URL?
var e = ServerSettings(url: URL(string: "http://127.0.0.1:8443")!)
var report: String?
var quiet = false
var arg = CommandLine.arguments.dropFirst().makeIterator()
/// "S12-S24" -> S12, S13, ..., S24; everything else unchanged.
func points(_ s: String) -> [String] {
    let parts = s.split(separator: "-")
    guard parts.count == 2, parts.allSatisfy({ $0.hasPrefix("S") }), let from = Int(parts[0].dropFirst()), let to = Int(parts[1].dropFirst()),
          from <= to, to - from < 200 else { return [s] }
    return (from...to).map { String(format: "S%02d", $0) }
}
@MainActor func value(_ name: String) -> String {
    guard let w = arg.next() else { FileHandle.standardError.write(Data("\(name) needs a value\n".utf8)); exit(2) }
    return w
}
while let a = arg.next() {
    switch a {
    case "--url": url = URL(string: value(a))
    case "--token": e.token = value(a)
    case "--pairing-log": e.pairingLog = value(a)
    case "--pairing-code": e.pairingCode = value(a)
    case "--insecure": e.insecure = true
    case "--pin": e.pin = value(a)
    case "--file": e.file = value(a)
    case "--test-media": e.testMedia = value(a)
    case "--scan": e.scan = true
    case "--move": e.move = value(a)
    case "--restart-probe": e.restartProbe = true
    case "--detect": e.detect = true
    case "--assignment": e.assignment = true
    case "--snapshot": e.snapshot = value(a)
    case "--old-snapshot": e.oldStatus = value(a)
    case "--sse-seconds": e.sseSeconds = Double(value(a)) ?? 25
    // Expand ranges like S01-S07 (run 49: previously skipped silently, level A ran with 13 instead of 46 points)
    case "--only": e.only = Set(value(a).split(separator: ",").flatMap { points(String($0)) })
    case "--level":
        guard let s = Tier(rawValue: value(a).uppercased()) else { FileHandle.standardError.write(Data("--level A, B or C\n".utf8)); exit(2) }
        e.level = s
    case "--report": report = value(a)
    case "--quiet": quiet = true
    case "-h", "--help": help()
    default:
        FileHandle.standardError.write(Data("Unknown argument \(a)\n".utf8))
        help()
    }
}
guard let url else { help() }
if e.pin != nil, !Client.seesCertificate {
    FileHandle.standardError.write(Data("--pin works only on macOS (FoundationNetworking does not expose the certificate); use --insecure\n".utf8))
    exit(2)
}
if e.token == nil, let t = ProcessInfo.processInfo.environment["CHECK_TOKEN"] { e.token = t }
e.url = url

let check = Check(e)
let result = await check.runFrom { b in
    guard !quiet else { return }
    let characters = switch b.result { case .passed: "ok  "; case .deviation: "DEV "; case .skipped: "--  " }
    print("\(characters) \(b.point.id) \(b.point.title)\(b.messages.isEmpty ? "" : ": " + b.messages.joined(separator: "; "))")
}
if let report {
    try result.markdown().write(toFile: report + ".md", atomically: true, encoding: .utf8)
    try result.json().write(to: URL(fileURLWithPath: report + ".json"))
    print("Report: \(report).md, \(report).json")
}
let z = result.count
print("\(result.passed ? "passed" : "NOT passed"): \(z[.passed] ?? 0) ok, \(z[.deviation] ?? 0) deviations, \(z[.skipped] ?? 0) skipped")
exit(result.passed ? 0 : 1)
