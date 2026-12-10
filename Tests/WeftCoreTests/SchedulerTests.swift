import Testing
import WeftCore
import WeftShared

/// Scheduling on a policy driven by hand (the simulator covers the invariants).
@Suite struct SchedulerTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  let downloader = Rule(id: 1, match: .address(CIDR(.v4(0), prefix: 0), port: nil), action: .downloader)

  /// en0 and en1, both active; a nil capacity leaves the link without a manual capacity.
  func links(fast: Rate? = nil, slow: Rate? = nil, role: LinkRole = .active) -> [LinkState] {
    [
      LinkState(id: en0, kind: .ethernet, manualCapacity: fast),
      LinkState(id: en1, kind: .wifi, role: role, manualCapacity: slow),
    ]
  }

  func world(_ links: [LinkState], routes: [Route] = physicalRoutes(), rules: [Rule] = [], now: Int = 0) -> World {
    World(
      links: links, routes: RoutingTable(routes), rules: RuleSet(rules), modes: capturing,
      now: Instant(.seconds(now)))
  }

  func request(_ id: FlowID, to address: UInt32 = 0xCB00_710A) -> FlowRequest {
    FlowRequest(
      id: id, transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(.v4(address), 443))
  }

  func managedLinks(_ decisions: [Decision]) -> [LinkID?] {
    decisions.map { decision in
      guard case .managed(let link, _, _) = decision else { return nil }
      return link
    }
  }

  /// Weights 332 and 41, flow by flow - 4 / 0, one on the slow link, 13 / 1, 14 / 2.
  @Test func sainteLagueSequenceFlowByFlow() {
    var p = FlowPolicy(tuning: .standard)
    let w = world(links(fast: .mbps(332, 30), slow: .mbps(41, 10)), rules: [downloader])
    var decisions: [Decision] = []
    for id in FlowID(1)...16 { decisions.append(p.decide(request(id), in: w)) }
    #expect(
      managedLinks(decisions)
        == [en0, en0, en0, en0, en1, en0, en0, en0, en0, en0, en0, en0, en0, en1, en0, en0])
    #expect(decisions.allSatisfy { $0.reason == .ruleDownloader })
    #expect(decisions[0] == .managed(link: en0, retry: en1, reason: .ruleDownloader))
    #expect(decisions[4] == .managed(link: en1, retry: en0, reason: .ruleDownloader))
  }

  /// An overflow link is a candidate only once every active link is loaded.
  @Test func overflowWaitsForActiveLoad() {
    var p = FlowPolicy(tuning: .standard)
    let capacity: Rate? = .mbps(100, 10)
    let w = world(links(fast: capacity, slow: capacity, role: .overflow), rules: [downloader])
    for id in FlowID(1)...8 {
      #expect(
        p.decide(request(id, to: 0xCB00_7100 + UInt32(id)), in: w)
          == .managed(link: en0, retry: en1, reason: .ruleDownloader))
    }
    var busy = links(fast: capacity, slow: capacity, role: .overflow)
    busy[0].rate = .mbps(90, 0)  // 90% of 100
    #expect(
      p.decide(request(9), in: world(busy, rules: [downloader]))
        == .managed(link: en1, retry: en0, reason: .ruleDownloader))
  }

  /// An unverified link without a flow of the group gets one, once per group.
  @Test func explorationPicksUnverifiedLinkOncePerGroup() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    var busy = twoLinks()
    busy[0].rate = .mbps(300, 0)  // 300 / 332 and 40 / 41: loaded
    busy[1].rate = .mbps(40, 0)
    let w = world(busy)
    #expect(p.decide(request(1), in: w) == .managed(link: en0, retry: en1, reason: .explore))
    #expect(p.decide(request(2), in: w) == .managed(link: en1, retry: en0, reason: .explore))
    #expect(p.decide(request(3), in: w) == .managed(link: en0, retry: en1, reason: .proportional))
    // Another key: exploration starts over for it.
    #expect(p.decide(request(4, to: 0x0101_0101), in: w) == .managed(link: en0, retry: en1, reason: .explore))
  }

  /// Seen on a real Mac: eight downloads from one site, two links of unknown capacity, the default-route link
  /// busy with traffic Weft did not place. The busy link must not look loaded, and the big group must still
  /// be split, or the second link is never used nor measured.
  @Test func bigGroupOnUnknownLinksIsSplit() {
    var p = FlowPolicy(tuning: .standard)
    var l = links()
    l[0].rate = .mbps(400, 5)
    let chosen = (1...8).map { p.decide(request(FlowID($0)), in: world(l)) }
    #expect(chosen.first == .managed(link: en0, retry: en1, reason: .fillInOrder))
    let used = Set(managedLinks(chosen).compactMap { $0 })
    #expect(used == [en0, en1])
  }

  /// Seen on a real Mac: Wi-Fi had a measured 48 Mbit/s, the Ethernet link no estimate but had carried
  /// 800 Mbit/s. What a link has shown is a floor for its unknown capacity, so it ranks first.
  @Test func observedRateIsAFloorForUnknownCapacity() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(48, 10), for: en1)
    let second = ByteCounts(rx: 100_000_000, tx: 1_000_000)  // 800 Mbit/s down in one second
    p.observe(
      TrafficSample(now: Instant(.seconds(1)), interval: .seconds(1), links: [en0: second], flows: [:]),
      links: links())
    #expect(p.decide(request(1), in: world(links())) == .managed(link: en0, retry: en1, reason: .fillInOrder))
  }

  /// Unknown capacity is 10% of the fastest known link; 1 Mbit/s when nothing is known.
  @Test func unknownCapacityIsTenPercentOfFastest() {
    var p = FlowPolicy(tuning: .standard)
    let en2 = InterfaceID("en2", index: 6)
    var l = links()  // en1 keeps no capacity: unknown = 10% of en0
    l.append(LinkState(id: en2, kind: .tether, manualCapacity: .mbps(20, 2)))
    p.setCapacity(.mbps(332, 30), for: en0)
    var busy = l
    busy[0].rate = .mbps(300, 0)  // en0 loaded; en1 counts as 33.2, ahead of en2 (20)
    #expect(p.decide(request(1), in: world(busy)) == .managed(link: en1, retry: en0, reason: .fillInOrder))
    // A measured rate on a link of unknown capacity does not make it loaded: the unknown share says nothing
    // about how much more it carries (on a real Mac that sent every flow to the slow link). en1 stays first.
    busy[1].rate = .mbps(30, 0)
    #expect(
      p.decide(request(2, to: 0xCB00_720A), in: world(busy))
        == .managed(link: en1, retry: en0, reason: .fillInOrder))

    var q = FlowPolicy(tuning: .standard)
    var none = links()
    none.reverse()  // en1 listed first; both unknown: 1 Mbit/s each, the default route (en0) wins the tie
    #expect(q.decide(request(1), in: world(none)) == .managed(link: en0, retry: en1, reason: .fillInOrder))
  }

  /// An unknown link that moves a trickle (LAN, mDNS, a few packets) does not take it as its
  /// capacity - 0.1 Mbit/s is one flow's demand, not a group's measurement - so it stays unknown and keeps
  /// its exploration flows instead of reading as 100% loaded.
  @Test func trickleKeepsAnUnknownLinkUnknown() {
    var p = FlowPolicy(tuning: .standard)
    let l = links(fast: .mbps(332, 30), slow: nil)  // en1 without any capacity
    let downloaderRule = Rule(
      id: 1, match: .address(CIDR(.v4(0), prefix: 0), port: nil), action: .downloader)
    let w = world(l, rules: [downloaderRule])
    var onSlow: [FlowID] = []
    for id in FlowID(1)...16 {
      if case .managed(en1, _, _) = p.decide(request(id), in: w) { onSlow.append(id) }
    }
    #expect(onSlow.count == 1)  // exploration: one flow of the group
    let trickle = ByteCounts(rx: 12_500, tx: 0)  // 0.1 Mbit/s
    var busy = l
    busy[1].rate = .mbps(0.1, 0)
    p.observe(
      TrafficSample(
        now: Instant(.seconds(1)), interval: .seconds(1), links: [en1: trickle],
        flows: [onSlow[0]: trickle]),
      links: busy)
    #expect(p.capacity(of: en1) == nil)
    // The next group still sends one flow to en1; had the trickle become a 100 kbit/s capacity, the link
    // would read as loaded and verified, and all 16 would go to en0.
    let next = world(busy, rules: [downloaderRule], now: 1)
    let second = (FlowID(17)...32).map { managedLinks([p.decide(request($0, to: 0x0D0E_0F10), in: next)])[0] }
    #expect(second.filter { $0 == en1 }.count == 1)
  }

  /// A link is loaded when either direction is - a saturated uplink counts although nobody
  /// downloads over it; a direction without a capacity is ignored. The fill order still follows download
  /// capacity.
  @Test func saturatedUplinkMakesTheLinkLoaded() {
    var p = FlowPolicy(tuning: .standard)
    var l = links(fast: .mbps(100, 5), slow: .mbps(50, 50))
    l[0].rate = .mbps(0, 5)  // uplink at 100%
    #expect(p.decide(request(1), in: world(l)) == .managed(link: en1, retry: en0, reason: .fillInOrder))
    l[0].rate = .mbps(0, 3)  // 60%: not loaded, and en0 leads by download capacity
    #expect(
      p.decide(request(2, to: 0x0101_0101), in: world(l))
        == .managed(link: en0, retry: en1, reason: .fillInOrder))
    var noUpload = links(fast: .mbps(100, 0), slow: .mbps(50, 50))
    noUpload[0].rate = .mbps(0, 5)  // no upload capacity known: the direction is ignored
    #expect(
      p.decide(request(3, to: 0x0202_0202), in: world(noUpload))
        == .managed(link: en0, retry: en1, reason: .fillInOrder))
  }

  /// Ties go to the ordinary default route, then to the name.
  @Test func fillOrderTiesPreferDefaultRouteThenName() {
    var p = FlowPolicy(tuning: .standard)
    let routes = [
      Route(destination: cidr("0.0.0.0/0"), gateway: v4("192.168.1.1"), interface: en1),
      Route(destination: cidr("0.0.0.0/0"), gateway: v4("172.20.10.1"), interface: en0, isScoped: true),
    ]
    let capacity: Rate? = .mbps(50, 5)
    #expect(
      p.decide(request(1), in: world(links(fast: capacity, slow: capacity), routes: routes))
        == .managed(link: en1, retry: en0, reason: .fillInOrder))

    // IPv6: the default route is on en0, which has no IPv6, so the name decides between en1 and en2.
    let en2 = InterfaceID("en2", index: 6)
    let v6 = [
      LinkState(id: en2, kind: .wifi, hasIPv6: true, manualCapacity: capacity),
      LinkState(id: en1, kind: .wifi, hasIPv6: true, manualCapacity: capacity),
      twoLinks()[0],
    ]
    let request6 = FlowRequest(
      id: 2, transport: .tcp, source: Endpoint(.v6(1), 1), destination: Endpoint(IPAddress("2001:db8::1")!, 443))
    #expect(
      p.decide(request6, in: world(v6, routes: physicalRoutes(v6: true)))
        == .managed(link: en1, retry: en2, reason: .fillInOrder))
  }

  /// A decision stays under 1 ms with 2 000 live flows, anticipated load included.
  @Test func decisionUnderOneMillisecondWithTwoThousandFlows() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    let w = world(twoLinks())
    for id in FlowID(1)...2000 { _ = p.decide(request(id, to: 0x0100_0000 + UInt32(id) << 8), in: w) }
    // One sample with bytes on en0 gives every later flow an anticipated rate to scan for.
    p.observe(
      TrafficSample(
        now: Instant(.seconds(1)), interval: .seconds(1), links: [en0: ByteCounts(rx: 250_000_000, tx: 0)],
        flows: [:]),
      links: twoLinks())
    let later = world(twoLinks(), now: 1)
    for id in FlowID(2001)...4000 { _ = p.decide(request(id, to: 0x0200_0000 + UInt32(id) << 8), in: later) }
    let clock = ContinuousClock()
    let start = clock.now
    for id in FlowID(4001)...4200 { _ = p.decide(request(id, to: 0x0300_0000 + UInt32(id) << 8), in: later) }
    #expect(clock.now - start < .milliseconds(200))
  }
}
