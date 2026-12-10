import Testing
import WeftCore
import WeftShared

@testable import WeftUI

/// Diagnostics texts: every reason code and every gain blocker has its own non-empty line.
struct DiagnosisTextTests {
  @Test func everyReasonHasDistinctText() {
    let lines = Reason.allCases.map { text($0) }
    #expect(lines.allSatisfy { !$0.isEmpty })
    #expect(Set(lines).count == lines.count)
  }

  @Test func everyGainBlockerHasDistinctText() {
    let blockers: [GainBlocker] = [
      .sameRouter, .vpn, .singleConnection, .affinityHoldsAll, .missingIPv6, .secondLinkTooSlow,
    ]
    let lines = blockers.map { text($0) }
    #expect(lines.allSatisfy { !$0.isEmpty })
    #expect(Set(lines).count == lines.count)
  }

  @Test func ruleLineCarriesMatchActionAndStrict() throws {
    let cidr = try #require(CIDR("10.0.0.0/8"))
    let rule = Rule(id: 1, match: .address(cidr, port: 443), action: .only(linkName: "en1"), strict: true)
    let line = text(rule)
    #expect(line == "\(text(rule.match)) \u{2192} \(text(rule.action)), \(localized("rule.strict"))")
    #expect(line.contains("10.0.0.0/8") && line.contains("443") && line.contains("en1"))
  }

  @Test func decisionLineNamesTheLinkOrTheRefusal() {
    let link = InterfaceID("en0", index: 1)
    #expect(text(Decision.managed(link: link, retry: nil, reason: .affinity)).contains("en0"))
    #expect(text(Decision.passThrough(interface: link, reason: .naturalRouteNotDefault)).contains("en0"))
    #expect(text(Decision.reject(.flowLimit, reason: .flowLimit)).contains(text(Rejection.flowLimit)))
  }
}

/// The filter keeps records whose address or site contains the text, and the chosen reason only.
@Suite @MainActor struct LogFilterTests {
  private func record(site: String?, reason: Reason) throws -> DecisionRecord {
    let address = try #require(IPAddress("93.184.216.34"))
    let flow = FlowRequest(
      id: 1, transport: .tcp, source: Endpoint(.v4(1), 1), destination: Endpoint(address, 443), site: site)
    return DecisionRecord(
      at: .zero, flow: flow, site: site, decision: .passThrough(interface: InterfaceID("en0", index: 1), reason: reason)
    )
  }

  @Test func emptyFilterKeepsEverything() throws {
    let f = LogFilter()
    f.text = "  "
    #expect(f.matches(try record(site: "example.com", reason: .affinity)))
    #expect(f.matches(try record(site: nil, reason: .insufficientData)))
  }

  @Test func filtersByAddressOrSiteSubstring() throws {
    let f = LogFilter()
    f.text = "216.34"
    #expect(f.matches(try record(site: nil, reason: .affinity)))
    f.text = "EXAMPLE"
    #expect(f.matches(try record(site: "example.com", reason: .affinity)))
    #expect(!f.matches(try record(site: "other.net", reason: .affinity)))
  }

  @Test func filtersByReason() throws {
    let f = LogFilter()
    f.reason = .affinity
    #expect(f.matches(try record(site: nil, reason: .affinity)))
    #expect(!f.matches(try record(site: nil, reason: .naturalRouteNotDefault)))
  }
}
