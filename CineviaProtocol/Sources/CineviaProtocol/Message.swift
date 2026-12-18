/// A text the server produces, as a stable code with values (protocol/messages.md).
///
/// In the JSON, next to the text `<field>` there is a `<field>_code` and, if the text contains values,
/// `<field>_values` (object). Clients translate by the code and fill in the values;
/// for unknown codes they show the text. Codes never change their meaning, new ones
/// are added. The English templates are in `MessageCatalog.english`.
public struct Message: Sendable, Equatable {
    public var code: String
    public var values: [String: JSONValue]

    public init(_ code: String, _ values: [String: JSONValue] = [:]) {
        self.code = code
        self.values = values
    }

    /// Text from the template; without a template, the code.
    public var text: String { MessageCatalog.text(code, values) }
    /// `values` for the JSON (`nil` instead of an empty object).
    public var valuesOrNil: [String: JSONValue]? { values.isEmpty ? nil : values }

    /// With a part message as value `name`: `name` (text), `name_code` and `name_values`.
    /// Clients first translate the part message and then fill it in.
    public func withPart(_ name: String, _ m: Message) -> Message {
        var r = self
        r.values[name] = .text(m.text)
        r.values[name + "_code"] = .text(m.code)
        if !m.values.isEmpty { r.values[name + "_values"] = .object(m.values) }
        return r
    }
}

/// Templates of the message codes. `{name}` stands for `values[name]`; lists are joined with ", ",
/// numbers are written without needless decimal places. If there is `name_code`, the value
/// is a part message: its text comes from `name_code` and `name_values`.
public enum MessageCatalog {

    /// English text of `code` with the values filled in; without a template, the code itself.
    public static func text(_ code: String, _ values: [String: JSONValue]) -> String {
        text(code, values, catalog: english, style: .english, partText: { text($0, $1) })
    }

    /// How values are written into a template.
    public struct Style: Sendable {
        public var yes: String, no: String, decimalSeparator: Character
        public init(yes: String, no: String, decimalSeparator: Character) {
            self.yes = yes; self.no = no; self.decimalSeparator = decimalSeparator
        }
        public static let english = Style(yes: "yes", no: "no", decimalSeparator: ".")
    }

    /// Text of `code` from `catalog`; a value with `<name>_code` is a part message, written by `partText`.
    public static func text(_ code: String, _ values: [String: JSONValue], catalog: [String: String], style: Style,
                            partText: (String, [String: JSONValue]) -> String) -> String {
        guard let template = catalog[code] else { return code }
        var r = "", name = "", inName = false
        for z in template {
            if z == "{" { inName = true; name = ""; continue }
            if z == "}", inName {
                if case let .text(c)? = values[name + "_code"] {
                    var w: [String: JSONValue] = [:]
                    if case let .object(o)? = values[name + "_values"] { w = o }
                    r += partText(c, w)
                } else { r += values[name].map { write($0, style) } ?? "{\(name)}" }
                inName = false
                continue
            }
            if inName { name.append(z) } else { r.append(z) }
        }
        return r
    }

    static func write(_ w: JSONValue, _ style: Style) -> String {
        switch w {
        case .null: ""
        case let .bool(b): b ? style.yes : style.no
        case let .whole(i): String(i)
        case let .number(d): d.rounded() == d && abs(d) < 1e15 ? String(Int64(d))
            : String(String((d * 1000).rounded() / 1000).map { $0 == "." ? style.decimalSeparator : $0 })
        case let .text(s): s
        case let .list(l): l.map { write($0, style) }.joined(separator: ", ")
        case .object: ""
        }
    }
}
