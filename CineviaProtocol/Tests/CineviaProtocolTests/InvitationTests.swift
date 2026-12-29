import Testing
@testable import CineviaProtocol

@Suite("Invitation") struct InvitationTests {
    @Test func codeRoundTrip() throws {
        for (i, port) in InvitationCode.ports.enumerated() {
            let c = try #require(InvitationCode(address: [203, 0, 113, UInt8(i)], secret: [0, 255, 1, 128, UInt8(i)], port: port))
            #expect(c.text.count == 19 && InvitationCode(c.text) == c)
            #expect(InvitationCode(c.text.lowercased().replacing("-", with: " ").replacing("0", with: "o").replacing("1", with: "l")) == c)
            #expect(c.host == "203.0.113.\(i)")
        }
        #expect(InvitationCode(address: [1, 2, 3, 4], secret: [1, 2, 3, 4, 5], port: 1234) == nil)
        #expect(InvitationCode("") == nil && InvitationCode("U000-0000-0000-0000") == nil && InvitationCode("0000-0000-0000-00000") == nil)
    }

    /// 20 characters: 60 bits of secret, the rest of the last byte never counts.
    @Test func longCodeRoundTrip() throws {
        let c = try #require(InvitationCode(address: [203, 0, 113, 7], secret: [0, 255, 1, 128, 7, 9, 11, 0xAF], port: 48444))
        #expect(c.isLong && c.secret.last == 0xA0 && c.text.count == 24 && InvitationCode(c.text) == c)
        #expect(InvitationCode(String(c.text.dropLast(5))) == nil)
        #expect(InvitationCode(address: [1, 2, 3, 4], secret: [1, 2, 3, 4, 5, 6], port: 443) == nil)
        let l = InvitationLink(addresses: ["a.example:48444"], keyFingerprint: "k", id: "inv-1", secret: String(repeating: "a", count: 43), name: "N", code: c.text)
        #expect(InvitationLink(url: l.url()) == l && l.url().hasSuffix("&c=" + c.text.replacing("-", with: "")))
        // A code that does not fit is left out; the link itself still works
        for bad in ["XXXX", "0000-0000-0000-0000", ""] {
            let read = InvitationLink(url: l.url().replacing("&c=" + c.text.replacing("-", with: ""), with: "&c=" + bad))
            #expect(read != nil && read?.code == nil)
        }
    }

    /// Every single wrong character and every two swapped neighbours are noticed before anything is sent.
    @Test func typosAreNoticed() throws {
        let c = try #require(InvitationCode(address: [198, 51, 100, 23], secret: [17, 34, 251, 68, 85], port: 443))
        let z = Array(c.text.filter { $0 != "-" })
        for i in z.indices {
            for x in InvitationCode.alphabet where x != z[i] {
                var y = z; y[i] = x
                #expect(InvitationCode(String(y)) == nil)
            }
            if i + 1 < z.count, z[i] != z[i + 1] {
                var y = z; y.swapAt(i, i + 1)
                #expect(InvitationCode(String(y)) == nil)
            }
        }
    }

    @Test func linkRoundTrip() throws {
        let l = InvitationLink(addresses: ["home.example.net:48443", "[2001:db8::1]:48443"], keyFingerprint: "7ERbAYFCrst4BrZBx/zn0vTQBdaKg2WYep/dCaAL/Do=",
                               id: "inv-3", secret: String(repeating: "a", count: 43), name: "J\u{F6}rg & Co #1 100%")
        #expect(InvitationLink(url: l.url()) == l)
        let web = l.url(page: "https://example.net/connect")
        #expect(InvitationLink(url: web) == l && web.hasPrefix("https://example.net/connect#v=1&a="))
        #expect(web.split(separator: "#").count == 2)
        for bad in ["", "cinevia://connect", "cinevia://connect#v=2&a=x&k=y&i=z&s=" + l.secret, web + "&s=" + l.secret, web.replacing("s=aa", with: "s=a"), web + "&x=%ZZ"] {
            #expect(InvitationLink(url: bad) == nil, "\(bad)")
        }
    }
}
