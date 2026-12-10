import Testing

@testable import WeftCore

/// The reasons for "why no gain?", each one on and off, in the order of the wizard.
@Suite struct GainBlockerTests {
  private let en2 = InterfaceID("en2", index: 6)
  private static let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  /// Ethernet, 100/20 Mbit/s, carrying 10 Mbit/s: busy and far from loaded.
  private let fast = LinkState(
    id: en0, kind: .ethernet, hasIPv6: true, rate: .mbps(10, 1), manualCapacity: .mbps(100, 20))
  /// Wi-Fi, 20/5 Mbit/s (a fifth of the first link), idle.
  private let slow = LinkState(id: en1, kind: .wifi, hasIPv6: true, manualCapacity: .mbps(20, 5))
  private var several: FlowSummary { FlowSummary(activeFlows: 4, activeKeys: 3, largestKeyShare: 0.5, ipv6Flows: 2) }
  private var oneSite: FlowSummary { FlowSummary(activeFlows: 3, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 0) }
  private var oneFlow: FlowSummary { FlowSummary(activeFlows: 1, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 0) }
  private var none: FlowSummary { FlowSummary(activeFlows: 0, activeKeys: 0, largestKeyShare: 0, ipv6Flows: 0) }

  private func blockers(
    _ links: [LinkState], capacities: [LinkID: Rate] = [:], modes: FamilyModes = Self.capturing,
    flows: FlowSummary, tuning: Tuning = .standard
  ) -> [GainBlocker] {
    Diagnosis.gainBlockers(links: links, capacities: capacities, modes: modes, flows: flows, tuning: tuning)
  }

  @Test func nothingBlocksTwoGoodLinks() {
    #expect(blockers([fast, slow], flows: several).isEmpty)
    #expect(blockers([fast, slow], flows: none).isEmpty)
  }

  @Test func sameRouter() {
    let twin = LinkState(id: en1, kind: .wifi, duplicateOf: en0, manualCapacity: .mbps(100, 20))
    #expect(blockers([fast, twin], flows: several) == [.sameRouter])
    // A duplicate counts even when it is switched off.
    let off = LinkState(id: en1, role: .off, duplicateOf: en0)
    #expect(blockers([fast, off], flows: several) == [.sameRouter])
    #expect(blockers([fast, LinkState(id: en1, role: .off)], flows: several).isEmpty)
  }

