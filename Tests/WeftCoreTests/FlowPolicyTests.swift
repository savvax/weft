import Testing
import WeftCore
import WeftShared

@Suite struct FlowPolicyTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  let dest = Endpoint(.v4(0xCB00_710A), 443)  // 203.0.113.10

  func world(
    _ links: [LinkState] = twoLinks(), routes: [Route] = physicalRoutes(), rules: [Rule] = [],
    modes: FamilyModes? = nil, now: Instant = .zero
  ) -> World {
    World(links: links, routes: RoutingTable(routes), rules: RuleSet(rules), modes: modes ?? capturing, now: now)
  }

  func request(_ id: FlowID, _ to: Endpoint? = nil, transport: Transport = .tcp) -> FlowRequest {
    FlowRequest(
      id: id, transport: transport, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: to ?? dest)
  }

  func policy(_ tune: (inout Tuning) -> Void = { _ in }) -> FlowPolicy {
    var t = Tuning.standard
    tune(&t)
    var p = FlowPolicy(tuning: t)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    return p
  }

  @Test func notCapturingIsPassThrough() {
    var p = policy()
    let w = world(modes: FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .capturing))
    #expect(p.decide(request(1), in: w) == .passThrough(interface: en0, reason: .notCapturing))
  }

  @Test func naturalRouteDecidesPassThrough() {
    var p = policy()
    let split = Route(destination: cidr("203.0.113.0/24"), gateway: nil, interface: utun9)
    #expect(
      p.decide(request(1), in: world(routes: physicalRoutes() + [split]))
        == .passThrough(interface: utun9, reason: .naturalRouteNotDefault))
    var vpnDefault = physicalRoutes()
    vpnDefault[0] = Route(destination: cidr("0.0.0.0/0"), gateway: nil, interface: utun9)
    #expect(
      p.decide(request(2), in: world(routes: vpnDefault))
        == .passThrough(interface: utun9, reason: .naturalRouteNotManaged))
    #expect(p.decide(request(3), in: world(routes: [])) == .reject(.noRoute, reason: .noRoute))
  }

  @Test func managedFlowNamesRetryLink() {
    var p = policy()
    #expect(p.decide(request(1), in: world()) == .managed(link: en0, retry: en1, reason: .fillInOrder))
  }

  @Test func flowLimit() {
    var p = policy { $0.maxTcpFlows = 2 }
    _ = p.decide(request(1), in: world())
    _ = p.decide(request(2, Endpoint(.v4(0x0101_0101), 443)), in: world())
    #expect(p.decide(request(3), in: world()) == .reject(.flowLimit, reason: .flowLimit))
    p.flowClosed(1, now: .zero)
    #expect(p.decide(request(4), in: world()) != .reject(.flowLimit, reason: .flowLimit))
  }

  @Test func rules() {
    var p = policy()
    let match = RuleMatch.address(cidr("203.0.113.0/24"), port: 443)
    let pinned = Rule(id: 1, match: match, action: .only(linkName: "en1"))
    #expect(p.decide(request(1), in: world(rules: [pinned])) == .managed(link: en1, retry: nil, reason: .rulePinned))
    var links = twoLinks()
    links[1].health = .noInternet
    var strict = pinned
    strict.strict = true
    #expect(
      p.decide(request(2), in: world(links, rules: [strict]))
        == .reject(.strictRuleUnavailable, reason: .strictRuleUnavailable))
    #expect(p.decide(request(3), in: world(links, rules: [pinned])).reason == .fillInOrder)
    let primary = Rule(id: 2, match: match, action: .primary)
    #expect(p.decide(request(4), in: world(rules: [primary])) == .passThrough(interface: en0, reason: .rulePrimary))
    let otherPort = Rule(id: 3, match: .address(cidr("203.0.113.0/24"), port: 80), action: .primary)
    var fresh = policy()
    #expect(fresh.decide(request(5), in: world(rules: [otherPort])).reason == .fillInOrder)
  }

  /// A flow keeps its family.
  @Test func familyRestriction() {
    var p = policy()
    var links = twoLinks()
    links[1].hasIPv6 = true
    let routes = physicalRoutes(v6: true)
    let d6 = Endpoint(IPAddress("2001:db8::1")!, 443)
    let r = FlowRequest(id: 1, transport: .tcp, source: Endpoint(.v6(1), 1), destination: d6)
    #expect(p.decide(r, in: world(links, routes: routes)) == .managed(link: en1, retry: nil, reason: .fillInOrder))
  }

  /// Invariant 3 of the scheduler with the "Downloader" preset.
  @Test func downloaderSplitsByCapacity() {
    var p = policy()
    let rule = Rule(id: 1, match: .address(cidr("203.0.113.0/24"), port: nil), action: .downloader)
    var counts: [LinkID: Int] = [:]
    for id in FlowID(1)...16 {
      guard case .managed(let link, _, .ruleDownloader) = p.decide(request(id), in: world(rules: [rule])) else {
        Issue.record("flow \(id) not managed as downloader")
        return
      }
      counts[link, default: 0] += 1
    }
    #expect(counts == [en0: 14, en1: 2])
  }

  /// Ordinary flows stick to their key's link; a new key fills in order.
  @Test func affinityAndFillInOrder() {
    var p = policy()
    #expect(p.decide(request(1), in: world()).reason == .fillInOrder)
    var busy = twoLinks()
    busy[0].rate = .mbps(320, 1)  // above 80% of 332
    #expect(p.decide(request(2), in: world(busy)) == .managed(link: en0, retry: en1, reason: .affinity))
    let other = Endpoint(.v4(0x0101_0101), 443)
    #expect(p.decide(request(3, other), in: world(busy)) == .managed(link: en1, retry: en0, reason: .fillInOrder))
    p.flowClosed(1, now: Instant(.seconds(10)))
    p.flowClosed(2, now: Instant(.seconds(10)))
    let later = Instant(.seconds(10 + 15 * 60 - 1))
    #expect(p.decide(request(4), in: world(busy, now: later)).reason == .affinity)
    p.flowClosed(4, now: later)
    let expired = Instant(.seconds(10 + 15 * 60 + 15 * 60 + 1))
    #expect(
      p.decide(request(5), in: world(busy, now: expired)) == .managed(link: en1, retry: en0, reason: .fillInOrder))
  }
}
