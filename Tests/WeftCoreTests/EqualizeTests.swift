import Testing
import WeftCore
import WeftShared

/// Bulk flows go where the measured speed per connection is higher.
@Suite struct EqualizeTests {
  let downloader = Rule(id: 1, match: .address(CIDR(.v4(0), prefix: 0), port: nil), action: .downloader)

  func links() -> [LinkState] {
    [
      LinkState(id: en0, kind: .ethernet, manualCapacity: .mbps(332, 30)),
      LinkState(id: en1, kind: .wifi, manualCapacity: .mbps(41, 10)),
    ]
  }

  func world(_ links: [LinkState]? = nil, rules: [Rule] = [], now: Int = 0) -> World {
    World(
      links: links ?? self.links(), routes: RoutingTable(physicalRoutes()), rules: RuleSet(rules),
      modes: FamilyModes(v4: .capturing, v6: .capturing), now: Instant(.seconds(now)))
  }

  func request(_ id: Int, to address: UInt32 = 0xCB00_710A) -> FlowRequest {
    FlowRequest(
      id: UInt64(id), transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(.v4(address), 443))
  }

  /// en0 has most of the capacity but its connections crawl; each of en1's is fast. Without a measurement
  /// the Sainte-Lague quota (332/17 > 41/3) keeps choosing en0; with one, the flow goes to en1 and keeps
  /// the downloader reason.
  @Test func saturatedFastLinkLosesBulkFlowsToTheFasterPerConnection() {
    var p = FlowPolicy(tuning: .standard)
    let w = world(rules: [downloader])
    for id in 1...8 { _ = p.decide(request(id), in: w) }  // 7 on en0, 1 on en1
    #expect(p.decide(request(9), in: w) == .managed(link: en0, retry: en1, reason: .ruleDownloader))
    // 70 Mbit/s over 8 flows on en0, 100 Mbit/s for 1 flow on en1.
    p.observe(
      TrafficSample(
        now: Instant(.seconds(1)), interval: .seconds(1),
        links: [en0: ByteCounts(rx: 8_750_000, tx: 0), en1: ByteCounts(rx: 12_500_000, tx: 0)], flows: [:]),
      links: links())
    #expect(p.decide(request(10), in: w) == .managed(link: en1, retry: en0, reason: .ruleDownloader))
  }

  /// Ordinary flows that became a bulk group: the choice is `.equalize` when the quota picks the link with
  /// the lower speed per connection, plain `.proportional` while the speeds are unknown.
  @Test func ordinaryBulkGroupEqualizesOnceMeasured() throws {
    func prepared(measured: Bool) -> (policy: FlowPolicy, world: World) {
      var p = FlowPolicy(tuning: .standard)
      var busy = links()
      busy[0].rate = .mbps(300, 0)  // en0 loaded: from the 4th flow on the group is bulk
      for id in 1...3 { _ = p.decide(request(id), in: world(links())) }
      for id in 4...16 { _ = p.decide(request(id), in: world(busy)) }  // 14 on en0, 2 on en1
      if measured {
        // 140 Mbit/s over 14 flows on en0 (10 each), 100 Mbit/s over 2 on en1 (50 each).
        p.observe(
          TrafficSample(
            now: Instant(.seconds(1)), interval: .seconds(1),
            links: [en0: ByteCounts(rx: 17_500_000, tx: 0), en1: ByteCounts(rx: 12_500_000, tx: 0)],
            flows: [:]),
          links: links())
      }
      return (p, world(busy, now: 1))
    }
    // Quotas 332/29 = 11.4 against 41/5 = 8.2 say en0; 10 Mbit/s per flow is below half of 50.
    var (unknown, w1) = prepared(measured: false)
    #expect(unknown.decide(request(17), in: w1) == .managed(link: en0, retry: en1, reason: .proportional))
    var (known, w2) = prepared(measured: true)
    #expect(known.decide(request(17), in: w2) == .managed(link: en1, retry: en0, reason: .equalize))
    // The equalized flow is on en1 now: the next quota reflects it (41/7 = 5.9), and so on down.
    #expect(known.decide(request(18), in: w2).reason == .equalize)
  }
}
