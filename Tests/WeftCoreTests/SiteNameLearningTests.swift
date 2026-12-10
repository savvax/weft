import Testing
import WeftShared

@testable import WeftCore

/// What `FlowPolicy` remembers about addresses.
@Suite struct SiteNameLearningTests {
  /// The full host name, lowercased: a domain rule for a subdomain must match it; the
  /// registrable domain is cut where grouping needs it (`DestinationKey`).
  @Test func storesTheFullHostNameLowercased() {
    var policy = FlowPolicy(tuning: .standard)
    policy.learnSite("a.b.example.co.uk", for: .v4(1))
    policy.learnSite("WWW.GitHub.COM", for: .v4(2))
    #expect(policy.site(for: .v4(1)) == "a.b.example.co.uk")
    #expect(policy.site(for: .v4(2)) == "www.github.com")
    #expect(policy.site(for: .v4(3)) == nil)
  }

  /// At most 10 000 addresses; the oldest leaves first, in insertion order, never in dictionary order.
  @Test func keepsTheMostRecentTenThousandAddresses() {
    var policy = FlowPolicy(tuning: .standard)
    func address(_ i: Int) -> IPAddress { .v4(UInt32(0x0A00_0000) + UInt32(i)) }
    for i in 0..<10_000 { policy.learnSite("first.example", for: address(i)) }
    policy.learnSite("again.example", for: address(5))
    #expect(policy.site(for: address(0)) == "first.example")
    #expect(policy.site(for: address(5)) == "again.example")
    policy.learnSite("new.example", for: address(20_000))
    #expect(policy.site(for: address(0)) == nil)
    #expect(policy.site(for: address(1)) == "first.example")
    #expect(policy.site(for: address(20_000)) == "new.example")
    policy.learnSite("newer.example", for: address(30_000))
    #expect(policy.site(for: address(1)) == nil)
    #expect(policy.site(for: address(2)) == "first.example")
    #expect(policy.site(for: address(30_000)) == "newer.example")
  }
}
