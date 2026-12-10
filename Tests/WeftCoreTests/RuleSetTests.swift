import Testing
import WeftCore
import WeftShared

/// The first rule whose match holds.
@Suite struct RuleSetTests {
  let dest = Endpoint(.v4(0xC0A8_0102), 8443)  // 192.168.1.2:8443

  @Test func addressWithAndWithoutPort() {
    let anyPort = Rule(id: 1, match: .address(cidr("192.168.1.0/24"), port: nil), action: .primary)
    #expect(RuleSet([anyPort]).match(destination: dest, site: nil) == anyPort)
    let port = Rule(id: 2, match: .address(cidr("192.168.0.0/16"), port: 8443), action: .primary)
    #expect(RuleSet([port]).match(destination: dest, site: "example.com") == port)
    let otherPort = Rule(id: 3, match: .address(cidr("192.168.0.0/16"), port: 443), action: .primary)
    #expect(RuleSet([otherPort]).match(destination: dest, site: nil) == nil)
    let otherNet = Rule(id: 4, match: .address(cidr("10.0.0.0/8"), port: nil), action: .primary)
    #expect(RuleSet([otherNet]).match(destination: dest, site: nil) == nil)
  }

  @Test func domainSuffixIsCaseInsensitiveAndDotBounded() {
    let rule = Rule(id: 1, match: .domain(suffix: "Example.com"), action: .primary)
    let rules = RuleSet([rule])
    #expect(rules.match(destination: dest, site: "example.com") == rule)
    #expect(rules.match(destination: dest, site: "CDN.Example.COM") == rule)
    #expect(rules.match(destination: dest, site: "notexample.com") == nil)
    #expect(rules.match(destination: dest, site: "example.com.evil.net") == nil)
    #expect(rules.match(destination: dest, site: nil) == nil)
  }

  @Test func firstMatchWins() {
    let wide = Rule(id: 1, match: .address(cidr("192.168.0.0/16"), port: nil), action: .primary)
    let narrow = Rule(id: 2, match: .address(cidr("192.168.1.0/24"), port: nil), action: .downloader)
    #expect(RuleSet([wide, narrow]).match(destination: dest, site: nil) == wide)
    #expect(RuleSet([]).match(destination: dest, site: "example.com") == nil)
  }
}