  @Test func vpn() {
    let v4 = FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .capturing)
    let v6 = FamilyModes(v4: .capturing, v6: .passThrough(.routeCoversCapture))
    #expect(blockers([fast, slow], modes: v4, flows: several) == [.vpn])
    #expect(blockers([fast, slow], modes: v6, flows: several) == [.vpn])
    let waiting = FamilyModes(v4: .waiting(.oneLink), v6: .capturing)
    #expect(blockers([fast, slow], modes: waiting, flows: several).isEmpty)
  }

  @Test func singleConnection() {
    #expect(blockers([fast, slow], flows: oneFlow) == [.singleConnection])
    #expect(blockers([fast, slow], flows: none).isEmpty)
  }

  /// "Carries" is more than 1% of the download capacity, or 100 kbit/s when it is unknown.
  @Test func affinityHoldsAll() {
    #expect(blockers([fast, slow], flows: oneSite) == [.affinityHoldsAll])
    // Both links below the bar: the small flows still all belong to one site.
    let idleFast = LinkState(id: en0, kind: .ethernet, hasIPv6: true, manualCapacity: .mbps(100, 20))
    #expect(blockers([idleFast, slow], flows: oneSite) == [.affinityHoldsAll])
    // The second link carries: 0.3 Mbit/s of 20, 100 kbit/s unknown, but not exactly 1% (0.2 of 20).
    let busy = LinkState(id: en1, kind: .wifi, hasIPv6: true, rate: .mbps(0.3, 0), manualCapacity: .mbps(20, 5))
    #expect(blockers([fast, busy], flows: oneSite).isEmpty)
    let unknownBusy = LinkState(id: en1, kind: .wifi, hasIPv6: true, rate: Rate(down: 100_000, up: 0))
    #expect(blockers([fast, unknownBusy], flows: oneSite).isEmpty)
    let onePercent = LinkState(id: en1, kind: .wifi, hasIPv6: true, rate: .mbps(0.2, 0), manualCapacity: .mbps(20, 5))
    #expect(blockers([fast, onePercent], flows: oneSite) == [.affinityHoldsAll])
    // Several sites, a single flow, or a single usable link.
    #expect(blockers([fast, slow], flows: several).isEmpty)
    #expect(blockers([fast, slow], flows: oneFlow) == [.singleConnection])
    #expect(blockers([fast, LinkState(id: en1, role: .off)], flows: oneSite).isEmpty)
  }

  @Test func missingIPv6() {
    let noV6 = LinkState(id: en1, kind: .wifi, hasIPv6: false, manualCapacity: .mbps(20, 5))
    #expect(blockers([fast, noV6], flows: several) == [.missingIPv6])
    let v4only = FlowSummary(activeFlows: 4, activeKeys: 3, largestKeyShare: 0.5, ipv6Flows: 0)
    #expect(blockers([fast, noV6], flows: v4only).isEmpty)
    // The link without IPv6 is switched off.
    let off = LinkState(id: en1, role: .off, hasIPv6: false)
    #expect(blockers([fast, off], flows: several).isEmpty)
  }

  @Test func secondLinkTooSlow() {
    let tiny = LinkState(id: en1, kind: .wifi, hasIPv6: true, manualCapacity: .mbps(5, 1))
    #expect(blockers([fast, tiny], flows: several) == [.secondLinkTooSlow])
    // Exactly 10% is not too slow.
    let tenth = LinkState(id: en1, kind: .wifi, hasIPv6: true, manualCapacity: .mbps(10, 1))
    #expect(blockers([fast, tenth], flows: several).isEmpty)
    // The manual value wins over the estimate in `capacities`; the estimate counts when there is no manual one;
    // an unknown capacity is no second link.
    #expect(blockers([fast, slow], capacities: [en1: .mbps(5, 1)], flows: several).isEmpty)
    let estimated = LinkState(id: en1, kind: .wifi, hasIPv6: true)
    #expect(blockers([fast, estimated], capacities: [en1: .mbps(5, 1)], flows: several) == [.secondLinkTooSlow])
    let unknown = LinkState(id: en1, kind: .wifi, hasIPv6: true)
    #expect(blockers([fast, unknown], flows: several).isEmpty)
    // Only links that can aggregate count.
    let reserve = LinkState(id: en1, role: .reserve, hasIPv6: true, manualCapacity: .mbps(5, 1))
    #expect(blockers([fast, reserve], flows: several).isEmpty)
    var strict = Tuning.standard
    strict.tooSlowShare = 0.5
    #expect(blockers([fast, slow], flows: several, tuning: strict) == [.secondLinkTooSlow])
  }

  /// Everything at once: a duplicate, VPN, small flows to one site, a link without IPv6, a slow link.
  @Test func allBlockersInOrder() {
    let duplicate = LinkState(
      id: en0, kind: .ethernet, hasIPv6: true, duplicateOf: en1, rate: .mbps(10, 1), manualCapacity: .mbps(100, 20))
    let noV6 = LinkState(id: en1, kind: .wifi, hasIPv6: false, manualCapacity: .mbps(5, 1))
    let carrier = LinkState(id: en2, kind: .ethernet, hasIPv6: true, rate: .mbps(10, 1), manualCapacity: .mbps(100, 20))
    let vpn = FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .capturing)
    let flows = FlowSummary(activeFlows: 3, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 1)
    #expect(
      blockers([duplicate, noV6, carrier], modes: vpn, flows: flows) == [
        .sameRouter, .vpn, .affinityHoldsAll, .missingIPv6, .secondLinkTooSlow,
      ])
    let single = FlowSummary(activeFlows: 1, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 1)
    #expect(
      blockers([duplicate, noV6, carrier], modes: vpn, flows: single) == [
        .sameRouter, .vpn, .singleConnection, .missingIPv6, .secondLinkTooSlow,
      ])
  }
}
