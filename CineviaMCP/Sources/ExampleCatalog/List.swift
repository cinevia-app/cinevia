import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Watch list per account as on the server (openapi.yaml `/lists/{list}`), only in memory. Without the
/// event `list.changed` (the example server does not send `progress.changed` either).
extension Catalog {
    public enum ListSet: Sendable, Equatable { case saved(ListItem, new: Bool), titleUnknown }

    public func listTitle(_ list: String, account: String) -> Set<String> { Set((lists[list + "|" + account] ?? [:]).keys) }

    public func listItem(_ list: String, account: String, title: String) -> ListItem? {
        lists[list + "|" + account]?[title].map { ListItem(titleId: title, list: list, addedAt: $0) }
    }

    /// Most recently added first (ISO timestamps sort correctly as text), in short form.
    public func listItems(_ list: String, account: String, language: String = "de") -> [ListItem] {
        (lists[list + "|" + account] ?? [:]).sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map { id, time in
            var k = existing[id].map { short($0, language: language) }
            k?.watchlisted = list == Lists.watchlist ? true : nil
            return ListItem(titleId: id, list: list, addedAt: time, title: k)
        }
    }

    public func listAdd(_ list: String, account: String, title: String) -> ListSet {
        guard existing[title] != nil else { return .titleUnknown }
        let s = list + "|" + account
        if let z = lists[s]?[title] { return .saved(ListItem(titleId: title, list: list, addedAt: z), new: false) }
        let z = now()
        lists[s, default: [:]][title] = z
        return .saved(ListItem(titleId: title, list: list, addedAt: z), new: true)
    }

    public func listRemove(_ list: String, account: String, title: String) { lists[list + "|" + account]?[title] = nil }
}

extension ExampleRest {
    func list(_ name: String, _ q: [String: [String]], _ a: HTTPRequest, _ z: AccessGrant) async -> HTTPResponse {
        guard Lists.known.contains(name) else { return Self.listUnknown(name) }
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 50
        guard (1...500).contains(limit) else { return Self.invalidField("limit", Message("range_between", ["from": .whole(1), "to": .whole(500)])) }
        guard let s = TitleFilter.textLanguage(q["language"]?.first, acceptLanguage: a.header["accept-language"]) else {
            return Self.invalidField("language", Message("text_language"))
        }
        let all = await catalog.listItems(name, account: account(z), language: s)
        let start = q["after"]?.first.flatMap { Int($0.dropFirst()) } ?? 0
        return Self.json(200, Listing(Array(all.dropFirst(start).prefix(limit)), next: start + limit < all.count ? "o\(start + limit)" : nil))
    }

    func listItem(_ name: String, _ title: String, _ a: HTTPRequest, _ z: AccessGrant) async -> HTTPResponse {
        guard Lists.known.contains(name) else { return Self.listUnknown(name) }
        let account = account(z)
        switch a.method {
        case "PUT":
            switch await catalog.listAdd(name, account: account, title: title) {
            case .titleUnknown: return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(title)]))
            case let .saved(e, new): return Self.json(new ? 201 : 200, e)
            }
        case "DELETE":
            await catalog.listRemove(name, account: account, title: title)
            return HTTPResponse(status: 204, header: [], content: .data(Data()))
        default:
            guard let e = await catalog.listItem(name, account: account, title: title) else {
                return Self.message(404, .notFound, Message("not_on_list", ["title_id": .text(title), "list": .text(name)]))
            }
            return Self.json(200, e)
        }
    }

    static func listUnknown(_ name: String) -> HTTPResponse { message(404, .notFound, Message("list_unknown", ["list": .text(name)])) }

    /// Error with `detail_code` and `detail_values` from a message.
    static func message(_ status: Int, _ code: ErrorCode, _ m: Message) -> HTTPResponse {
        var f = Problem(status: status, code: code, detail: m.text)
        f.detailCode = m.code
        f.detailValues = m.valuesOrNil
        let data = (try? JSONValue.off(f).data()) ?? Data()
        return HTTPResponse(status: status, header: [("Content-Type", "application/problem+json")], content: .data(data))
    }
}
