import Foundation
import PublicHTTPS
import Testing

@testable import DaybreakCore

@Test func brandLogosRequireIncomingAuthenticatedGmail() throws {
    func message(_ auth: String, sent: Bool = false, selector: String? = nil) throws -> Item {
        var headers = [
            ["name": "From", "value": "Team <hello@brand.example>"],
            ["name": "Authentication-Results", "value": auth],
            ["name": "BIMI-Location", "value": "https://tracker.example/logo"],
        ]
        if let selector { headers.append(["name": "BIMI-Selector", "value": selector]) }
        let message: [String: Any] = [
            "id": "in", "labelIds": [sent ? "SENT" : "INBOX"], "payload": ["headers": headers],
        ]
        return try #require(Service.parseThread(JSON(["messages": [message]]), id: "thread"))
    }
    let pass = "mx.google.com; dkim=pass; dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=brand.example"
    var valid = try message(pass)
    #expect(valid.brandDomain(for: valid.posts.first) == "brand.example")
    let explicit = try message(pass, selector: "v=BIMI1; s=default;")
    #expect(explicit.brandDomain(for: explicit.posts.first) == "brand.example")
    var legacy = valid
    legacy.posts[0].mail?.allowsDefaultBrand = nil
    let restored = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(legacy))
    #expect(restored.brandDomain(for: restored.posts.first) == nil)
    valid.destination = .sample
    #expect(valid.brandDomain(for: valid.posts.first) == nil)
    for item in try [
        message(pass, sent: true), message(""), message(pass + ".other"),
        message(pass.replacingOccurrences(of: "dmarc=pass", with: "dmarc=fail")),
        message(pass.replacingOccurrences(of: "mx.google.com", with: "mx.other.com")),
        message(pass, selector: "v=BIMI1; s=other"), message(pass, selector: ""),
    ] {
        #expect(item.brandDomain(for: item.posts.last) == nil)
    }
}

private func dns(_ records: [String]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "Status": 0, "Answer": records.map { ["type": 16, "data": $0] as [String: Any] },
    ])
}

@Test func bimiRejectsAmbiguousRecordsAndUntrustedLocations() throws {
    let record = "v=BIMI1; l=https://example.com/logo.svg; a=https://cert.example/brand.pem"
    let tags = try #require(BrandLogo.parse(dns(["other", record]), version: "BIMI1"))
    #expect(BrandLogo.certificateURL(tags)?.absoluteString == "https://cert.example/brand.pem")
    #expect(try BrandLogo.parse(dns([record, record]), version: "BIMI1") == nil)
    #expect(try BrandLogo.parse(dns([record + "; a=other"]), version: "BIMI1") == nil)
    #expect(BrandLogo.certificateURL(["l": "https://example.com/logo.svg"]) == nil)
    for url in [
        "file:///logo", "http://x.example/a", "https://a@x.example/a", "https://192.168.0.1/a",
        "https://localhost/a", "https://[::1]/a", "https://x.example:8080/a", "https://x.example\\@localhost/a",
    ] {
        #expect(BrandLogo.certificateURL(["a": url]) == nil)
    }
    for ip: UInt32 in [0, 0x7f00_0001, 0xa9fe_a9fe, 0xc0a8_0101, 0x0a00_0001, 0xac10_0001, 0x6440_0001, 0xffff_ffff] {
        #expect(!DaybreakPublicIPv4(ip))
    }
    #expect(DaybreakPublicIPv4(0x0808_0808))
    #expect(!DaybreakPublicIPv4(0xc000_0001))
    #expect(!DaybreakPublicIPv4(0xc000_0201))
    #expect(DaybreakPublicIPv4(0xc000_4e0c))
}

@Test func bimiRequiresEnforcementBeforeFetchingAnyCertificate() async throws {
    for policy in ["p=none", "p=reject; pct=50", "p=quarantine"] {
        let assertion = try dns(["v=BIMI1; l=https://ignored.example/logo.svg; a=https://cert.example/brand.pem"])
        let dmarc = try dns(["v=DMARC1; " + policy])
        let result = await BrandLogo.load("brand.example") { url in
            if url.host == "dns.google" {
                #expect(url.query?.contains("edns_client_subnet=0.0.0.0/0") == true)
                if url.query?.contains("name=default._bimi.brand.example&") == true { return assertion }
                #expect(url.query?.contains("name=_dmarc.brand.example&") == true)
                return dmarc
            }
            #expect(policy == "p=quarantine")
            #expect(url.absoluteString == "https://cert.example/brand.pem")
            return Data("untrusted".utf8)
        }
        #expect(result == nil)
    }
}

