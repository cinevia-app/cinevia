import CineviaMCP
import CineviaProtocol

extension LegacyV1 {
    /// The German MCP tool names as hidden aliases: v1 argument names in, v1 result names and German texts out.
    static var mcpAliases: [String: ToolAlias] {
        var r: [String: ToolAlias] = [:]
        for (old, new) in tools {
            r[old] = ToolAlias(tool: new,
                               arguments: { translate($0, keys: keys, values: values) },
                               result: { response(germanProse($0)) })
        }
        return r
    }
}
