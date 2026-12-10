import Testing
import WeftCore
import WeftShared

/// The first segment names the site, the flow may move to the site's link.
@Suite struct SilentTransferTests {
  let capturing = FamilyModes(v4: .capturing, v6: .capturing)
  let site = "example.com"

  /// One address per /24: 10.<n>.0.1, so flows decided by address alone get their own prefix key.
  func address(_ n: UInt8) -> IPAddress { .v4(0x0A00_0001 | UInt32(n) << 16) }

  func request(_ id: FlowID, to address: IPAddress, site: String? = nil) -> FlowRequest {
    FlowRequest(
      id: id, transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(10_000 + id)),
      destination: Endpoint(address, 443), site: site)
  }

  /// en0 13 Mbit/s, en1 100 Mbit/s, both manual: en1 leads the fill order, so a flow by address goes to
  /// en0 only while en1 is loaded. With `equal` (100 each), en0 (the default route) leads.
  func links(en1Loaded: Bool = false, equal: Bool = false) -> [LinkState] {
    [
      LinkState(id: en0, kind: .ethernet, manualCapacity: equal ? .mbps(100, 10) : .mbps(13, 3)),
      LinkState(
        id: en1, kind: .wifi, rate: en1Loaded ? .mbps(85, 0) : .zero, manualCapacity: .mbps(100, 10)),
    ]
  }

  func world(_ links: [LinkState]? = nil, rules: [Rule] = [], modes: FamilyModes? = nil) -> World {
    World(
      links: links ?? self.links(), routes: RoutingTable(physicalRoutes()), rules: RuleSet(rules),
      modes: modes ?? capturing, now: .zero)
  }

  /// Three flows of the site bind it to en1; a fourth, decided by address alone, lands on en0 because
  /// en1 is loaded. Returns the address of that flow.
  func flowByAddressOnEn0(_ p: inout FlowPolicy) -> IPAddress {
    for id in 1...3 {
      let reason: Reason = id == 1 ? .fillInOrder : .affinity
      #expect(
        p.decide(request(UInt64(id), to: address(UInt8(id)), site: site), in: world())
          == .managed(link: en1, retry: en0, reason: reason))
    }
    let target = address(9)
    #expect(
      p.decide(request(9, to: target), in: world(links(en1Loaded: true)))
        == .managed(link: en0, retry: en1, reason: .fillInOrder))
    return target
  }

  /// The site's affinity names the target. The name alone moves the flow's key (the site's group counts
  /// four flows, so it is bulk) but not its link; `moved` moves the link, and the group's accounting with
  /// it: with all four on en1 (quota 100/9 < 13) the next site flow goes to en0, with one of them still
  /// on en0 (13/3) it would stay on en1.
  @Test func movesToTheSiteLinkAndTheGroupFollows() {
    var p = FlowPolicy(tuning: .standard)
    let target = flowByAddressOnEn0(&p)
    let loaded = world(links(en1Loaded: true))
    #expect(p.siteNamed(9, site: "www.example.com", in: loaded) == en1)
    #expect(p.site(for: target) == "www.example.com")  // the full host, as named
    let before = p.decide(request(10, to: address(10), site: site), in: loaded)
    #expect(before == .managed(link: en1, retry: en0, reason: .proportional))
    p.flowClosed(10, now: .zero)
    p.moved(9, to: en1, in: loaded)
    #expect(
      p.decide(request(11, to: address(11), site: site), in: loaded)
        == .managed(link: en0, retry: en1, reason: .proportional))
  }

  /// `moved` moves the link accounting too: when en1 is lost, the transferred flow goes with it, which
  /// the transport count (and so the flow limit) shows.
  @Test func movedFlowIsAccountedOnTheNewLink() {
    var tuning = Tuning.standard
    tuning.maxTcpFlows = 5
    var p = FlowPolicy(tuning: tuning)
    _ = flowByAddressOnEn0(&p)
    #expect(p.siteNamed(9, site: site, in: world(links(en1Loaded: true))) == en1)
    p.moved(9, to: en1, in: world(links(en1Loaded: true)))
    p.linkLost(en1, now: .zero)
    // Flows 1-3 and 9 are gone: five more fit. Had 9 stayed on en0, the fifth would hit the limit.
    for id in 10...14 {
      #expect(p.decide(request(UInt64(id), to: address(UInt8(id))), in: world()).reason != .flowLimit)
    }
    #expect(p.decide(request(15, to: address(15)), in: world()) == .reject(.flowLimit, reason: .flowLimit))
  }

  /// Never a link the flow is already on: a flow decided with the site known follows its affinity at once.
  @Test func staysWhenAlreadyOnTheSiteLink() {
    var p = FlowPolicy(tuning: .standard)
    for id in 1...3 { _ = p.decide(request(UInt64(id), to: address(UInt8(id)), site: site), in: world()) }
    #expect(p.decide(request(9, to: address(9), site: site), in: world()).reason == .affinity)
    #expect(p.siteNamed(9, site: site, in: world()) == nil)
  }

  /// A domain rule "only through en1" moves the flow once the site is known, whatever the
  /// case of the name; `.primary`, `.downloader` and `.distribute` rules do not; an unusable pinned link
  /// is no target.
  @Test func domainRuleOnlyMoves() {
    let suffix = RuleMatch.domain(suffix: site)
    let only = Rule(id: 1, match: suffix, action: .only(linkName: "en1"))
    var p = FlowPolicy(tuning: .standard)
    // Equal capacities: en0, the default route, leads, so the flow by address lands there.
    let w = world(links(equal: true))
    #expect(
      p.decide(request(9, to: address(9)), in: world(w.links, rules: [only]))
        == .managed(link: en0, retry: en1, reason: .fillInOrder))
    #expect(p.siteNamed(9, site: "cdn.Example.COM", in: world(w.links, rules: [only])) == en1)
    for action in [RuleAction.primary, .downloader, .distribute] {
      var q = FlowPolicy(tuning: .standard)
      _ = q.decide(request(9, to: address(9)), in: w)
      #expect(
        q.siteNamed(9, site: site, in: world(w.links, rules: [Rule(id: 2, match: suffix, action: action)])) == nil)
    }
    var broken = links(equal: true)
    broken[1].health = .noInternet
    #expect(p.siteNamed(9, site: site, in: world(broken, rules: [only])) == nil)
  }

  /// A review finding: a rule that matches the flow decides alone. A `.distribute` rule for the flow's
  /// address keeps it where it is, although the site's affinity names another link.
  @Test func matchingRuleOutranksTheSiteAffinity() {
    var p = FlowPolicy(tuning: .standard)
    _ = flowByAddressOnEn0(&p)
    let spread = Rule(id: 1, match: .address(cidr("10.9.0.0/16"), port: nil), action: .distribute)
    #expect(p.siteNamed(9, site: site, in: world(links(en1Loaded: true), rules: [spread])) == nil)
  }

  /// The learned name is the full host, so a domain rule for a subdomain matches a
  /// flow decided by address alone - `.primary` from the first packet (it never transfers), `.only` without
  /// waiting for the first segment - while grouping still uses the registrable domain.
  @Test func subdomainRuleMatchesALearnedHost() {
    let suffix = RuleMatch.domain(suffix: "drive.google.com")
    var p = FlowPolicy(tuning: .standard)
    let target = address(20)
    p.learnSite("Drive.Google.COM", for: target)
    #expect(p.site(for: target) == "drive.google.com")
    let primary = Rule(id: 1, match: suffix, action: .primary)
    #expect(
      p.decide(request(9, to: target), in: world(links(equal: true), rules: [primary]))
        == .passThrough(interface: en0, reason: .rulePrimary))
    let only = Rule(id: 2, match: suffix, action: .only(linkName: "en1"))
    #expect(
      p.decide(request(10, to: target), in: world(links(equal: true), rules: [only]))
        == .managed(link: en1, retry: nil, reason: .rulePinned))
    // Grouping by registrable domain: drive.google.com binds google.com to its link, docs.google.com follows.
    #expect(p.decide(request(11, to: address(21), site: "drive.google.com"), in: world()).reason == .fillInOrder)
    #expect(p.decide(request(12, to: address(22), site: "Docs.Google.com"), in: world()).reason == .affinity)
  }

  /// A pass-through flow learns the site and nothing else; the next flow to the address uses it.
  @Test func passThroughFlowOnlyLearnsTheSite() {
    var p = FlowPolicy(tuning: .standard)
    for id in 1...3 { _ = p.decide(request(UInt64(id), to: address(UInt8(id)), site: site), in: world()) }
    let vpn = FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .capturing)
    let target = address(9)
    #expect(
      p.decide(request(9, to: target), in: world(modes: vpn)) == .passThrough(interface: en0, reason: .notCapturing))
    #expect(p.siteNamed(9, site: site, in: world(modes: vpn)) == nil)
    #expect(p.site(for: target) == site)
    #expect(p.decide(request(10, to: target), in: world()).reason == .affinity)
  }

  /// No transfer without a target: an unknown flow; a site nobody bound (unknown capacities: its flows
  /// were placed by exploration and a downloader rule, which do not bind); the bound link being unusable.
  @Test func noTargetNoTransfer() {
    var p = FlowPolicy(tuning: .standard)
    #expect(p.siteNamed(9, site: site, in: world()) == nil)

    // Only en0 has an estimate (unverified); the rule is by address, so the flow by address (10.9.0.1)
    // is ordinary.
    let bulk = Rule(id: 1, match: .address(cidr("10.1.0.0/16"), port: nil), action: .downloader)
    let w = world(twoLinks(), rules: [bulk])
    p.setCapacity(.mbps(100, 10), for: en0)
    // Exploration keeps the rule's reason; what matters is that it places without binding.
    var reasons: Set<Reason> = []
    for id in 1...3 { reasons.insert(p.decide(request(UInt64(id), to: address(1), site: site), in: w).reason) }
    #expect(reasons == [.ruleDownloader])
    #expect(p.decide(request(9, to: address(9)), in: w).reason == .fillInOrder)
    #expect(p.siteNamed(9, site: site, in: w) == nil)

    var broken = links()
    broken[1].health = .noInternet
    var q = FlowPolicy(tuning: .standard)
    for id in 1...3 { _ = q.decide(request(UInt64(id), to: address(UInt8(id)), site: site), in: world()) }
    #expect(q.decide(request(9, to: address(9)), in: world(broken)).reason == .fillInOrder)
    #expect(q.siteNamed(9, site: site, in: world(broken)) == nil)
  }
}
