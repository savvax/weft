import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// A mux over fakes: a scripted `decide`, a routing table tests may change, and what it wrote to the
/// adapter and told the policy.
@EngineActor final class MuxRig {
  let datagrams = FakeDatagrams()
  let clock = FakeClock()
  var table = RoutingTable(physicalRoutes + [route("10.8.0.0/24", utun9)])
  /// The answer to the next `decide`.
  var decision: Decision = .managed(link: en0, retry: en1, reason: .fillInOrder)
  var decided: [FlowRequest] = []
  var closed: [FlowID] = []
  var written: [[UInt8]] = []
  private var next: FlowID = 0
  private let tuning: Tuning
  lazy var mux = UdpMux(
    datagrams: datagrams, tuning: tuning, table: { [unowned self] in self.table },
    nextID: { [unowned self] in
      self.next += 1
      return self.next
    },
    decide: { [unowned self] in
      self.decided.append($0)
      return self.decision
    },
    writeToTun: { [unowned self] packet, length in self.written.append(Array(packet[0..<length])) },
    now: { [unowned self] in self.clock.now },
    flowClosed: { [unowned self] id, _ in self.closed.append(id) })

  init(tuning: Tuning = .standard) { self.tuning = tuning }

  var writtenPackets: [TP.Parsed] { written.compactMap(TP.parse) }

  /// A datagram from `from` to `to`, handed over as the loop does: the payload follows the IPv4 and UDP
  /// headers.
  func send(from: Endpoint, to: Endpoint, _ payload: [UInt8]) {
    let packet = TP.udp(from: from, to: to, payload: payload)
    mux.datagram(UdpDatagram(source: from, destination: to, payload: 28..<packet.count), in: packet)
  }
}

/// The UDP mux and the socket lifecycle alone, with a stub `decide`.
@Suite @EngineActor struct UdpMuxTests {
  let session = Endpoint(plan.local4, 5353)
  let dns = Endpoint(.v4(0x0808_0808), 53)
  /// 10.8.0.1: behind the split-tunnel route, not behind the ordinary default route.
  let vpnDns = Endpoint(.v4(0x0A08_0001), 53)

  /// One decision and one link per session; a destination behind a more specific route leaves
  /// through that route's interface, from its own socket.
  @Test func newDestinationBehindVpnRouteUsesItsOwnSocket() {
    let r = MuxRig()
    r.send(from: session, to: dns, [1])
    r.send(from: session, to: vpnDns, [2])
    r.send(from: session, to: dns, [3])
    #expect(r.decided.map(\.transport) == [.udp] && r.decided.first?.source == session)
    #expect(r.datagrams.sockets.map(\.interface) == [en0, utun9])
    #expect(r.datagrams.sockets.map { $0.sent.map(\.payload) } == [[[1], [3]], [[2]]])
    #expect(r.datagrams.sockets.map { $0.sent.map(\.to) } == [[dns, dns], [vpnDns]])
  }

  @Test func sessionLimitDropsAndCounts() {
    var tuning = Tuning()
    tuning.maxUdpSessions = 1
    let r = MuxRig(tuning: tuning)
    r.send(from: session, to: dns, [1])
    r.send(from: Endpoint(plan.local4, 6000), to: dns, [2])
    #expect(r.mux.counters.flowLimitHits == 1 && r.mux.counters.udpSessions == 1)
    #expect(r.datagrams.sockets.count == 1 && r.decided.count == 1)
  }

  /// As a direct socket would be answered - "network unreachable" without a route, silence
  /// otherwise - and the session is forgotten, so the next datagram asks again.
  @Test func rejectionsAnswerLikeADirectSocket() throws {
    let r = MuxRig()
    r.decision = .reject(.noRoute, reason: .noRoute)
    r.send(from: session, to: dns, [1])
    let answer = try #require(r.writtenPackets.first)
    #expect(answer.proto == 1 && answer.icmpType == 3 && answer.icmpCode == 0)
    #expect(answer.source == dns.address && answer.destination == session.address)
    #expect(r.mux.counters.udpSessions == 0 && r.datagrams.sockets.isEmpty)
    r.decision = .reject(.strictRuleUnavailable, reason: .strictRuleUnavailable)
    r.send(from: session, to: dns, [1])
    #expect(r.written.count == 1 && r.decided.count == 2)
    r.decision = .reject(.flowLimit, reason: .flowLimit)
    r.send(from: session, to: dns, [1])
    #expect(r.written.count == 1 && r.mux.counters.flowLimitHits == 1)
  }

