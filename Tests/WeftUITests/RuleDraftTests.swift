import Testing
import WeftCore
import WeftShared

@testable import WeftUI

/// Rule form validation: a CIDR without host bits, a port in range, a non-empty domain, a link for "only via".
@Suite @MainActor struct RuleDraftTests {
  @Test func goodAddressAndPort() throws {
    let d = RuleDraft()
    d.address = " 10.0.0.0/8 "
    d.port = "443"
    d.strict = true
    let cidr = try #require(CIDR("10.0.0.0/8"))
    #expect(
      d.rule(id: 3) == .success(Rule(id: 3, match: .address(cidr, port: 443), action: .distribute, strict: true)))
    d.port = ""
    #expect(d.rule(id: 4) == .success(Rule(id: 4, match: .address(cidr, port: nil), action: .distribute, strict: true)))
  }

  @Test func badAddressIsRejected() {
    let d = RuleDraft()
    d.address = "10.0.0"
    #expect(d.rule(id: 1) == .failure(.invalidAddress))
    d.address = "10.0.0.0/33"
    #expect(d.rule(id: 1) == .failure(.invalidAddress))
  }

  @Test func hostBitsAreRejected() {
    let d = RuleDraft()
    d.address = "10.0.0.1/8"
    #expect(d.rule(id: 1) == .failure(.invalidAddress))
  }

  @Test func portOutOfRangeIsRejected() {
    let d = RuleDraft()
    d.address = "10.0.0.0/8"
    d.port = "70000"
    #expect(d.rule(id: 1) == .failure(.invalidPort))
    d.port = "-1"
    #expect(d.rule(id: 1) == .failure(.invalidPort))
    d.port = "https"
    #expect(d.rule(id: 1) == .failure(.invalidPort))
  }

  @Test func emptyDomainIsRejectedAndDomainIsNormalised() {
    let d = RuleDraft()
    d.match = .domain
    d.domain = "  "
    #expect(d.rule(id: 1) == .failure(.emptyDomain))
    d.domain = " Example.COM "
    #expect(d.rule(id: 1) == .success(Rule(id: 1, match: .domain(suffix: "example.com"), action: .distribute)))
  }

  @Test func onlyViaNeedsALink() throws {
    let d = RuleDraft()
    d.address = "10.0.0.0/8"
    d.action = .only
    #expect(d.rule(id: 1) == .failure(.missingLink))
    d.linkName = "en1"
    let cidr = try #require(CIDR("10.0.0.0/8"))
    #expect(d.rule(id: 1) == .success(Rule(id: 1, match: .address(cidr, port: nil), action: .only(linkName: "en1"))))
  }

  @Test func clearMatchKeepsTheAction() {
    let d = RuleDraft()
    d.address = "10.0.0.0/8"
    d.action = .downloader
    d.error = .invalidPort
    d.clearMatch()
    #expect(d.address.isEmpty && d.domain.isEmpty && d.port.isEmpty)
    #expect(d.action == .downloader)
    #expect(d.error == nil)
  }
}
