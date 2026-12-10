import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// Swarm mode through the engine: 16 destinations in 10 s make a session a swarm; the 17th gets its own
/// decision (a rule pins it to Wi-Fi here) and its own socket, and a peer that writes first is answered
/// where it came from.
@Suite @EngineActor struct UdpSwarmTests {
  let session = Endpoint(plan.local4, 6881)
  /// 198.51.i.1 (198.52... past 255), one /24 per destination: no affinity binds them to the session's link.
  func peer(_ i: Int) -> Endpoint { Endpoint(.v4(UInt32(0xC633_0000) + UInt32(i) << 8 + 1), 6881) }
  /// 203.0.113.1: the rule of the rig pins its /24 to Wi-Fi.
  let pinned = Endpoint(.v4(0xCB00_7101), 6881)

  /// Capturing, with the rule that makes a second link possible for a new destination.
  func rig(tuning: Tuning = .standard) -> Harness {
    let h = Harness(tuning: tuning)
    h.engine.handle(
      .addRule(Rule(id: 1, match: .address(CIDR("203.0.113.0/24")!, port: nil), action: .only(linkName: "en1"))))
    h.capture()
    return h
  }

  func datagram(_ h: Harness, from source: Endpoint? = nil, to destination: Endpoint, _ payload: UInt8) {
    h.tun.inject(TP.udp(from: source ?? session, to: destination, payload: [payload]))
  }

  /// `count` datagrams of the session to as many destinations; all within one tick, so within 10 s.
  func swarm(_ h: Harness, count: Int = 16) {
    for i in 1...count { datagram(h, to: peer(i), UInt8(truncatingIfNeeded: i)) }
  }

  func decisions(_ h: Harness) -> Int {
    h.engine.handle(.fetchDecisionLog)
    return h.snapshots.last?.decisionLog?.count ?? -1
  }

  @Test func seventeenthDestinationIsDecidedOnItsOwn() throws {
    let h = rig()
    swarm(h)
    #expect(h.datagrams.sockets.map(\.interface) == [en0] && h.datagrams.sockets[0].sent.count == 16)
    #expect(decisions(h) == 1)  // the session's
    datagram(h, to: pinned, 17)
    let sockets = h.datagrams.sockets
    try #require(sockets.map(\.interface) == [en0, en1])
    #expect(sockets[1].sent.map(\.to) == [pinned])  // the rule's link, from its own socket
    // Pinned: later datagrams take the same link; the earlier destinations stay on the session's.
    datagram(h, to: pinned, 18)
    datagram(h, to: peer(3), 0)
    #expect(sockets.map { $0.sent.count } == [17, 2])
    #expect(decisions(h) == 2)
  }

