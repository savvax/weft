import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// UDP scenarios through the engine.
@Suite @EngineActor struct UdpScenarioTests {
  let session = Endpoint(plan.local4, 5353)
  let dns1 = Endpoint(.v4(0x0808_0808), 53)
  let dns2 = Endpoint(.v4(0x0101_0101), 53)

  @Test func oneSocketPerSessionAndLink() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1, 2]))
    h.tun.inject(TP.udp(from: session, to: dns2, payload: [3]))
    #expect(h.datagrams.sockets.count == 1)
    let s = try #require(h.datagrams.sockets.first)
    #expect(s.kind == .udp && s.family == .v4)
    #expect(s.sent.map(\.payload) == [[1, 2], [3]] && s.sent.map(\.to) == [dns1, dns2])
    // A reply from any remote address reaches the app (STUN, WebRTC).
    let stranger = Endpoint(.v4(0x0909_0909), 3478)
    s.deliver([9, 9], from: stranger)
    let p = try #require(h.tun.takeWritten().first)
    #expect(p.proto == 17 && p.sourceEndpoint == stranger && p.destinationEndpoint == session)
    #expect(p.payload == [9, 9] && p.checksumsValid)
  }

  @Test func sessionsAreSeparate() {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1]))
    h.tun.inject(TP.udp(from: Endpoint(plan.local4, 6000), to: dns1, payload: [1]))
    #expect(h.datagrams.sockets.count == 2)
  }

  /// 30 s without an answer; 120 s after a two-way exchange.
  @Test func idleTimeouts() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1]))
    let quiet = try #require(h.datagrams.sockets.first)
    h.tick(29)
    #expect(!quiet.closed)
    h.tick(2)
    #expect(quiet.closed)

    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1]))
    let talk = try #require(h.datagrams.sockets.last)
    talk.deliver([2], from: dns1)
    h.tick(100)
    #expect(!talk.closed)
    h.tick(25)
    #expect(talk.closed)
  }

  @Test func echoIsRelayed() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.echoRequest(from: app.address, to: remote.address, identifier: 77, sequence: 5, payload: [1, 2]))
    let s = try #require(h.datagrams.sockets.first)
    #expect(s.kind == .icmpEcho && s.interface == en0)
    let sent = try #require(s.sent.first)
    #expect(sent.to.address == remote.address && sent.payload.first == 8 && Array(sent.payload.suffix(2)) == [1, 2])
    var reply = sent.payload
    reply[0] = 0  // echo reply, same identifier and sequence as sent
    s.deliver(reply, from: Endpoint(remote.address, 0))
    let p = try #require(h.tun.takeWritten().first)
    #expect(p.proto == 1 && p.icmpType == 0 && p.destination == app.address && p.source == remote.address)
    #expect(p.payload == [0, 77, 0, 5, 1, 2])
  }

  @Test func otherProtocolsAreCounted() {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.raw(from: app.address, to: remote.address, proto: 47, payload: [0, 0]))
    #expect(h.tun.takeWritten().first?.icmpType == 3)
    #expect(h.engine.snapshot.counters.unsupportedProtocol == 1)
  }

  /// Capture stops (here because a VPN covers the capture routes) and the
  /// managed sessions lose their sockets; so they do when their link goes away.
  @Test func captureStopAndLostLinkCloseSessions() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1]))
    let s = try #require(h.datagrams.sockets.first)
    #expect(h.engine.snapshot.counters.udpSessions == 1)
    h.routes.set(RoutingTable(physicalRoutes + [route("0.0.0.0/1", utun9), route("128.0.0.0/1", utun9)]))
    #expect(s.closed && h.engine.snapshot.counters.udpSessions == 0)

    let h2 = Harness()
    h2.capture()
    h2.tun.inject(TP.udp(from: session, to: dns1, payload: [1]))
    let s2 = try #require(h2.datagrams.sockets.first)
    h2.links.set([wifi])
    #expect(s2.closed && h2.engine.snapshot.counters.udpSessions == 0)
  }

  /// Regression: a managed session's bytes reach the policy with the tick, as a relay's do, so
  /// its flow counts as active until a tick in which nothing moved.
  @Test func sessionBytesReachThePolicy() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns1, payload: [1, 2, 3]))
    let s = try #require(h.datagrams.sockets.first)
    s.deliver([4, 5], from: dns1)
    h.tick()
    let one = FlowSummary(activeFlows: 1, activeKeys: 1, largestKeyShare: 1, ipv6Flows: 0)
    #expect(h.engine.policy.summary() == one && h.engine.snapshot.gainBlockers == [.singleConnection])
    h.tick()
    #expect(h.engine.policy.summary().activeFlows == 0)
  }
}
