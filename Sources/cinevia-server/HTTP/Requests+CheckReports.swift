import CineviaProtocol
import NIOCore
import NIOHTTP1

extension RequestHandler {
    struct CheckReportList: Codable { var items: [CheckReport] }

    /// `GET /titles/{id}/check-reports?model=&file_id=`
    func checkReportsRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let q = Query(k.uri)
        let model = q.earliest("model"), file = q.earliest("file_id")
        let catalog = services.catalog
        inPool(context, k, { try catalog.checkReports(n, model: model, fileId: file) }) { b in
            guard let b else { return self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(CheckReportList(items: b)))
        }
    }

    /// `PUT /titles/{id}/check-reports`: 201 new, 200 replaced.
    func checkReportReport(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8]) {
        guard let n = titleNumber(context, k, id), let b = readInto(CheckReport.self, context, k, content) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.checkReportReport(n, b) }) { r in
            switch r {
            case let .new(b):
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Product.apiVersion)/titles/\(id)/check-reports")
                self.json(context, k, .created, JSON.encode(b), header: h)
            case let .replaced(b):
                self.json(context, k, .ok, JSON.encode(b))
            case let .invalid(m):
                self.failure(context, k, .badRequest, "invalid_request", m)
            case .notFound:
                self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            }
        }
    }
}
