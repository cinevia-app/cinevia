import NIOCore
import NIOHTTP1
import CineviaProtocol

extension RequestHandler {
    /// `GET /export[?tokens=true]` (permission `manage`): the same JSON as `cinevia-server
    /// export`, as a download. Installing it only works through the CLI (server stopped).
    func exportDeliver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ from: AccessGrant.Token) {
        let q = Query(k.uri)
        var withTokens = false
        if let t = q.earliest("tokens") {
            guard t == "true" || t == "false" else { return invalid(context, k, "tokens", Message("boolean")) }
            withTokens = t == "true"
        }
        var only: Catalog.Source?
        if let id = q.earliest("source") {
            guard let source = services.catalog.source(id) else {
                return failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(id)]))
            }
            only = source
        }
        let catalog = services.catalog, access = services.access, now = Posix.now, tokens = withTokens, part = only
        inPool(context, k, { () throws -> (String, String) in
            let e = try catalog.export(access: tokens ? try access.export() : nil, source: part, now: now)
            return (try e.text(), e.summary)
        }) { text, together in
            // The variants from the converter are stored per title (`title[].derivations`); the count in the audit
            // and log shows that they are included (owner's finding on the Pi, 10.11.2026)
            let was = (part.map { "Partial export \($0.id)" } ?? "Export") + (tokens ? " with tokens" : "")
            self.services.audit.writeFile("export", from: from.id, target: part?.id, was + ": " + together, now: now)
            self.services.logger.info("\(was): \(together)")
            var h = HTTPHeaders()
            h.add(name: "content-disposition", value: "attachment; filename=\"\(CatalogExport.filename(now))\"")
            self.json(context, k, .ok, Array(text.utf8), header: h)
        }
    }
}
