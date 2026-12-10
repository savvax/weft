import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// TCP scenarios through the engine facade. The tests that need a route from `FlowPolicy.decide` wait
/// for the core scheduler (its stub rejects every flow).
@Suite @EngineActor struct TcpScenarioTests {
  @Test func synIsHeldUntilConnected() throws {
    let h = Harness()
    h.capture()
    let dial = try #require(h.syn(seq: 1000))
    #expect(dial.destination == remote && dial.interface == en0)
    #expect(dial.options.keepAlive == .seconds(60))
    #expect(h.tun.written.isEmpty)
    #expect(h.syn(seq: 1000) == nil)  // retransmitted SYN ignored while dialing
    h.tcp.connect(dial.id, FakeStream())
    let p = try #require(h.tun.takeWritten().first)
    #expect(p.flags == .syn && p.seq == 1000 && p.checksumsValid)
    #expect(p.destinationEndpoint == h.listener && plan.network4.contains(p.source))
  }

  @Test func refusedBecomesReset() throws {
    let h = Harness()
    h.capture()
    let dial = try #require(h.syn(seq: 1000))
    h.tcp.fail(dial.id, .refused)
    let r = try #require(h.tun.takeWritten().first)
    #expect(r.flags == [.rst, .ack] && r.ack == 1001)
    #expect(r.sourceEndpoint == remote && r.destinationEndpoint == app)
    #expect(h.tcp.dials.count == 1)  // no retry after a refusal
  }

  @Test func unreachableBecomesIcmp() throws {
    let h = Harness()
    h.capture()
    let dial = try #require(h.syn())
    h.tcp.fail(dial.id, .unreachable(.host))
    let r = try #require(h.tun.takeWritten().first)
    #expect(r.proto == 1 && r.icmpType == 3 && r.icmpCode == 1 && r.destination == app.address)
    #expect(h.tcp.dials.count == 1)
  }

  @Test(arguments: [DialFailure.linkDown, .timeout])
  func linkFailureRetriesOnceElsewhere(failure: DialFailure) throws {
    let h = Harness()
    h.capture()
    let first = try #require(h.syn())
    h.tcp.fail(first.id, failure)
    #expect(h.tcp.dials.count == 2)
    let second = h.tcp.dials[1]
    #expect(second.interface == en1 && second.destination == remote)
    #expect(h.tun.written.isEmpty)
    h.tcp.connect(second.id, FakeStream())
    #expect(h.tun.takeWritten().first?.flags == .syn)
  }

  /// Silence stays silence; the app times out on its own.
  @Test func silenceAfterRetryAnswersNothing() throws {
    let h = Harness()
    h.capture()
    let first = try #require(h.syn())
    h.tcp.fail(first.id, .timeout)
    h.tcp.fail(h.tcp.dials[1].id, .timeout)
    #expect(h.tcp.dials.count == 2 && h.tun.written.isEmpty)
  }

  /// Attempt timeout = max(1 s, 3 x rtt), at most 3 s; unknown rtt -> 3 s.
  @Test func dialTimeoutFollowsRtt() throws {
    let h = Harness()
    h.capture()
    #expect(try #require(h.syn(from: Endpoint(app.address, 1))).options.timeout == .seconds(3))
    h.probe.finish(en0, .success(rtt: .milliseconds(10)))
    #expect(try #require(h.syn(from: Endpoint(app.address, 2))).options.timeout == .seconds(1))
    h.probe.finish(en0, .success(rtt: .milliseconds(700)))
    #expect(try #require(h.syn(from: Endpoint(app.address, 3))).options.timeout == .milliseconds(2100))
  }

  @Test func segmentWithoutFlowGetsReset() throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.tcp(from: app, to: remote, flags: [.ack], seq: 5, ack: 6, payload: [1]))
    let r = try #require(h.tun.takeWritten().first)
    #expect(r.flags.contains(.rst) && r.destinationEndpoint == app)
  }

  @Test func flowLimitAnswersReset() throws {
    var t = Tuning.standard
    t.maxTcpFlows = 1
    let h = Harness(tuning: t)
    h.capture()
    try #require(h.syn(from: Endpoint(app.address, 1)) != nil)
    #expect(h.syn(from: Endpoint(app.address, 2)) == nil)
    #expect(h.tun.takeWritten().first?.flags.contains(.rst) == true)
    #expect(h.engine.snapshot.counters.flowLimitHits == 1)
  }

  /// The listener serves only peers with a NAT entry.
  @Test func unknownPeerIsAborted() {
    let h = Harness()
    h.capture()
    let s = FakeStream()
    h.tcp.accept(s, from: Endpoint(.v4(0xC612_0009), 4444))
    #expect(s.aborted)
  }

  @Test func dataFlowsBothWays() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    a.feed(.data(Array("GET /".utf8)))
    #expect(o.received == Array("GET /".utf8))
    o.feed(.data(Array("200 OK".utf8)))
    #expect(a.received == Array("200 OK".utf8))
  }

  /// A destination behind a more specific foreign route is dialed through that interface.
  @Test func passThroughUsesNaturalInterface() throws {
    let h = Harness()
    h.routes.set(RoutingTable(physicalRoutes + [route("93.184.216.0/24", utun9)]))
    h.capture()
    let dial = try #require(h.syn())
    #expect(dial.interface == utun9)
  }

  /// A lost link's flows are reset.
  @Test func lostLinkResetsItsFlows() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    h.links.set([wifi])
    h.routes.set(RoutingTable([route("0.0.0.0/0", en1, gateway: "172.20.10.1"), route("172.20.10.0/28", en1)]))
    #expect(a.aborted && o.isGone)
  }

  /// The kernel emits the RST of an aborted connection only once the socket really
  /// closes, after `abort()` returned, so the pool entry outlives the flow by `natEntryGrace`: the listener's
  /// RST to the pool endpoint reaches the app as long as the entry is there, and is dropped afterwards.
  @Test func resetAfterAbortReachesTheAppDuringTheGrace() throws {
    let h = Harness()
    h.capture()
    let dial = try #require(h.syn())
    let o = FakeStream()
    h.tcp.connect(dial.id, o)
    let pool = try #require(h.tun.takeWritten().last).sourceEndpoint
    let a = FakeStream()
    h.tcp.accept(a, from: pool)
    o.feed(.reset)  // the relay ends in a reset: the app's stream is aborted and the flow closed
    #expect(a.aborted)
    let rst = TP.tcp(from: h.listener, to: pool, flags: [.rst, .ack], seq: 5, ack: 6)
    h.tun.inject(rst)
    let p = try #require(h.tun.takeWritten().first)
    #expect(p.flags == [.rst, .ack] && p.seq == 5 && p.sourceEndpoint == remote && p.destinationEndpoint == app)
    h.tick()  // `natEntryGrace` (1 s) is over: the entry is released
    h.tun.inject(rst)
    #expect(h.tun.written.isEmpty && h.engine.snapshot.counters.loopDrops == 1)
  }
}
