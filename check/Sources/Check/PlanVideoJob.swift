import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Check {
    /// S53: create a `convert_video` job for a DVD variant (probe of 10 s), check the parameters from the
    /// IFO, the place in the queue and rejection, cancel the own job again.
    /// Computes nothing: if a converter claims it in that short time, `DELETE` cancels it.
    func s53() async throws {
        let t = try token()
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.maintain) else { throw Skip(reason: "token without maintain") }
        var dvds = k.discImages.filter { !Self.bluray($0.file) && $0.file.tech.video?.codec == .mpeg2 }
        if dvds.isEmpty {
            for x in try await allTitle().prefix(Self.discImageSearch) {
                let a = try await client.request("GET", "/titles/\(x.id)", token: t)
                guard a.status == 200, let v = try? WireProtocol.decoder.decode(Title.self, from: a.data) else { continue }
                dvds += v.variants.filter { [.iso, .img].contains($0.tech.container) && !Self.bluray($0) && $0.tech.video?.codec == .mpeg2 }
                    .map { (v.id, $0) }
                if !dvds.isEmpty { break }
            }
        }
        guard let (dvdTitle, dvd) = dvds.first else { throw Skip(reason: "no DVD with MPEG-2 among the first \(Self.discImageSearch) titles") }

        let creation = #"{"kind": "convert_video", "file_id": "\#(dvd.id)", "parameter": {"only_seconds": 10}}"#
        let a = try await client.request("POST", "/jobs", json: Data(creation.utf8), token: t)
        if [404, 405].contains(a.status) { throw Skip(reason: "server does not know POST /jobs (\(a.status))") }
        if a.status == 400, let f = try? WireProtocol.decoder.decode(Problem.self, from: a.data), f.fields?.contains(where: { $0.field == "kind" }) == true {
            throw Skip(reason: "server does not know convert_video (\(f.detail ?? f.code.rawValue))")
        }
        guard check([200, 201].contains(a.status), "POST /jobs convert_video \(dvd.id): status \(a.status) instead of 201 (\(String(decoding: a.data.prefix(300), as: UTF8.self)))") else { return }
        json(a, "POST /jobs")
        let job = try decode(Job.self, a, "POST /jobs")
        let own = a.status == 201
        if !own { k.hints.append("S53: \(job.id) already exists for \(dvd.id) (\(job.status.rawValue)); not canceled") }

        check(job.kind == .convertVideo && job.fileId == dvd.id, "\(job.id): kind \(job.kind.rawValue), file_id \(job.fileId ?? "-")")
        check(job.target?.video == .h264 && job.target?.container == .mkv,
               "\(job.id): target \(job.target?.video?.rawValue ?? "-")/\(job.target?.container?.rawValue ?? "-") instead of h264/mkv")
        let p = job.parameter ?? [:]
        let sections = p["sections"]?.list ?? []
        if check(!sections.isEmpty, "\(job.id): parameter.sections missing") {
            let size = p["size"]?.whole
            check(sections.first?["from"]?.whole == 0 && (size == nil || sections.last?["to"]?.whole == size), "\(job.id): sections do not cover the title stream")
            for (x, y) in zip(sections, sections.dropFirst()) where x["to"]?.whole != y["from"]?.whole || (y["from"]?.whole ?? 1) % 2048 != 0 {
                messages.append("\(job.id): sections with a gap or not aligned to 2048 bytes (\(x["to"]?.whole ?? -1) / \(y["from"]?.whole ?? -1))")
                break
            }
        }
        let audio = p["audio"]?.list ?? []
        check(audio.allSatisfy { $0["stream"]?.whole.map { (0x80...0xCF).contains($0) } == true },
               "\(job.id): parameter.audio with a stream outside 0x80 to 0xCF")
        check((p["subtitles"]?.list ?? []).allSatisfy { $0["stream"]?.whole.map { (0x20...0x3F).contains($0) } == true },
               "\(job.id): parameter.subtitles with a stream outside 0x20 to 0x3F")
        if let f = p["color_table"]?.list { check(f.count == 16, "\(job.id): color_table with \(f.count) instead of 16 colors") }
        check(p["only_seconds"]?.whole == 10, "\(job.id): parameter.only_seconds \(p["only_seconds"].map { "\($0)" } ?? "-") instead of 10")

        if job.status == .waiting {
            check((job.space ?? 0) >= 1, "\(job.id) waiting without space")
            let l = try await client.request("GET", "/jobs?status=waiting", token: t)
            if check(l.status == 200, "GET /jobs?status=waiting: status \(l.status)") {
                let list = try decode(Listing<Job>.self, l, "GET /jobs?status=waiting").items
                let spaces = list.compactMap(\.space).sorted()
                check(list.contains { $0.id == job.id }, "\(job.id) missing in GET /jobs?status=waiting")
                check(spaces == Array(1...max(1, spaces.count)) || spaces.isEmpty, "GET /jobs?status=waiting: space \(spaces.prefix(8)) not 1, 2, 3, ...")
            }
            k.hints.append("S53: \(job.id) for \(dvd.id) in place \(job.space ?? 0), \(sections.count) sections, \(audio.count) audio tracks"
                              + (job.messageCode.map { ", message \($0)" } ?? ""))
        }
        problem(try await client.request("POST", "/jobs", json: Data(#"{"kind": "convert_video", "file_id": "\#(dvd.id)", "parameter": {"crf": 40}}"#.utf8), token: t),
                400, "invalid_request", "POST /jobs convert_video with crf 40")

        // Batch (extension, server session 16): the same title once more and a title without a DVD; creates
        // nothing new if the first original variant is the one checked (otherwise the new one is canceled)
        let withoutDVD = try await allTitle().first { $0.id != dvdTitle && $0.conversion == nil }
        let list = [dvdTitle] + (withoutDVD.map { [$0.id] } ?? [])
        let st = try await client.request("POST", "/jobs/batch", json: Data(#"{"kind": "convert_video", "title_ids": [\#(list.map { "\"\($0)\"" }.joined(separator: ", "))], "parameter": {"only_seconds": 10}}"#.utf8), token: t)
        if [404, 405].contains(st.status) {
            k.hints.append("S53: POST /jobs/batch does not exist (\(st.status))")
        } else if check([200, 201].contains(st.status), "POST /jobs/batch: status \(st.status) (\(String(decoding: st.data.prefix(300), as: UTF8.self)))") {
            let r = try decode(BatchResult.self, st, "POST /jobs/batch")
            for a in r.items where a.id != job.id && a.status == .waiting {
                _ = try await client.request("DELETE", "/jobs/\(a.id)", token: t)
            }
            let done = try await allTitle().first { $0.id == dvdTitle }?.conversion == .done
            if done {
                // already converted: the batch creates nothing for it
                check(r.items.isEmpty && r.rejected.contains { $0.titleId == dvdTitle && $0.reasonCode == "already_converted" },
                       "POST /jobs/batch: \(dvdTitle) is converted, but not rejected with already_converted")
            } else {
                check(r.items.count == 1, "POST /jobs/batch: \(r.items.count) jobs for \(dvdTitle) instead of 1")
                check(r.new == 0 || r.items.first?.id != job.id, "POST /jobs/batch: new \(r.new), but \(job.id) was already open")
            }
            if let o = withoutDVD {
                check(r.rejected.contains { $0.titleId == o.id }, "POST /jobs/batch: \(o.id) without DVD not rejected (\(r.rejected.map(\.titleId)))")
            }
            k.hints.append("S53: batch with \(list.joined(separator: ", ")): \(r.items.map(\.id).joined(separator: ", ")), new \(r.new), rejected \(r.rejected.map { "\($0.titleId) \($0.reasonCode ?? "-")" }.joined(separator: ", "))")
        }

        guard own else { return }
        let d = try await client.request("DELETE", "/jobs/\(job.id)", token: t)
        guard check(d.status == 200, "DELETE /jobs/\(job.id): status \(d.status) instead of 200") else { return }
        let g = try decode(Job.self, try await client.request("GET", "/jobs/\(job.id)", token: t), "GET /jobs/\(job.id)")
        check(g.status == .canceled, "\(job.id) after DELETE: status \(g.status.rawValue) instead of canceled")
    }

    /// S56: `POST /jobs/enqueue?probe=1` counts the DVD titles with `conversion: possible` without
    /// creating anything (read-only on the Pi); movies before episodes, cap, 400 above 500.
    func s56() async throws {
        let t = try token()
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.maintain) else { throw Skip(reason: "token without maintain") }
        func waiting() async throws -> Int? {
            let w = try await client.request("GET", "/jobs?status=waiting&limit=500", token: t)
            return w.status == 200 ? (try? WireProtocol.decoder.decode(Listing<Job>.self, from: w.data))?.items.count : nil
        }
        let before = try await waiting()
        let a = try await client.request("POST", "/jobs/enqueue?probe=1", json: Data(#"{"cap": 500}"#.utf8), token: t)
        if [404, 405].contains(a.status) { throw Skip(reason: "server does not know POST /jobs/enqueue (\(a.status))") }
        guard check(a.status == 200, "POST /jobs/enqueue?probe=1: status \(a.status) instead of 200 (\(String(decoding: a.data.prefix(300), as: UTF8.self)))") else { return }
        json(a, "POST /jobs/enqueue")
        let e = try decode(EnqueueResult.self, a, "POST /jobs/enqueue?probe=1")
        check(e.probe, "enqueue?probe=1: probe false")
        check(e.title.allSatisfy { $0.jobId == nil }, "enqueue?probe=1: job_id in the preview")
        check(e.new == e.title.count && e.new <= 500 && e.remaining == e.possible - e.new, "enqueue?probe=1: new \(e.new), titles \(e.title.count), possible \(e.possible), remaining \(e.remaining)")
        check(e.movies + e.episodes == e.new, "enqueue?probe=1: movies \(e.movies) + episodes \(e.episodes) != new \(e.new)")
        if let firstEpisode = e.title.firstIndex(where: { $0.seriesId != nil }) {
            check(e.title[firstEpisode...].allSatisfy { $0.seriesId != nil }, "enqueue?probe=1: movie after an episode")
        }
        let u = try await client.request("GET", "/titles?conversion=possible&limit=1", token: t)
        if u.status == 200, let l = try? WireProtocol.decoder.decode(SearchResult.self, from: u.data), let g = l.total {
            check(g == e.possible, "enqueue?probe=1: possible \(e.possible), GET /titles?conversion=possible counts \(g)")
        }
        if let before, let after = try await waiting() {
            check(after == before, "enqueue?probe=1: waiting jobs \(before) -> \(after) (the preview created some)")
        }
        problem(try await client.request("POST", "/jobs/enqueue?probe=1", json: Data(#"{"cap": 501}"#.utf8), token: t), 400, "invalid_request", "POST /jobs/enqueue cap 501")
        let hours = (e.duration / 360).rounded() / 10
        // skipped (server session 19): every entry names a title or file and a reason
        let skipped = e.skipped ?? []
        check(skipped.allSatisfy { ($0.titleId != nil || $0.path != nil) && !$0.reason.isEmpty }, "enqueue?probe=1: skipped without title_id/path or without reason")
        check(skipped.compactMap(\.titleId).allSatisfy { id in !e.title.contains { $0.titleId == id } }, "enqueue?probe=1: title both in titles and skipped")
        var perReason: [String: Int] = [:]
        for x in skipped { perReason[x.reasonCode ?? "?", default: 0] += max(1, x.episodes ?? 1) }
        k.hints.append("S56: \(e.possible) possible, preview \(e.movies) movies and \(e.episodes) episodes (\(hours) h), \(e.remaining) remaining"
                          + (e.nightWindow.map { ", night window \($0)\(e.nightWindowOpen == true ? " open" : "")" } ?? "")
                          + (perReason.isEmpty ? "" : "; not included: " + perReason.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))
    }
}

extension Check {
    /// S57: `GET /jobs/overview` (numbers agree with `GET /jobs`) and, with `manage`, `GET /settings` and
    /// `PATCH /settings` with an empty body (changes nothing) and an invalid value (`400`, changes nothing).
    /// Read-only on the Pi.
    func s57() async throws {
        let t = try token()
        let a = try await client.request("GET", "/jobs/overview", token: t)
        if [404, 405].contains(a.status) { throw Skip(reason: "server does not know GET /jobs/overview (\(a.status))") }
        guard check(a.status == 200, "GET /jobs/overview: status \(a.status) instead of 200") else { return }
        json(a, "GET /jobs/overview")
        let u = try decode(JobOverview.self, a, "GET /jobs/overview")
        for (s, n) in u.video { check(n <= u.count[s] ?? 0, "overview: video[\(s)] \(n) larger than count[\(s)] \(u.count[s] ?? 0)") }
        check(u.movieSeconds >= 0 && u.usedVideo <= u.used, "overview: movie_seconds \(u.movieSeconds), used_video \(u.usedVideo) > used \(u.used)")
        check((u.speed == nil) == (u.measured == 0), "overview: speed \(String(describing: u.speed)) with measured \(u.measured)")
        if let w = u.waitingOn { check(JobOverview.waitReasons.contains(w), "overview: waiting_on \(w) unknown") }
        check((u.video["waiting"] ?? 0) == 0 || u.nextStart != nil || u.count["running"] ?? 0 > 0,
               "overview: waiting convert_video without next_start")
        let w = try await client.request("GET", "/jobs?status=waiting&kind=convert_video&limit=500", token: t)
        if w.status == 200, let l = try? WireProtocol.decoder.decode(Listing<Job>.self, from: w.data), l.next == nil {
            check(l.items.count == u.video["waiting"] ?? 0, "overview: video waiting \(u.video["waiting"] ?? 0), GET /jobs counts \(l.items.count)")
        }
        var hint = "S57: \(u.message)" + (u.nextStart.map { ", next start \($0)" } ?? "") + (u.waitingOn.map { " (\($0))" } ?? "")
            + (u.eta.map { ", done around \($0)" } ?? "")

        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        let e = try await client.request("GET", "/settings", token: t)
        guard me.permissions.contains(.manage) else {
            check(e.status == 403 || e.status == 404, "GET /settings without manage: status \(e.status) instead of 403")
            k.hints.append(hint + "; settings not checked (token without manage)")
            return
        }
        if e.status == 404 { k.hints.append(hint + "; server does not know GET /settings"); return }
        guard check(e.status == 200, "GET /settings: status \(e.status) instead of 200") else { return }
        json(e, "GET /settings")
        let before = try decode(CineviaProtocol.ServerSettings.self, e, "GET /settings")
        // backup_daily (server session 22) is optional: a server without backups stays conformant
        let optional: Set<String> = [CineviaProtocol.ServerSettings.CodingKeys.backupDaily.rawValue]
        let missing = CineviaProtocol.ServerSettings.changeable.filter { before.origin[$0] == nil }
        check(missing.allSatisfy(optional.contains), "settings: origin without \(missing.filter { !optional.contains($0) })")
        if !missing.isEmpty { k.hints.append("S57: origin without \(missing.joined(separator: ", ")) (optional)") }
        check(CineviaProtocol.ServerSettings.orders.contains(before.conversionOrder), "settings: conversion_order \(before.conversionOrder)")
        check(before.conversionNightWindow == u.nightWindow && before.conversionConcurrent == u.concurrent && before.conversionsPerDay == u.perDay,
               "settings and overview name different values")
        let empty = try await client.request("PATCH", "/settings", json: Data("{}".utf8), token: t)
        if check(empty.status == 200, "PATCH /settings {}: status \(empty.status) instead of 200") {
            var x = try decode(CineviaProtocol.ServerSettings.self, empty, "PATCH /settings {}")
            x.nightWindowOpen = before.nightWindowOpen
            check(x == before, "PATCH /settings {} changed something")
        }
        problem(try await client.request("PATCH", "/settings", json: Data(#"{"conversion_per_day": 0}"#.utf8), token: t), 400, "invalid_request",
                "PATCH /settings conversion_per_day 0")
        let after = try decode(CineviaProtocol.ServerSettings.self, try await client.request("GET", "/settings", token: t), "GET /settings")
        check(after.conversionsPerDay == before.conversionsPerDay, "PATCH with 0 changed conversion_per_day")
        hint += "; settings: night window \(before.conversionNightWindow ?? "none"), \(before.conversionOrder), concurrent "
            + "\(before.conversionConcurrent.map(String.init) ?? "-"), per day \(before.conversionsPerDay.map(String.init) ?? "-")"
        k.hints.append(hint)
    }
}
