import ExampleCatalog
import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import SocketHTTP
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MCP example server: in-memory catalog with six titles, Streamable HTTP at /mcp and the REST layer
// of stages A to C at /api/v2 (ExampleRest; synthetic file bytes) for the conformance check.
//
//   mcp-example-server [--host 127.0.0.1] [--port 8765] [--token SECRET] [--test-media FOLDER]
//   mcp-example-server --demo <folder> --test-media <folder>   # demo catalog instead of example data (Demo.swift)
//   mcp-example-server --tools     # print tools/list as JSON (for protocol/mcp.md)
//   mcp-example-server --requests-per-second 20   # request limit per token as on the server (burst 3x), 0 = off (default 20)
//   mcp-example-server --synthetic 10000   # load test: add synthetic titles (50 series of 20 episodes)
//   mcp-example-server --negotiate tit-0006 ger-bedroom   # NegotiateResponse as JSON (for openapi.yaml)
//   mcp-example-server --converter-demo   # simulated converter recognizes bitmap subtitles (recognize_subtitles, Detect.swift)
//   mcp-example-server --converter-without-tesseract   # same, but reports missing: tesseract; recognize_subtitles waits
//
// Token also via the environment variable MCP_TOKEN. With --test-media the synthetic media from
// check/test-media.sh are added as further titles, with real bytes, tech info and chapters from the expected values.  // language-check: german-data (path)

func message(_ s: String) {
    let time = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
    errorOutput("[\(time)] \(s)\n")
}

var host = "127.0.0.1"
var port: UInt16 = 8765
var token = ProcessInfo.processInfo.environment["MCP_TOKEN"]
var onlyTools = false
var negotiate: (title: String, device: String)?
var testMediaFolder: String?
/// Demo catalog (Demo.swift): catalog.json and poster/ in this folder, needs --test-media
var demoFolder: String?
var synthetic: Int?
var requestsPerSecond = 20
/// Simulated converter for recognize_subtitles (Detect.swift)
var converterDemo: ConverterDemo?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let a = arguments.next() {
    switch a {
    case "--host": host = arguments.next() ?? host
    case "--port": port = arguments.next().flatMap(UInt16.init) ?? port
    case "--token": token = arguments.next()
    case "--tools": onlyTools = true
    case "--test-media": testMediaFolder = arguments.next()
    case "--demo": demoFolder = arguments.next()
    case "--requests-per-second":
        requestsPerSecond = arguments.next().flatMap { Int($0) } ?? requestsPerSecond
    case "--synthetic": synthetic = arguments.next().flatMap { Int($0) }
    case "--converter-demo": converterDemo = ConverterDemo()
    case "--converter-without-tesseract":
        converterDemo = ConverterDemo(tesseract: false)
    case "--negotiate":
        guard let t = arguments.next(), let g = arguments.next() else { message("--negotiate <title_id> <device_id>"); exit(2) }
        negotiate = (t, g)
    case "-h", "--help":
        print("mcp-example-server [--host 127.0.0.1] [--port 8765] [--token SECRET] [--test-media FOLDER] [--tools]")
        exit(0)
    default:
        message("Unknown argument \(a)")
        exit(2)
    }
}

var testMedia: [TestMedium] = []
if let folder = testMediaFolder {
    do {
        testMedia = try TestMedia.load(folder: folder)
        message("Test media: \(testMedia.count) from \(folder) (\(testMedia.map { "\($0.title.id) \($0.name)" }.joined(separator: ", ")))")
    } catch {
        message("Test media in \(folder) not readable: \(error)")
        exit(2)
    }
}
let catalog: Catalog
if let folder = demoFolder {
    do {
        let demo = try Demo.load(folder: folder, testMedia: testMedia)
        message("Demo catalog: \(demo.title.count) titles, \(demo.progressUpdates.count) progress entries from \(folder)")
        catalog = Catalog(demo: demo)
    } catch {
        message("Demo catalog in \(folder) not readable: \(error)")
        exit(2)
    }
} else {
    catalog = synthetic.map { Catalog.synthetic($0) } ?? Catalog(testMedia: testMedia)
}

await catalog.converterDemoSet(converterDemo)

if let (title, device) = negotiate {
    do {
        let response = try await catalog.handleFrom(titleID: title, deviceID: device)
        print(try JSONValue.off(response).jsonText(pretty: true))
        exit(0)
    } catch {
        message("\(error)")
        exit(1)
    }
}
let transport = await ExampleServer.build(catalog: catalog, token: token, proto: { message("mcp: \($0)") })

if onlyTools {
    let list = await transport.server.processRequest(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], session: nil)
    print(list["result"]!.jsonText(pretty: true))
    exit(0)
}

let rest = ExampleRest(catalog: catalog, token: token, proto: { message("rest: \($0)") })
await rest.limitSet(perSecond: requestsPerSecond, peak: requestsPerSecond * 3)
let http = SocketHTTPServer(host: host, port: port, proto: { message("http: \($0)") }) { request in
    ExampleRest.responsible(request) ? await rest.process(request) : await transport.process(request)
}
do {
    try http.start()
} catch {
    message("Start failed: \(error)")
    exit(1)
}
message("MCP example server at http://\(host):\(http.port)/mcp, REST at /api/v2 (token: \(token == nil ? "off" : "on"), protocol \(MCPServer.protocolVersions.joined(separator: ", ")), stateless from 2026-07-28)")
while true { try? await Task.sleep(for: .seconds(3600)) }
