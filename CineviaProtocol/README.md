# CineviaProtocol

Codable types for the library protocol: all schemas from `../protocol/openapi.yaml` and the inputs and
outputs of the MCP tools from `../protocol/mcp.md` (`ToolData`). No third-party packages. On
Linux only `FoundationEssentials` (without ICU), like the server; a static musl program that uses the
package is 11 MB when stripped.

The server, the app and `CineviaMCP` include the package:

```swift
.package(path: "../CineviaProtocol")   // or the repository URL
.product(name: "CineviaProtocol", package: "CineviaProtocol")
```

## Version

The package carries the version of the repository (2.0.0, `Sources/cinevia-server/Version.swift`; the owner
sets the tag `v2.0.0`). It lives as a subfolder in the repository and is included by path (see above),
so the package has no number of its own. The protocol version is separate from that, in
`WireProtocol.version` (`1.0.0-rc.1`).

## Rules

| Topic | How |
|---|---|
| Field names | Swift in camelCase (`titleId`), on the wire as in the description (`title_id`), defined in the `CodingKeys`. Work with `WireProtocol.encoder`/`WireProtocol.decoder` or plain coders, without `keyDecodingStrategy`. |
| Enums | Open structs (`OpenEnum`): known values as constants (`.confirmed`), unknown ones are preserved (`isKnown == false`). This way new values within v2 break no client (conformance.md G2). |
| Missing values | Optional fields are omitted; when reading, missing and `null` are equal. Exception `IdentityChange`: `Changeable<T>` distinguishes `.unchanged` (missing), `.delete` (`null`) and `.set(value)`. |
| Timestamps | `Timestamp` is text (RFC 3339), so fractional seconds and notation pass through unchanged. |
| Capability rules | `Capabilities.effective(forValue: OfferFeatures(...))` applies the rules to an offer and returns the effective lists and the numbers of the rules; `reason(_:_:rule:)` builds the `Reason` with `rule` and hint. The server and the example catalog evaluate the same way with it. |
| Free content | `JSONValue` (e.g. `Evidence.value`, `Event.data`, `JobCreation.parameter`). Unknown fields of `Problem` are in `further`. |

## Tests

```bash
swift test
ruby scripts/examples.rb   # after every change to openapi.yaml, writes Tests/.../Examples.json
```

- Every example from openapi.yaml (87) is decoded and encoded again and must stay the same
  (numbers by value: `12.0` equals `12`).
- Every schema has a Swift type, every object the same fields as the description, every
  enum the same values.
- `CapabilityRuleTests`: evaluation of `Capabilities.rules` (`effective(forValue:)`), intersection of the lists,
  smallest bitrate, width or height for `from_resolution`, unknown fields in `when` and `only`.
- Via the SHA-256 of openapi.yaml the test notices when the script has not been run again.

Linux (Static Linux SDK, swift.org toolchain 6.4.2):

```bash
TOOLCHAINS=swift swift build --swift-sdk aarch64-swift-linux-musl --scratch-path .build/linux
```
