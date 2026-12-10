import Testing
import WeftCore
import WeftShared

/// Live-flow accounting and anticipated load through the policy.
@Suite struct FlowPolicyBookkeepingTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)

  func world(_ links: [LinkState] = twoLinks(), rules: [Rule] = [], now: Int = 0) -> World {
    World(
      links: links, routes: RoutingTable(physicalRoutes()), rules: RuleSet(rules), modes: capturing,
      now: Instant(.seconds(now)))
  }

  func request(_ id: FlowID, to address: UInt32 = 0xCB00_710A, transport: Transport = .tcp) -> FlowRequest {
    FlowRequest(
      id: id, transport: transport, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(.v4(address), 443))
  }

  /// A UDP session asking for a second destination is one live session.
  @Test func udpRedecideDoesNotCountTwice() {
    var tuning = Tuning.standard
    tuning.maxUdpSessions = 1
    var p = FlowPolicy(tuning: tuning)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    #expect(p.decide(request(1, transport: .udp), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(1, to: 0x0101_0101, transport: .udp), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(2, transport: .udp), in: world()) == .reject(.flowLimit, reason: .flowLimit))
    // TCP has its own limit: a fresh key fills in order.
    #expect(p.decide(request(3, to: 0x0202_0202), in: world()).reason == .fillInOrder)
  }

  /// A pass-through flow holds a relay until it closes, so it counts towards the limit too.
  @Test func passThroughFlowsCountTowardsTheLimit() {
    var tuning = Tuning.standard
    tuning.maxTcpFlows = 1
    var p = FlowPolicy(tuning: tuning)
    let primary = Rule(id: 1, match: .address(CIDR(.v4(0), prefix: 0), port: nil), action: .primary)
    #expect(p.decide(request(1), in: world(rules: [primary])) == .passThrough(interface: en0, reason: .rulePrimary))
    #expect(p.decide(request(2), in: world()) == .reject(.flowLimit, reason: .flowLimit))
    p.flowClosed(1, now: .zero)
    #expect(p.decide(request(3), in: world()).reason == .fillInOrder)
  }

  /// A new flow adds the link's average rate per flow until a sample reports its bytes or 3 s pass.
  @Test func anticipatedLoadUntilMeasuredOrExpired() {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    _ = p.decide(request(1), in: world())
    // 100 Mbit/s on en0 for one flow: the next flows expect 100 Mbit/s each.
    let hundred = ByteCounts(rx: 12_500_000, tx: 0)
    p.observe(
      TrafficSample(
        now: Instant(.seconds(1)), interval: .seconds(1), links: [en0: hundred], flows: [1: hundred]),
      links: twoLinks())
    var busy = twoLinks()
    busy[0].rate = .mbps(200, 0)  // 200 / 332 = 0.60; one more anticipated flow makes it 0.90
    let w1 = world(busy, now: 1)
    #expect(p.decide(request(2, to: 0x0101_0101), in: w1) == .managed(link: en0, retry: en1, reason: .fillInOrder))
    #expect(p.decide(request(3, to: 0x0202_0202), in: w1) == .managed(link: en1, retry: en0, reason: .fillInOrder))
    // Flow 2 reported bytes (200 Mbit/s for two flows): its load is the measured one now.
    p.observe(
      TrafficSample(
        now: Instant(.seconds(2)), interval: .seconds(1), links: [en0: ByteCounts(rx: 25_000_000, tx: 0)],
        flows: [2: hundred]),
      links: busy)
    let w2 = world(busy, now: 2)
    #expect(p.decide(request(4, to: 0x0303_0303), in: w2) == .managed(link: en0, retry: en1, reason: .fillInOrder))
    #expect(p.decide(request(5, to: 0x0404_0404), in: w2) == .managed(link: en1, retry: en0, reason: .fillInOrder))
    // Flow 4 was assigned at t = 2: anticipated until t = 5, not any longer.
    #expect(
      p.decide(request(6, to: 0x0505_0505), in: world(busy, now: 4))
        == .managed(link: en1, retry: en0, reason: .fillInOrder))
    #expect(
      p.decide(request(7, to: 0x0606_0606), in: world(busy, now: 5))
        == .managed(link: en0, retry: en1, reason: .fillInOrder))
  }
}
