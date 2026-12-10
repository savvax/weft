import Testing
import WeftShared

@testable import WeftCore

/// Capacity estimation on `CapacityEstimator` directly, and through `FlowPolicy.observe`.
@Suite struct CapacityEstimatorTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  let link = LinkState(id: en0)

  func sample(_ estimator: inout CapacityEstimator, down: Double, up: Double = 0, active: Int = 0, activeUp: Int = 0) {
    estimator.observe(
      link: link, measured: .mbps(down, up), activeDown: active, activeUp: activeUp, interval: .seconds(1))
  }

  @Test func raisesAtOnce() {
    var e = CapacityEstimator(tuning: .standard)
    e.set(.mbps(100, 20), for: en0)
    #expect(!e.isVerified(en0))
    sample(&e, down: 150, active: 1)
    #expect(e.capacity(of: en0) == .mbps(150, 20))
    #expect(e.isVerified(en0))
  }

  /// A link without an estimate takes one from a bulk group only. A trickle (LAN, mDNS, a few
  /// packets) is not a capacity: the link stays unknown and keeps its exploration flows. The same holds per
  /// direction afterwards - the ACKs of a download are no upload measurement - until the direction has a
  /// value; then any excess raises it at once.
  @Test func unknownLinkTakesCapacityFromABulkGroupOnly() {
    var e = CapacityEstimator(tuning: .standard)
    sample(&e, down: 0)
    #expect(e.capacity(of: en0) == nil)
    sample(&e, down: 0.1, up: 0.02)
    #expect(e.capacity(of: en0) == nil)
    #expect(!e.isVerified(en0))
    sample(&e, down: 50, up: 2, active: 4)
    #expect(e.capacity(of: en0) == .mbps(50, 0))
    #expect(e.isVerified(en0))
    sample(&e, down: 50, up: 30, active: 4)
    #expect(e.capacity(of: en0) == .mbps(50, 0))
    sample(&e, down: 50, up: 30, active: 4, activeUp: 4)
    #expect(e.capacity(of: en0) == .mbps(50, 30))
    sample(&e, down: 50, up: 40)
    #expect(e.capacity(of: en0) == .mbps(50, 40))
  }

  /// What was learned of a lost link's capacity belonged to that network; the next one starts
  /// from the per-network cache (`setCapacity`) or unknown, so a stale estimate never outlives the link.
  @Test func linkLostDropsTheEstimate() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    #expect(p.capacity(of: en1) == .mbps(41, 10))
    p.linkLost(en1, now: .zero)
    #expect(p.capacity(of: en1) == nil)
    #expect(p.capacity(of: en0) == .mbps(332, 30))
  }

  /// Down only after 30 s of consecutive samples, to the highest rate seen in the window.
  @Test func lowersOnlyAfterThirtySecondsToTheHighestRate() {
    var e = CapacityEstimator(tuning: .standard)
    e.set(.mbps(400, 100), for: en0)
    for _ in 1...14 { sample(&e, down: 100, active: 4) }
    sample(&e, down: 120, active: 4)
    for _ in 16...29 { sample(&e, down: 100, active: 4) }
    #expect(e.capacity(of: en0) == .mbps(400, 100))
    sample(&e, down: 100, active: 4)
    #expect(e.capacity(of: en0) == .mbps(120, 100))
    #expect(e.isVerified(en0))
  }

  @Test func windowRestartsWhenAConditionBreaks() {
    var e = CapacityEstimator(tuning: .standard)
    e.set(.mbps(400, 100), for: en0)
    for _ in 1...20 { sample(&e, down: 100, active: 4) }
    sample(&e, down: 100, active: 1)  // no bulk load
    for _ in 1...20 { sample(&e, down: 100, active: 4) }
    sample(&e, down: 350, active: 4)  // 350 >= 0.8 x 400: confirmed, window reset
    #expect(e.capacity(of: en0) == .mbps(400, 100))
    #expect(e.isVerified(en0))
    for _ in 1...29 { sample(&e, down: 100, active: 4) }
    #expect(e.capacity(of: en0) == .mbps(400, 100))
    sample(&e, down: 100, active: 4)
    #expect(e.capacity(of: en0) == .mbps(100, 100))
  }

  /// Fewer flows than a group: a low rate is the flows' demand, not the link's capacity.
  @Test func lowRateWithoutBulkLoadNeverLowers() {
    var e = CapacityEstimator(tuning: .standard)
    e.set(.mbps(400, 100), for: en0)
    for _ in 1...60 { sample(&e, down: 100, active: 3) }
    #expect(e.capacity(of: en0) == .mbps(400, 100))
    #expect(!e.isVerified(en0))
  }

  /// A manual capacity switches estimation off for the link.
  @Test func manualCapacityIsNotEstimated() {
    var e = CapacityEstimator(tuning: .standard)
    let manual = LinkState(id: en0, manualCapacity: .mbps(100, 10))
    e.observe(link: manual, measured: .mbps(150, 0), activeDown: 4, activeUp: 0, interval: .seconds(1))
    #expect(e.capacity(of: en0) == nil)
    e.set(.mbps(400, 100), for: en1)
    let manualEn1 = LinkState(id: en1, manualCapacity: .mbps(100, 10))
    e.observe(link: manualEn1, measured: .mbps(150, 0), activeDown: 4, activeUp: 0, interval: .seconds(1))
    #expect(e.capacity(of: en1) == .mbps(400, 100))
  }

  /// Each direction needs its own bulk load to go down.
  @Test func uploadLowersOnlyUnderUploadLoad() {
    var e = CapacityEstimator(tuning: .standard)
    e.set(.mbps(400, 200), for: en0)
    for _ in 1...35 { sample(&e, down: 100, up: 0, active: 4, activeUp: 0) }
    #expect(e.capacity(of: en0) == .mbps(100, 200))
    for _ in 1...30 { sample(&e, down: 100, up: 50, active: 4, activeUp: 4) }
    #expect(e.capacity(of: en0) == .mbps(100, 50))
  }

  func flow(_ id: FlowID, to address: UInt32) -> FlowRequest {
    FlowRequest(
      id: id, transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(.v4(address), 443))
  }

  /// Through the policy: a group of 4 on one link lowers the estimate after 30 s...
  @Test func groupUnderLoadLowersEstimateThroughPolicy() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(400, 100), for: en0)
    let w = World(
      links: [link], routes: RoutingTable(physicalRoutes()), rules: RuleSet(), modes: capturing, now: .zero)
    for id in FlowID(1)...4 { _ = p.decide(flow(id, to: 0xCB00_710A), in: w) }
    for second in 1...30 {
      let flows = (FlowID(1)...4).reduce(into: [FlowID: ByteCounts]()) { $0[$1] = ByteCounts(rx: 125_000, tx: 0) }
      p.observe(
        TrafficSample(
          now: Instant(.seconds(second)), interval: .seconds(1), links: [en0: ByteCounts(rx: 500_000, tx: 0)],
          flows: flows),
        links: [link])
      if second == 29 { #expect(p.capacity(of: en0) == .mbps(400, 100)) }
    }
    #expect(p.capacity(of: en0) == .mbps(4, 100))
  }

  /// ...but 4 flows to 4 keys do not: their rate is what they want, not what the link gives (invariant 5).
  @Test func demandLimitedFlowsOfManyKeysDoNotLowerEstimate() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(400, 100), for: en0)
    let w = World(
      links: [link], routes: RoutingTable(physicalRoutes()), rules: RuleSet(), modes: capturing, now: .zero)
    for id in FlowID(1)...4 { _ = p.decide(flow(id, to: 0xCB00_7100 + UInt32(id) * 256), in: w) }
    for second in 1...40 {
      let flows = (FlowID(1)...4).reduce(into: [FlowID: ByteCounts]()) { $0[$1] = ByteCounts(rx: 125_000, tx: 0) }
      p.observe(
        TrafficSample(
          now: Instant(.seconds(second)), interval: .seconds(1), links: [en0: ByteCounts(rx: 500_000, tx: 0)],
          flows: flows),
        links: [link])
    }
    #expect(p.capacity(of: en0) == .mbps(400, 100))
  }
}
