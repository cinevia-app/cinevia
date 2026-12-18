import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Check {
    /// S52: read profiles; with `maintain` and `control`, create a check profile (FSK 0, PIN), switch to it with a
    /// wrong and the right PIN, check the age rating in `/titles` and the detail view, switch back and delete
    /// the profile again.
    func s52() async throws {
        let t = try token()
        let l = try await client.request("GET", "/profiles", token: t)
        if l.status == 404, (try? WireProtocol.decoder.decode(Problem.self, from: l.data))?.detailCode == "path_unknown" {
            throw Skip(reason: "server does not know /profiles")
        }
        guard check(l.status == 200, "GET /profiles: status \(l.status)") else { return }
        json(l, "GET /profiles")
        let profiles = try decode(Listing<Profile>.self, l, "GET /profiles").items
        check(profiles.filter(\.standard).count == 1, "GET /profiles: \(profiles.filter(\.standard).count) standard profiles instead of 1")
        check(Set(profiles.map(\.id)).count == profiles.count, "GET /profiles: duplicate IDs")
        check(!String(decoding: l.data, as: UTF8.self).contains("\"pin\""), "GET /profiles: field pin in the response (only pin_set allowed)")
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard check(me.profileId.map { id in profiles.contains { $0.id == id } } == true,
                     "GET /me: profile_id \(me.profileId ?? "-") is not in GET /profiles") else { return }
        let before = profiles.first { $0.id == me.profileId }!
        if let p = profiles.first {
            let e = try await client.request("GET", "/profiles/\(p.id)", token: t)
            check(e.status == 200 && (try? WireProtocol.decoder.decode(Profile.self, from: e.data)) == p, "GET /profiles/\(p.id): status \(e.status) or different from the list")
        }
        problem(try await client.request("GET", "/profiles/per-999999", token: t), 404, "not_found", "unknown profile")
        guard me.permissions.contains(.maintain), me.permissions.contains(.control) else {
            k.hints.append("S52: \(profiles.count) profiles read; creating and switching skipped (token without maintain and control)")
            return
        }

        // Before: what a profile with FSK 0 should see (only if the own profile has no limit)
        let all = Set(try await allTitle().map(\.id))
        let from0 = Set(try decode(SearchResult.self, try await client.request("GET", "/titles?fsk=0&limit=500", token: t), "GET /titles?fsk=0").items.map(\.id))

        let seriesBefore = Set(try decode(SeriesList.self, try await client.request("GET", "/series?limit=500", token: t), "GET /series").items.map(\.id))
        // File for timing the media lock (Range 0-1023): rated 0, otherwise any (then 403)
        var measurementFile: String?
        if let visible = from0.sorted().first ?? all.sorted().first {
            let f = try await client.request("GET", "/titles/\(visible)/variants", token: t)
            measurementFile = (try? WireProtocol.decoder.decode(Listing<File>.self, from: f.data))?.items.first?.id
        }
        let withoutFsk = before.fsk == nil ? try await rangeTimes(measurementFile, t) : nil
        // Media lock: a file that belongs only to a title locked for FSK 0 (read it beforehand;
        // with the profile, /titles/{id} itself is locked)
        var lockedFile: String?
        if let g = all.subtracting(from0).sorted().first {
            let f = try await client.request("GET", "/titles/\(g)", token: t)
            lockedFile = (try? WireProtocol.decoder.decode(Title.self, from: f.data))?.variants.first { $0.titleId == g }?.id
        }

        let pin = "5252"
        let a = try await client.request("POST", "/profiles", json: Data(#"{"name": "Check S52", "fsk": 0, "pin": "\#(pin)"}"#.utf8), token: t)
        guard check(a.status == 201, "POST /profiles: status \(a.status) instead of 201") else { return }
        let new = try decode(Profile.self, a, "POST /profiles")
        check(new.pinSet && new.fsk == 0 && !new.standard, "POST /profiles: pin_set \(new.pinSet), fsk \(new.fsk.map(String.init) ?? "-")")
        check(!String(decoding: a.data, as: UTF8.self).contains(pin), "POST /profiles: the PIN is in the response")
        problem(try await client.request("POST", "/profiles", json: Data(#"{"name": "Check S52", "color": "red"}"#.utf8), token: t),
                400, "invalid_request", "POST /profiles with color red")

        var switched = false
        do {
            problem(try await client.request("PATCH", "/me", json: Data(#"{"profile_id": "\#(new.id)", "pin": "0000"}"#.utf8), token: t),
                    403, "pin_wrong", "PATCH /me with wrong PIN")
            let w = try await client.request("PATCH", "/me", json: Data(#"{"profile_id": "\#(new.id)", "pin": "\#(pin)"}"#.utf8), token: t)
            if check(w.status == 200, "PATCH /me with PIN: status \(w.status) instead of 200") {
                switched = true
                check((try? WireProtocol.decoder.decode(Me.self, from: w.data))?.profileId == new.id, "PATCH /me: profile_id not \(new.id)")
                let view = Set(try decode(SearchResult.self, try await client.request("GET", "/titles?limit=500", token: t), "GET /titles with profile").items.map(\.id))
                if before.fsk == nil, all.count < 500 {
                    check(view == from0, "GET /titles with FSK 0 profile: \(view.count) titles instead of \(from0.count) as in /titles?fsk=0")
                }
                if let locked = all.subtracting(from0).sorted().first {
                    let d = try await client.request("GET", "/titles/\(locked)", token: t)
                    problem(d, 403, "age_rating", "GET /titles/\(locked) with FSK 0 profile")
                    // Media of the locked title: file, stream (Range), chapters, poster
                    if let gd = lockedFile {
                        problem(try await client.request("GET", "/files/\(gd)/stream", header: ["Range": "bytes=0-1023"], token: t, atMost: 4096),
                                403, "age_rating", "GET /files/\(gd)/stream with FSK 0 profile")
                        problem(try await client.request("GET", "/files/\(gd)", token: t), 403, "age_rating", "GET /files/\(gd) with FSK 0 profile")
                        problem(try await client.request("GET", "/files/\(gd)/chapters", token: t), 403, "age_rating", "GET /files/\(gd)/chapters with FSK 0 profile")
                    }
                    let image = try await client.request("GET", "/titles/\(locked)/images/poster", token: t, atMost: 4096)
                    if image.status == 404 {
                        k.hints.append("S52: /titles/\(locked)/images/poster with FSK 0 profile 404 (server without image lock, or the image does not exist)")
                    } else {
                        problem(image, 403, "age_rating", "GET /titles/\(locked)/images/poster with FSK 0 profile")
                    }
                    k.hints.append("S52: media of \(locked) locked with FSK 0 profile (file \(lockedFile ?? "none"), poster \(image.status))")
                } else {
                    k.hints.append("S52: every title is rated 0, lock of the detail view not checkable")
                }
                // Series without a visible episode: images and episode list 403 (missing from /series)
                let seriesWith = Set(try decode(SeriesList.self, try await client.request("GET", "/series?limit=500", token: t), "GET /series with profile").items.map(\.id))
                check(seriesWith.isSubset(of: seriesBefore), "GET /series with FSK 0 profile: series that do not exist without the profile")
                if let locked = seriesBefore.subtracting(seriesWith).sorted().first {
                    for path in ["/series/\(locked)/images/poster", "/series/\(locked)/episodes"] {
                        let a = try await client.request("GET", path, token: t)
                        if a.status == 404, path.hasSuffix("poster") {
                            k.hints.append("S52: \(path) with FSK 0 profile 404 (server without lock of series images, or the image does not exist)")
                        } else {
                            problem(a, 403, "age_rating", "GET \(path) with FSK 0 profile")
                        }
                    }
                }
                if let withoutFsk, let with = try await rangeTimes(measurementFile, t) {
                    k.hints.append("S52: media lock, Range 0-1023 of \(measurementFile!), median of 30: profile without FSK \(withoutFsk), with FSK 0 \(with)")
                }
            }
        } catch {
            messages.append("S52: \(error)")
        }
        // Clean up: switch back (a profile with a PIN would only work with the PIN, then to the standard profile) and delete
        if switched {
            let target = before.pinSet ? "null" : "\"\(before.id)\""
            let z = try await client.request("PATCH", "/me", json: Data(#"{"profile_id": \#(target)}"#.utf8), token: t)
            check(z.status == 200, "PATCH /me back: status \(z.status)")
        }
        check(try await client.request("DELETE", "/profiles/\(new.id)", token: t).status == 204, "DELETE /profiles/\(new.id) not 204")
        check(try await client.request("GET", "/profiles/\(new.id)", token: t).status == 404, "GET /profiles/\(new.id) after DELETE not 404")
        k.hints.append("S52: \(profiles.count) profiles, check profile \(new.id) (FSK 0, PIN) created, switched to and deleted; \(all.subtracting(from0).count) of \(all.count) titles locked for FSK 0")
    }

    /// Median response time of 30 range requests as text ("1.2 ms (206)"); nil without a file or with a
    /// status other than 206 and 403 (locked: the check still runs completely).
    private func rangeTimes(_ file: String?, _ t: String) async throws -> String? {
        guard let file else { return nil }
        var z: [Double] = []
        var status = 0
        let clock = ContinuousClock()
        for _ in 0..<30 {
            let start = clock.now
            let a = try await client.request("GET", "/files/\(file)/stream", header: ["Range": "bytes=0-1023"], token: t, atMost: 4096)
            guard a.status == 206 || a.status == 403 else { return nil }
            status = a.status
            let d = clock.now - start
            z.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        let m = z.sorted()[z.count / 2]
        return "\(Double(Int(m * 10)) / 10) ms (\(status))"
    }
}
