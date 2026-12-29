/// Devices and tokens for `CatalogExport.access` (only with `--with-tokens` or `?tokens=true`).
/// Tokens are contained only as SHA-256, the secrets stay with the clients; after the move the
/// clients therefore sign in without a new pairing. The server ID moves along, so that the
/// clients recognize the server. Left out are devices that still wait for approval (an older server would let them in) and
/// the accesses own devices fetched for outside (they fetch a new one at home).
extension AccessGrant {
    func export() throws -> CatalogExport.Credentials {
        try db.withLock {
            var devices: [CatalogExport.Credentials.Device] = []
            let g = try db.instruction("SELECT id, name, kind, platform, client, created, capabilities, last_connected, profile, away_allowed FROM device ORDER BY id")
            while try g.line() {
                devices.append(.init(id: g.number(0), name: g.text(1), kind: g.text(2), platform: g.text(3), client: g.text(4), created: g.number(5),
                                     capabilities: g.textOrNil(6), last: g.numberOrNil(7), profile: g.numberOrNil(8),
                                     awayAllowed: g.number(9) != 0 ? true : nil))
            }
            var tokens: [CatalogExport.Credentials.Token] = []
            let t = try db.instruction("SELECT id, name, device, permissions, hash, created, last_used, valid_until, profile, away FROM token WHERE waiting = 0 AND own = 0 ORDER BY id")
            while try t.line() {
                tokens.append(.init(id: t.number(0), name: t.text(1), device: t.numberOrNil(2), permissions: t.text(3), hash: t.text(4), created: t.number(5),
                                    last: t.numberOrNil(6), to: t.numberOrNil(7), profile: t.numberOrNil(8), away: t.number(9) != 0 ? true : nil))
            }
            return .init(serverId: serverId, devices: devices, tokens: tokens)
        }
    }

    /// Only into an access store without tokens and devices (new machine), with the old numbers, so that
    /// `device` in progress and offset stays correct. The new server ID applies after the restart.
    /// `profile`: old profile number -> new one (`ImportReport.profileNumbers`); an unknown choice
    /// is dropped (default profile).
    func importCatalog(_ z: CatalogExport.Credentials, probe: Bool = false, profiles: [Int64: Int64] = [:]) throws -> (devices: Int, tokens: Int) {
        try db.withLock {
            let c = try db.instruction("SELECT (SELECT count(*) FROM token) + (SELECT count(*) FROM device)")
            let n = try c.line() ? Int(c.number(0)) : 0
            try c.done()
            guard n == 0 else { throw ImportError.accessNotEmpty(n) }
            if probe { return (z.devices.count, z.tokens.count) }
            try db.transaction {
                let g = try db.instruction("INSERT INTO device (id, name, kind, platform, client, created, capabilities, last_connected, profile, away_allowed) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
                for x in z.devices {
                    g.reset()
                    g.bindTo(1, x.id); g.bindTo(2, x.name); g.bindTo(3, x.kind); g.bindTo(4, x.platform); g.bindTo(5, x.client); g.bindTo(6, x.created)
                    g.bindTo(7, x.capabilities); g.bindTo(8, x.last); g.bindTo(9, x.profile.flatMap { profiles[$0] })
                    g.bindTo(10, x.awayAllowed == true ? 1 : 0)
                    try g.done()
                }
                let known = Set(z.devices.map(\.id))
                let t = try db.instruction("INSERT INTO token (id, name, device, permissions, hash, created, last_used, valid_until, profile, away) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
                for x in z.tokens {
                    t.reset()
                    t.bindTo(1, x.id); t.bindTo(2, x.name); t.bindTo(3, x.device.flatMap { known.contains($0) ? $0 : nil }); t.bindTo(4, x.permissions)
                    t.bindTo(5, x.hash); t.bindTo(6, x.created); t.bindTo(7, x.last); t.bindTo(8, x.to); t.bindTo(9, x.profile.flatMap { profiles[$0] })
                    t.bindTo(10, x.away == true ? 1 : 0)
                    try t.done()
                }
                if let id = z.serverId {
                    let m = try db.instruction("INSERT OR REPLACE INTO meta VALUES ('server_id', ?)")
                    m.bindTo(1, id)
                    try m.done()
                }
            }
            return (z.devices.count, z.tokens.count)
        }
    }
}
