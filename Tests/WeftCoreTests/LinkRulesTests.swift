import Testing
import WeftShared

@testable import WeftCore

/// Link rules.
@Suite struct LinkRulesTests {
  private let subnet = cidr("192.168.1.0/24")
  private let gateway = v4("192.168.1.1")
  private let mac = "aa:aa:aa:aa:aa:01"

  private func link(_ name: String, _ kind: LinkKind) -> LinkFacts {
    LinkFacts(
      id: InterfaceID(name, index: 1), kind: kind, hardwarePort: name, subnet4: subnet, gateway4: gateway,
      gatewayMAC: mac)
  }

  @Test func defaultRoleByKindAndFlags() {
    #expect(defaultRole(for: link("en0", .ethernet)) == .active)
    #expect(defaultRole(for: link("en1", .wifi)) == .active)
    #expect(defaultRole(for: link("en7", .other)) == .active)
    var expensive = link("en1", .wifi)
    expensive.isExpensive = true
    #expect(defaultRole(for: expensive) == .overflow)
    #expect(defaultRole(for: link("en5", .tether)) == .overflow)
    var constrained = link("en0", .ethernet)
    constrained.isConstrained = true
    #expect(defaultRole(for: constrained) == .reserve)
    var both = link("en5", .tether)
    both.isExpensive = true
    both.isConstrained = true
    #expect(defaultRole(for: both) == .reserve)  // Low Data Mode wins
  }

  @Test func equalFactsMakeTheLaterLinkADuplicate() {
    let en0 = link("en0", .ethernet)
    let en1 = link("en1", .wifi)
    #expect(findDuplicates([en0, en1], allowed: []) == ["en1": "en0"])
    #expect(findDuplicates([en0], allowed: []).isEmpty)
    #expect(findDuplicates([], allowed: []).isEmpty)
  }

  @Test func ethernetWinsOverWifiWhateverTheOrder() {
    let en0 = link("en0", .ethernet)
    let en1 = link("en1", .wifi)
    #expect(findDuplicates([en1, en0], allowed: []) == ["en1": "en0"])
    #expect(findDuplicates([en0, en1], allowed: []) == ["en1": "en0"])
  }

  @Test func kindFirstThenName() {
    let wifi = link("en1", .wifi)
    let tether = link("en5", .tether)
    let other = link("en7", .other)
    #expect(findDuplicates([other, tether, wifi], allowed: []) == ["en5": "en1", "en7": "en1"])
    let en2 = link("en2", .wifi)
    let en0 = link("en0", .wifi)
    #expect(findDuplicates([en2, en0], allowed: []) == ["en2": "en0"])
  }

  @Test func allowedLinkIsNotADuplicate() {
    let en0 = link("en0", .ethernet)
    let en1 = link("en1", .wifi)
    #expect(findDuplicates([en0, en1], allowed: ["en1"]).isEmpty)
    // Allowing the link that is kept anyway changes nothing.
    #expect(findDuplicates([en0, en1], allowed: ["en0"]) == ["en1": "en0"])
  }

  @Test func missingFactsAreNeverDuplicates() {
    let en0 = link("en0", .ethernet)
    var noMAC = link("en1", .wifi)
    noMAC.gatewayMAC = nil
    var noGateway = link("en1", .wifi)
    noGateway.gateway4 = nil
    var noSubnet = link("en1", .wifi)
    noSubnet.subnet4 = nil
    for partial in [noMAC, noGateway, noSubnet] {
      #expect(findDuplicates([en0, partial], allowed: []).isEmpty)
      #expect(findDuplicates([partial, en0], allowed: []).isEmpty)
    }
  }

  @Test func differentRoutersStayIndependent() {
    let en0 = link("en0", .ethernet)
    var otherSubnet = link("en1", .wifi)
    otherSubnet.subnet4 = cidr("10.0.0.0/24")
    var otherGateway = link("en2", .wifi)
    otherGateway.gateway4 = v4("192.168.1.2")
    var otherMAC = link("en3", .wifi)
    otherMAC.gatewayMAC = "bb:bb:bb:bb:bb:01"
    #expect(findDuplicates([en0, otherSubnet, otherGateway, otherMAC], allowed: []).isEmpty)
    var twin = otherMAC
    twin.id = InterfaceID("en4", index: 1)
    #expect(findDuplicates([en0, otherMAC, twin], allowed: []) == ["en4": "en3"])
  }
}