@Test func onlyStaticTinyPSImagesReachAppKit() {
    func svg(_ content: String) -> Data {
        Data(
            """
            <svg version="1.2" baseProfile="tiny-ps" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20">
            <title>Brand</title>\(content)</svg>
            """.utf8)
    }
    #expect(BrandSVG.accepts(svg(#"<rect class="cls-1" width="20" height="20" fill="red"/>"#)))
    for payload in [
        "<script/>", "<image href='https://example.com'/>", "<g onload='alert()'/>",
        "<path fill='url(https://example.com)'/>", "<use href='#recursive'/>", "<foreignObject/>",
        "<?xml-stylesheet href='https://example.com'?>", "<g>",
    ] {
        #expect(!BrandSVG.accepts(svg(payload)))
    }
    for der in [Data(), Data([48, 255]), Data([48, 131, 255, 255, 255]), Data([48, 2, 162, 1])] {
        #expect(MarkCertificate.embeddedSVG(der) == nil)
    }
}

private actor BrandFixture {
    let records: [String: Data]
    private(set) var certificates = [String]()
    init(_ records: [String: Data]) { self.records = records }

    func fetch(_ url: URL) -> Data? {
        guard url.host == "dns.google" else {
            certificates.append(url.absoluteString)
            return nil
        }
        let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?
            .value
        return records[name ?? ""]
    }
}

@Test func bimiInheritsOnlyWhenSenderHasNoRecordAndParentEnforcesDMARC() async throws {
    let brand = "v=BIMI1; a=https://cert.example/brand.pem"
    let none = try dns([])
    var records = try [
        "default._bimi.mail.shop.co.uk": none,
        "_dmarc.mail.shop.co.uk": none,
        "_dmarc.shop.co.uk": dns(["v=DMARC1; p=reject"]),
        "_dmarc.co.uk": dns(["v=DMARC1; psd=y; p=reject"]),
        "default._bimi.shop.co.uk": dns([brand]),
    ]
    func requests(_ records: [String: Data]) async -> [String] {
        let fixture = BrandFixture(records)
        _ = await BrandLogo.load("mail.shop.co.uk") { await fixture.fetch($0) }
        return await fixture.certificates
    }
    #expect(await requests(records) == ["https://cert.example/brand.pem"])
    records["_dmarc.shop.co.uk"] = try dns(["v = DMARC1; p=REJECT; sp=Quarantine"])
    #expect(await requests(records) == ["https://cert.example/brand.pem"])
    for policy in ["v = DMARC1; p=none", "v=DMARC1; p=reject; t=Y", "v=DMARC1; p=reject; psd=N"] {
        records["_dmarc.mail.shop.co.uk"] = try dns([policy])
        #expect(await requests(records).isEmpty)
    }
    records["_dmarc.mail.shop.co.uk"] = none
    for response in try [dns(["v=BIMI1; l=; a="]), dns([brand, brand]), Data(#"{"Status":2}"#.utf8)] {
        records["default._bimi.mail.shop.co.uk"] = response
        #expect(await requests(records).isEmpty)
    }
    records["default._bimi.mail.shop.co.uk"] = none
    records["_dmarc.shop.co.uk"] = try dns(["v=DMARC1; p=reject; sp=none"])
    #expect(await requests(records).isEmpty)
    records["_dmarc.mail.shop.co.uk"] = try dns(["v=DMARC1; p=none"])
    records["_dmarc.shop.co.uk"] = try dns(["v=DMARC1; p=reject"])
    #expect(await requests(records).isEmpty)
}

@Test func readsTheSignedSubjectLogoAndRejectsCorruptCompressedData() throws {
    // Synthetic SVG Tiny PS with a red square, gzipped and base64 encoded.
    let encoded =
        "H4sIAAAAAAAAAyXMQQ7CIBBA0atMZm9B3Blg4d7EK1Q7wkSEBial3t5Wk7/4q2fbEmCh2rhkh8fBINzHRrdanpzIoXD+HOaGsDD1S1kdatBg9hDWd8rNYRSZz0r13od+GkoNymit1Sajt8KSyF/H+rLq/7bSQ2Djk8NKE0LnSaLDXYzEIcrvlbc74b/tgqF8ogAAAA=="
    func element(_ tag: UInt8, _ data: Data) -> Data {
        Data([tag, 0x82, UInt8(data.count >> 8), UInt8(data.count & 255)]) + data
    }
    func logo(_ payload: String) -> Data {
        let uri = element(0x16, Data(("data:image/svg+xml;base64," + payload).utf8))
        let details = element(0x16, Data("image/svg+xml".utf8)) + element(0x30, Data()) + element(0x30, uri)
        return [0x30, 0x30, 0x30, 0xa0, 0xa2, 0x30].reduce(details) { element($1, $0) }
    }
    let svg = try #require(MarkCertificate.embeddedSVG(logo(encoded)))
    #expect(String(decoding: svg, as: UTF8.self).contains("<title>Mark</title>"))
    #expect(MarkCertificate.embeddedSVG(logo("AAAA")) == nil)
    #expect(MarkCertificate.logo(pem: logo(encoded), domain: "brand.example") == nil)
}
