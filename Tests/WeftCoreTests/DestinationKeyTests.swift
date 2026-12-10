import Testing
import WeftShared

@testable import WeftCore

/// Destination keys and the lifetime of affinities.
@Suite struct DestinationKeyTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)

  @Test func ipv6KeyIsFortyEighth() {
    let key = DestinationKey(site: nil, address: IPAddress("2001:db8:abcd:1234::1")!)
    #expect(key == .prefix(cidr("2001:db8:abcd::/48")))
    #expect(key == DestinationKey(site: nil, address: IPAddress("2001:db8:abcd:ffff::")!))
    #expect(key != DestinationKey(site: nil, address: IPAddress("2001:db8:abce::")!))
  }

  @Test func ipv4KeyIsTwentyFourth() {
    let key = DestinationKey(site: nil, address: .v4(0xCB00_710A))
    #expect(key == .prefix(cidr("203.0.113.0/24")))
    #expect(key != DestinationKey(site: nil, address: .v4(0xCB00_720A)))
  }

  /// The registrable domain of the site, lowercased.
  @Test func siteKeyIsTheRegistrableDomainLowercased() {
    #expect(DestinationKey(site: "CDN.Example.COM", address: .v4(1)) == .site("example.com"))
  }

  func policy() -> FlowPolicy {
    var p = FlowPolicy(tuning: .standard)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    return p
  }

  func world(_ links: [LinkState] = twoLinks(), now: Int = 0) -> World {
    World(
      links: links, routes: RoutingTable(physicalRoutes()), rules: RuleSet(), modes: capturing,
      now: Instant(.seconds(now)))
  }

  func request(_ id: FlowID, to address: IPAddress = .v4(0xCB00_710A), site: String? = nil) -> FlowRequest {
    FlowRequest(
      id: id, transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(address, 443), site: site)
  }

  /// The request's own site wins over the learned name; an address without either uses its prefix.
  @Test func requestSiteWinsOverLearnedSite() {
    var p = policy()
    p.learnSite("learned.example", for: .v4(0xCB00_710A))
    #expect(p.site(for: .v4(0xCB00_710A)) == "learned.example")
    #expect(p.site(for: .v4(0xCB00_710B)) == nil)
    #expect(p.decide(request(1, site: "request.example"), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(2), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(3, site: "request.example"), in: world()).reason == .affinity)
  }

  /// The affinity lives while the group has flows and 15 minutes after the last one closes.
  @Test func affinityLingersFromTheLastClose() {
    var p = policy()
    var busy = twoLinks()
    busy[0].rate = .mbps(320, 1)
    _ = p.decide(request(1), in: world(busy))
    _ = p.decide(request(2), in: world(busy))
    p.flowClosed(1, now: Instant(.seconds(100)))
    p.flowClosed(2, now: Instant(.seconds(1000)))
    #expect(p.decide(request(3), in: world(busy, now: 1899)).reason == .affinity)
    p.flowClosed(3, now: Instant(.seconds(1899)))
    #expect(p.decide(request(4), in: world(busy, now: 2798)).reason == .affinity)
    p.flowClosed(4, now: Instant(.seconds(2798)))
    #expect(p.decide(request(5), in: world(busy, now: 2798 + 900)).reason == .fillInOrder)
  }

  /// A lost link's flows are forgotten and no key follows it any more.
  @Test func linkLostForgetsFlowsAndAffinity() {
    var tuning = Tuning.standard
    tuning.maxTcpFlows = 2
    var p = FlowPolicy(tuning: tuning)
    p.setCapacity(.mbps(332, 30), for: en0)
    p.setCapacity(.mbps(41, 10), for: en1)
    #expect(p.decide(request(1), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(2, to: .v4(0x0101_0101)), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(3), in: world()) == .reject(.flowLimit, reason: .flowLimit))
    p.linkLost(en0, now: .zero)
    var busy = twoLinks()
    busy[0].rate = .mbps(320, 1)
    #expect(
      p.decide(request(4), in: world(busy, now: 1)) == .managed(link: en1, retry: en0, reason: .fillInOrder))
  }
}