  /// Regression: a destination decided on its own is a flow of its own in the policy: its bytes count under
  /// its id, not the session's, so the policy sees two active flows of two keys.
  @Test func decidedDestinationIsItsOwnFlowForThePolicy() throws {
    let h = rig()
    swarm(h)
    datagram(h, to: pinned, 17)
    h.tick()
    #expect(
      h.engine.policy.summary() == FlowSummary(activeFlows: 2, activeKeys: 2, largestKeyShare: 0.5, ipv6Flows: 0))
  }

  /// One session gets at most `UdpSwarm.maxDecided` decisions of its own: the policy's UDP flow limit is
  /// shared with every other app.
  @Test func decisionsPerSessionAreCapped() {
    let h = rig()
    // Twice the cap: some test addresses sit behind the rig's more specific routes and are never decided.
    swarm(h, count: 16 + 2 * UdpSwarm.maxDecided)
    #expect(decisions(h) == 1 + UdpSwarm.maxDecided)
  }

  /// The one-link-per-session rule holds for a swarm too: a destination behind a more specific route follows it,
  /// without a decision.
  @Test func destinationBehindAVpnRouteKeepsTheRouteRule() throws {
    let h = rig()
    swarm(h)
    h.routes.set(RoutingTable(physicalRoutes + captureRoutes + [route("10.8.0.0/24", utun9)]))
    let vpnDns = Endpoint(.v4(0x0A08_0001), 53)
    datagram(h, to: vpnDns, 1)
    let sockets = h.datagrams.sockets
    try #require(sockets.map(\.interface) == [en0, utun9])
    #expect(sockets[1].sent.map(\.to) == [vpnDns])
    #expect(decisions(h) == 1)
  }

  @Test func peerThatWritesFirstIsAnsweredWhereItCameFrom() throws {
    let h = rig()
    swarm(h)
    datagram(h, to: pinned, 1)  // opens the Wi-Fi socket
    let sockets = h.datagrams.sockets
    try #require(sockets.map(\.interface) == [en0, en1])
    let writer = Endpoint(.v4(0xCB00_7201), 6881)  // 203.0.114.1: no rule, never contacted
    sockets[1].deliver([9], from: writer)
    #expect(h.tun.takeWritten().first?.payload == [9])
    datagram(h, to: writer, 1)
    #expect(sockets[1].sent.map(\.to) == [pinned, writer])
    #expect(sockets[0].sent.count == 16)
    #expect(decisions(h) == 2)  // pinned, not decided
  }

  @Test func swarmSwitchedOffKeepsOneLinkPerSession() {
    var settings = Settings()
    settings.swarm = false
    let h = rig()
    h.engine.handle(.updateSettings(settings))
    swarm(h, count: 20)
    datagram(h, to: pinned, 1)
    #expect(h.datagrams.sockets.map(\.interface) == [en0] && h.datagrams.sockets[0].sent.count == 21)
    #expect(decisions(h) == 1)
  }

  /// Outside swarm mode a later destination whose address has a known site bound to
  /// another link is decided on its own, like a swarm destination, and follows that link; one without a
  /// site stays on the session's link.
  @Test func knownSiteMovesALateDestinationWithoutSwarm() throws {
    var settings = Settings()
    settings.swarm = false
    let h = rig()
    h.engine.handle(.updateSettings(settings))
    // A TCP flow to `remote` names www.example.com on Ethernet: the site follows en0 from now on.
    let (a, _) = try #require(h.establish())
    a.feed(.data(clientHello("www.example.com")))
    datagram(h, to: pinned, 1)  // the rule's link: the session starts on Wi-Fi
    #expect(h.datagrams.sockets.map(\.interface) == [en1])
    datagram(h, to: remote, 2)  // the site's address: decided on its own, through the site's link
    datagram(h, to: peer(2), 3)  // no site: the session's link
    let sockets = h.datagrams.sockets
    try #require(sockets.map(\.interface) == [en1, en0])
    #expect(sockets[0].sent.map(\.to) == [pinned, peer(2)])
    #expect(sockets[1].sent.map(\.to) == [remote])
    h.engine.handle(.fetchDecisionLog)
    let udp = (h.snapshots.last?.decisionLog ?? []).filter { $0.flow.transport == .udp }
    #expect(udp.map(\.site) == [nil, "www.example.com"])
    #expect(udp.last?.decision == .managed(link: en0, retry: en1, reason: .affinity))
  }

  /// Every decided destination is a flow of the policy until the session ends. Seen on the mux alone,
  /// whose rig records `flowClosed`; the ids are closed in order.
  @Test func closingTheSessionClosesEveryDestinationID() {
    let r = MuxRig()
    for i in 1...16 { r.send(from: session, to: peer(i), [UInt8(i)]) }
    r.send(from: session, to: pinned, [17])
    r.send(from: session, to: Endpoint(.v4(0xCB00_7102), 6881), [18])
    #expect(r.decided.map(\.id) == [1, 2, 3])
    r.clock.advance(.seconds(31))
    r.mux.tick(now: r.clock.now)
    #expect(r.closed == [1, 2, 3] && r.datagrams.sockets.allSatisfy(\.closed))
  }

  /// The destination map holds at most `maxUdpSessions` entries: beyond it nothing is pinned or decided.
  @Test func destinationMapIsBounded() {
    var tuning = Tuning.standard
    tuning.maxUdpSessions = 16
    let h = rig(tuning: tuning)
    swarm(h)  // fills the map
    datagram(h, to: pinned, 1)
    #expect(h.datagrams.sockets.map(\.interface) == [en0] && h.datagrams.sockets[0].sent.count == 17)
    #expect(decisions(h) == 1)
  }
}
