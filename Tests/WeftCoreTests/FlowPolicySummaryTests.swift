import Testing
import WeftCore
import WeftShared

/// `FlowPolicy.summary()` over the flows live at the last sample.
@Suite struct FlowPolicySummaryTests {
  let none = FlowSummary(activeFlows: 0, activeKeys: 0, largestKeyShare: 0, ipv6Flows: 0)

  func request(_ id: FlowID, _ to: Endpoint, site: String? = nil) -> FlowRequest {
    FlowRequest(
      id: id, transport: .tcp, source: Endpoint(to.address.family == .v4 ? .v4(1) : .v6(1), UInt16(id)),
      destination: to, site: site)
  }

  @Test func countsTheFlowsThatMovedBytesInTheLastSample() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    let v6 = Endpoint(IPAddress("2001:db8::1")!, 443)
    let modes = FamilyModes(v4: .capturing, v6: .passThrough(.vpnOwnsDefault))
    let primary = Rule(id: 1, match: .address(cidr("203.0.113.0/24"), port: 80), action: .primary)
    let w = World(
      links: twoLinks(), routes: RoutingTable(physicalRoutes(v6: true)), rules: RuleSet([primary]), modes: modes,
      now: .zero)
    // Keys: the site; the /24; a /48 (pass-through); the /24 again (pass-through by rule).
    _ = p.decide(request(1, Endpoint(.v4(0xCB00_710A), 443), site: "cdn.example.com"), in: w)
    #expect(p.decide(request(2, Endpoint(.v4(0xCB00_7114), 443)), in: w).reason == .fillInOrder)
    #expect(p.decide(request(3, v6), in: w).reason == .notCapturing)
    #expect(p.decide(request(4, Endpoint(.v4(0xCB00_711E), 80)), in: w).reason == .rulePrimary)
    #expect(p.summary() == none)

    let one = ByteCounts(rx: 1, tx: 0)
    func sample(_ flows: [FlowID: ByteCounts], at second: Int) -> TrafficSample {
      TrafficSample(now: Instant(.seconds(second)), interval: .seconds(1), links: [:], flows: flows)
    }
    p.observe(
      sample(
        [
          1: one, 2: ByteCounts(rx: 0, tx: 1), 3: ByteCounts(rx: 0, tx: 0), 4: ByteCounts(rx: 5, tx: 0),
          99: ByteCounts(rx: 1, tx: 1),
        ],
        at: 1),
      links: twoLinks())
    // Flow 3 moved nothing, 99 is not live; flows 2 and 4 share the /24.
    #expect(p.summary() == FlowSummary(activeFlows: 3, activeKeys: 2, largestKeyShare: 2.0 / 3, ipv6Flows: 0))
    p.observe(sample([3: one], at: 2), links: twoLinks())
    #expect(p.summary() == FlowSummary(activeFlows: 1, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 1))
    p.observe(sample([:], at: 3), links: twoLinks())
    #expect(p.summary() == none)
  }
}
