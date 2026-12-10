import Testing

@testable import WeftCore

/// One reason per link, first match wins.
@Suite struct DiagnosisTests {
  private let en2 = InterfaceID("en2", index: 6)
  private let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  /// Ethernet, 100/20 Mbit/s, carrying 10 Mbit/s: busy and far from loaded.
  private let fast = LinkState(id: en0, kind: .ethernet, rate: .mbps(10, 1), manualCapacity: .mbps(100, 20))
  private let idle = LinkState(id: en1, kind: .wifi, manualCapacity: .mbps(10, 1))

  private func reasons(
    _ links: [LinkState], capacities: [LinkID: Rate] = [:], modes: FamilyModes,
    quota: Set<LinkID> = [], tuning: Tuning = .standard
  ) -> [LinkID: LinkReason] {
    Diagnosis.linkReasons(links: links, capacities: capacities, modes: modes, quotaExhausted: quota, tuning: tuning)
  }

  @Test func quotaWinsOverEverythingThenRole() {
    let off = LinkState(id: en1, role: .off, health: .noInternet, duplicateOf: en0)
    #expect(reasons([off], modes: capturing) == [en1: .off])
    #expect(reasons([off], modes: capturing, quota: [en1]) == [en1: .quotaExhausted])
    #expect(reasons([LinkState(id: en1, role: .reserve)], modes: capturing) == [en1: .reserve])
    #expect(reasons([LinkState(id: en1, role: .off)], modes: capturing, quota: [en1]) == [en1: .quotaExhausted])
    #expect(reasons([], modes: capturing).isEmpty)
  }

  @Test func duplicateNamesTheKeptInterface() {
    let twin = LinkState(id: en1, kind: .wifi, duplicateOf: en0, rate: .mbps(50, 5))
    #expect(reasons([fast, twin], modes: capturing)[en1] == .sameRouter(as: "en0"))
  }

  @Test func healthReasons() {
    let cases: [(LinkHealth, LinkReason)] = [
      (.checking, .checking), (.noInternet, .noInternet), (.captivePortal, .captivePortal), (.noRoute, .noRoute),
    ]
    for (health, expected) in cases {
      // Traffic does not matter before Weft captures.
      let link = LinkState(id: en1, health: health, rate: .mbps(50, 5))
      #expect(reasons([link], modes: capturing)[en1] == expected)
    }
  }

  @Test func modeReasonsLookAtTheMainFamily() {
    let both = LinkState(id: en1, hasIPv6: true)
    #expect(reasons([both], modes: FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .capturing))[en1] == .pausedVPN)
    #expect(
      reasons([both], modes: FamilyModes(v4: .passThrough(.routeCoversCapture), v6: .waiting(.oneLink)))[en1]
        == .pausedVPN)
    #expect(reasons([both], modes: FamilyModes(v4: .waiting(.oneLink), v6: .capturing))[en1] == .notAggregating)
    let v6only = LinkState(id: en1, hasIPv4: false, hasIPv6: true)
    #expect(
      reasons([v6only], modes: FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily)))[en1]
        == .notAggregating)
  }

  @Test func busyLinkWorks() {
    // Exactly 1% of 100 + 20 Mbit/s.
    let busy = LinkState(id: en1, rate: .mbps(1.2, 0), manualCapacity: .mbps(100, 20))
    #expect(reasons([fast, busy], modes: capturing)[en1] == .working)
    // Exactly 100 kbit/s with an unknown capacity.
    let unknownBusy = LinkState(id: en1, rate: Rate(down: 100_000, up: 0))
    #expect(reasons([fast, unknownBusy], modes: capturing)[en1] == .working)
    // The estimate in `capacities` wins over the manual value: 1% of 10 Mbit/s is 0.1, of 65 is 0.65.
    let estimated = LinkState(id: en1, rate: .mbps(0.5, 0), manualCapacity: .mbps(60, 5))
    #expect(reasons([fast, estimated], capacities: [en1: .mbps(10, 0)], modes: capturing)[en1] == .working)
    #expect(reasons([fast, estimated], modes: capturing)[en1] == .idleFastNotSaturated)
  }

  @Test func idleLinkBlamesTheUnsaturatedFastLink() {
    #expect(reasons([fast, idle], modes: capturing)[en1] == .idleFastNotSaturated)
    // 79.9% is still below the threshold.
    let almostLoaded = LinkState(id: en0, kind: .ethernet, rate: .mbps(79.9, 0), manualCapacity: .mbps(100, 20))
    #expect(reasons([almostLoaded, idle], modes: capturing)[en1] == .idleFastNotSaturated)
    // The other link's estimate comes from `capacities` too.
    let estimatedFast = LinkState(id: en2, kind: .ethernet)
    #expect(
      reasons([estimatedFast, idle], capacities: [en2: .mbps(50, 5)], modes: capturing)[en1] == .idleFastNotSaturated)
  }

  @Test func idleLinkWorksWhenNoFastLinkHasRoom() {
    // Exactly 80%: loaded.
    let loadedFast = LinkState(id: en0, kind: .ethernet, rate: .mbps(80, 0), manualCapacity: .mbps(100, 20))
    #expect(reasons([loadedFast, idle], modes: capturing)[en1] == .working)
    var strict = Tuning.standard
    strict.loadThreshold = 0.05
    #expect(reasons([fast, idle], modes: capturing, tuning: strict)[en1] == .working)
    // The other link is slower, of unknown capacity, or not usable.
    let small = LinkState(id: en0, manualCapacity: .mbps(5, 1))
    #expect(reasons([small, idle], modes: capturing)[en1] == .working)
    let unknown = LinkState(id: en0)
    #expect(reasons([unknown, idle], modes: capturing)[en1] == .working)
    let reserve = LinkState(id: en0, role: .reserve, manualCapacity: .mbps(500, 50))
    #expect(reasons([reserve, idle], modes: capturing)[en1] == .working)
    let duplicate = LinkState(id: en0, duplicateOf: en2, manualCapacity: .mbps(500, 50))
    #expect(reasons([duplicate, idle], modes: capturing)[en1] == .working)
    let broken = LinkState(id: en0, health: .noInternet, manualCapacity: .mbps(500, 50))
    #expect(reasons([broken, idle], modes: capturing)[en1] == .working)
    // Own capacity unknown: nothing to compare with. A single link: nobody to wait for.
    #expect(reasons([fast, LinkState(id: en1)], modes: capturing)[en1] == .working)
    #expect(reasons([idle], modes: capturing)[en1] == .working)
  }
}