  @Test func laterDestinationWithoutRouteIsAnsweredToo() throws {
    let r = MuxRig()
    r.send(from: session, to: dns, [1])
    r.send(from: session, to: vpnDns, [2])  // behind the VPN route: its own socket, no new decision
    #expect(r.datagrams.sockets.map(\.interface) == [en0, utun9] && r.written.isEmpty)
    r.table = RoutingTable([])  // the network went away meanwhile
    r.send(from: session, to: vpnDns, [2])
    #expect(r.writtenPackets.first?.icmpType == 3 && r.decided.count == 1)
  }

  @Test func socketThatCannotBeOpenedDropsTheDatagram() {
    let r = MuxRig()
    r.datagrams.openError = .system(errno: 49)  // EADDRNOTAVAIL
    r.send(from: session, to: dns, [1])
    #expect(r.datagrams.sockets.isEmpty && r.decided.count == 1 && r.mux.counters.udpSessions == 1)
    r.datagrams.openError = nil
    r.send(from: session, to: dns, [2])
    #expect(r.datagrams.sockets.first?.sent.map(\.payload) == [[2]])
  }

  /// A reply from any address reaches the app; one that does not fit the adapter's
  /// MTU as fragments that reassemble into it; an answered session idles longer.
  @Test func repliesReachTheAppWholeOrInFragments() throws {
    let r = MuxRig()
    r.mux.adapterMTU = 1500
    r.send(from: session, to: dns, [1])
    let s = try #require(r.datagrams.sockets.first)
    let big = [UInt8](repeating: 7, count: 1500)  // 1528 bytes on the wire
    s.deliver(big, from: dns)
    let parts = r.writtenPackets
    #expect(parts.count == 2 && parts.allSatisfy { $0.proto == 17 && $0.source == dns.address })
    #expect(try #require(reassembled(r.written)).payload == big && r.mux.counters.malformedPackets == 0)
    r.written = []
    let stranger = Endpoint(.v4(0x0909_0909), 3478)
    s.deliver([9], from: stranger)
    s.deliver([8], from: stranger)
    #expect(r.writtenPackets.map(\.payload) == [[9], [8]] && r.writtenPackets.allSatisfy(\.checksumsValid))
    let p = try #require(r.writtenPackets.first)
    #expect(p.proto == 17 && p.sourceEndpoint == stranger && p.destinationEndpoint == session)
    r.clock.advance(.seconds(31))
    r.mux.tick(now: r.clock.now)
    #expect(!s.closed)
    r.clock.advance(.seconds(90))
    r.mux.tick(now: r.clock.now)
    #expect(s.closed && r.closed == [1])
  }

  @Test func idleCloseTellsThePolicyInIDOrder() {
    let r = MuxRig()
    r.send(from: session, to: dns, [1])
    r.send(from: Endpoint(plan.local4, 6000), to: dns, [2])
    r.clock.advance(.seconds(29))
    r.mux.tick(now: r.clock.now)
    #expect(r.closed.isEmpty)
    r.clock.advance(.seconds(1))
    r.mux.tick(now: r.clock.now)
    #expect(r.closed == [1, 2] && r.datagrams.sockets.allSatisfy(\.closed))
    #expect(r.mux.counters.udpSessions == 0)
  }

  /// A family that stopped capturing takes its managed sessions, not the pass-through ones.
  @Test func captureStopClosesOnlyManagedSessionsOfTheFamily() {
    let r = MuxRig()
    r.send(from: session, to: dns, [1])
    r.decision = .passThrough(interface: utun9, reason: .rulePrimary)
    r.send(from: Endpoint(plan.local4, 6000), to: dns, [2])
    r.mux.captureStopped(.v6)
    #expect(r.closed.isEmpty)
    r.mux.captureStopped(.v4)
    #expect(r.closed == [1] && r.datagrams.sockets.map(\.closed) == [true, false])
    #expect(r.mux.counters.udpSessions == 1)
  }

  /// As for TCP flows, a lost link ends its sessions, and the end of the session: everything goes.
  @Test func lostLinkAndEndedSessionCloseTheRest() {
    let r = MuxRig()
    r.mux.adapterMTU = 1500
    r.send(from: session, to: dns, [1])
    r.decision = .passThrough(interface: utun9, reason: .rulePrimary)
    r.send(from: Endpoint(plan.local4, 6000), to: dns, [2])
    r.mux.linksChanged([LinkState(id: en0), LinkState(id: en1)])
    #expect(r.closed.isEmpty)
    r.mux.linksChanged([LinkState(id: en1)])
    #expect(r.closed == [1] && r.mux.counters.udpSessions == 1)
    r.mux.sessionEnded()
    #expect(r.closed == [1, 2] && r.mux.counters.udpSessions == 0 && r.mux.adapterMTU == nil)
  }
}
