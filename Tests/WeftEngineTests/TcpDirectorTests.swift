import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// A director over fakes: a scripted `decide`, a real `NatTable` with the harness plan, and what the
/// director wrote to the adapter and told the policy. The fake `TcpPort` events reach the director.
@EngineActor final class DirectorRig {
  static let port4: UInt16 = 40_001
  static let port6: UInt16 = 40_002
  static let listener = Endpoint(plan.local4, port4)

  let tcp = FakeTcp()
  let clock = FakeClock()
  /// The answer to the next `decide`.
  var decision: Decision = .managed(link: en0, retry: en1, reason: .fillInOrder)
  var closed: [FlowID] = []
  var lostLinks: [LinkID] = []
  /// What the director itself wrote to the adapter (answers, the released SYN).
  var written: [[UInt8]] = []
  lazy var director = TcpDirector(
    tcp: tcp, tuning: .standard, buffer: ReadBuffer(size: 4096),
    decide: { [unowned self] _ in self.decision },
    writeToTun: { [unowned self] packet, length in self.written.append(Array(packet[0..<length])) },
    now: { [unowned self] in self.clock.now },
    flowClosed: { [unowned self] id, _ in self.closed.append(id) },
    linkLost: { [unowned self] link, _ in self.lostLinks.append(link) })

  init(capacity: Int = 100) {
    director.nat = NatTable(
      plan: plan, listenerPort4: Self.port4, listenerPort6: Self.port6, capacity: capacity)
    tcp.onEvent = { [unowned self] in director.handle($0) }
  }

  var writtenPackets: [TP.Parsed] {
    written.compactMap(TP.parse)
  }

  /// A SYN to `to` from the given app port; nil when the director did not dial.
  @discardableResult func syn(port: UInt16 = 50_000, to: Endpoint = remote) -> FakeTcp.Dial? {
    let before = tcp.dials.count
    director.open(
      TcpOpen(source: Endpoint(app.address, port), destination: to, sequence: 1000),
      syn: TP.tcp(from: Endpoint(app.address, port), to: to, flags: .syn, seq: 1000))
    return tcp.dials.count > before ? tcp.dials.last : nil
  }

  /// SYN, dial, connect, translated SYN out. Returns the pool endpoint the listener will accept from.
  @discardableResult func connect(port: UInt16 = 50_000, outgoing: FakeStream = FakeStream()) throws -> Endpoint {
    let dial = try #require(syn(port: port))
    tcp.connect(dial.id, outgoing)
    return try #require(writtenPackets.last).sourceEndpoint
  }

  /// Connected, then accepted: the relay runs between `inbound` (the app side) and `outgoing`.
  func relay(
    port: UInt16 = 50_000, inbound: FakeStream = FakeStream(), outgoing: FakeStream = FakeStream()
  ) throws -> (FakeStream, FakeStream) {
    tcp.accept(inbound, from: try connect(port: port, outgoing: outgoing))
    return (inbound, outgoing)
  }
}

/// The TCP director alone, with a stub `decide`.
@Suite @EngineActor struct TcpDirectorTests {
  @Test func synIsHeldUntilConnectedThenReleasedTranslated() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    #expect(dial.interface == en0 && dial.destination == remote)
    #expect(r.written.isEmpty && r.director.counters.tcpFlows == 1)
    let out = FakeStream()
    r.tcp.connect(dial.id, out)
    let p = try #require(r.writtenPackets.last)
    #expect(p.flags == .syn && p.checksumsValid)
    #expect(p.sourceEndpoint.address != app.address && plan.network4.contains(p.source))
    #expect(p.destinationEndpoint == DirectorRig.listener)
    #expect(r.director.nat?.flow(forPool: p.sourceEndpoint) == FlowKey(source: app, destination: remote))
    #expect(!out.aborted)
  }

  @Test func repeatedSynIsIgnoredWhileDialingAndEstablished() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    #expect(r.syn() == nil)
    r.tcp.connect(dial.id, FakeStream())
    #expect(r.syn() == nil && r.tcp.dials.count == 1 && r.written.count == 1)
  }

  @Test func refusedAnswersResetWithoutRetry() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    r.tcp.fail(dial.id, .refused)
    let p = try #require(r.writtenPackets.first)
    #expect(p.flags == [.rst, .ack] && p.ack == 1001 && p.sourceEndpoint == remote && p.destinationEndpoint == app)
    #expect(r.tcp.dials.count == 1 && r.closed == [dial.id] && r.director.counters.tcpFlows == 0)
    #expect(r.director.nat?.count == 0)
  }

  @Test(arguments: [Unreachable.network, .host]) func unreachableAnswersIcmp(kind: Unreachable) throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    r.tcp.fail(dial.id, .unreachable(kind))
    let p = try #require(r.writtenPackets.first)
    #expect(p.proto == 1 && p.icmpType == 3 && p.icmpCode == (kind == .network ? 0 : 1))
    #expect(p.destination == app.address && r.tcp.dials.count == 1 && r.closed == [dial.id])
  }

  @Test(arguments: [DialFailure.linkDown, .timeout]) func linkFailureRetriesOnceThroughRetryLink(
    failure: DialFailure
  ) throws {
    let r = DirectorRig()
    let first = try #require(r.syn())
    r.tcp.fail(first.id, failure)
    #expect(r.tcp.dials.count == 2 && r.tcp.dials[1].id == first.id && r.tcp.dials[1].interface == en1)
    #expect(r.written.isEmpty && r.closed.isEmpty)
    r.tcp.connect(first.id, FakeStream())
    #expect(r.writtenPackets.last?.flags == .syn)
  }

  @Test func secondLinkFailureIsTerminal() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    r.tcp.fail(dial.id, .linkDown)
    r.tcp.fail(dial.id, .linkDown)
    #expect(r.tcp.dials.count == 2)
    #expect(r.writtenPackets.first?.icmpType == 3 && r.writtenPackets.first?.icmpCode == 0)
    #expect(r.closed == [dial.id])
  }

  @Test func secondTimeoutStaysSilent() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    r.tcp.fail(dial.id, .timeout)
    r.tcp.fail(dial.id, .timeout)
    #expect(r.tcp.dials.count == 2 && r.written.isEmpty && r.closed == [dial.id])
  }

  @Test func noRetryLinkMeansImmediateAnswer() throws {
    let r = DirectorRig()
    r.decision = .managed(link: en0, retry: nil, reason: .fillInOrder)
    let dial = try #require(r.syn())
    r.tcp.fail(dial.id, .linkDown)
    #expect(r.tcp.dials.count == 1 && r.writtenPackets.first?.icmpCode == 0 && r.closed == [dial.id])
    let quiet = try #require(r.syn(port: 5001))
    r.tcp.fail(quiet.id, .timeout)
    #expect(r.written.count == 1 && r.closed == [dial.id, quiet.id])
  }

  @Test func rejectionsAnswerLikeADirectConnection() throws {
    let r = DirectorRig()
    r.decision = .reject(.flowLimit, reason: .flowLimit)
    #expect(r.syn() == nil)
    #expect(r.writtenPackets.first?.flags == [.rst, .ack] && r.director.counters.flowLimitHits == 1)
    r.decision = .reject(.strictRuleUnavailable, reason: .strictRuleUnavailable)
    #expect(r.syn(port: 5002) == nil && r.writtenPackets.last?.flags == [.rst, .ack])
    r.decision = .reject(.noRoute, reason: .noRoute)
    #expect(r.syn(port: 5003) == nil && r.writtenPackets.last?.icmpCode == 0)
    #expect(r.director.counters.flowLimitHits == 1 && r.tcp.dials.isEmpty && r.closed.count == 3)
  }

  @Test func passThroughDialsTheInterfaceAndIsLeftAlone() throws {
    let r = DirectorRig()
    r.decision = .passThrough(interface: utun9, reason: .naturalRouteNotDefault)
    let out = FakeStream()
    let dial = try #require(r.syn())
    #expect(dial.interface == utun9 && dial.options.keepAlive == .seconds(60))
    r.director.captureStopped(.v4)
    #expect(!out.aborted && r.tcp.cancelled.isEmpty && r.closed.isEmpty)
    r.tcp.fail(dial.id, .linkDown)
    #expect(r.tcp.dials.count == 1 && r.writtenPackets.last?.icmpType == 3 && r.closed == [dial.id])
    #expect(try r.connect(port: 5001, outgoing: out).address.family == .v4 && !out.aborted)
  }

  @Test func unknownPeerOrSecondAcceptIsAborted() throws {
    let r = DirectorRig()
    let pool = try r.connect()
    let stranger = FakeStream()
    r.tcp.accept(stranger, from: Endpoint(.v4(0xC612_0009), 4444))
    #expect(stranger.aborted)
    let inbound = FakeStream()
    r.tcp.accept(inbound, from: pool)
    #expect(!inbound.aborted && inbound.watchingReadable)
    let again = FakeStream()
    r.tcp.accept(again, from: pool)
    #expect(again.aborted && r.director.counters.tcpFlows == 1)
  }

  /// Regression: the entry of a closed flow stays for `natEntryGrace` (the kernel's late RST to the pool
  /// endpoint must still reach the app); the first tick after the grace releases it.
  @Test func acceptTimeoutClosesTheFlow() throws {
    let r = DirectorRig()
    let dial = try #require(r.syn())
    let out = FakeStream()
    r.tcp.connect(dial.id, out)
    r.clock.advance(.seconds(9))
    r.director.tick(now: r.clock.now)
    #expect(!out.aborted && r.director.nat?.count == 1)
    r.clock.advance(.seconds(1))
    r.director.tick(now: r.clock.now)
    #expect(out.aborted && r.closed == [dial.id] && r.director.nat?.count == 1)
    r.director.tick(now: r.clock.now + Tuning.standard.natEntryGrace)
    #expect(r.director.nat?.count == 0)
  }

  @Test func fullTableAbortsTheStreamAndResets() throws {
    let r = DirectorRig(capacity: 0)
    let dial = try #require(r.syn())
    let out = FakeStream()
    r.tcp.connect(dial.id, out)
    #expect(out.aborted && r.writtenPackets.first?.flags == [.rst, .ack] && r.closed == [dial.id])
  }

  @Test func relayEndClosesTheFlow() throws {
    let r = DirectorRig()
    let (a, o) = try r.relay()
    a.feed(.end)
    o.feed(.end)
    #expect(a.closed && o.closed && r.closed.count == 1 && r.director.counters.tcpFlows == 0)
    #expect(r.director.nat?.count == 1)  // kept for `natEntryGrace` then released
    r.director.tick(now: r.clock.now + Tuning.standard.natEntryGrace)
    #expect(r.director.nat?.count == 0)
  }

  @Test func captureStopAbortsOnlyManagedFlowsOfTheFamily() throws {
    let r = DirectorRig()
    let (a, o) = try r.relay(port: 5000)
    r.decision = .passThrough(interface: utun9, reason: .naturalRouteNotDefault)
    let through = FakeStream()
    try r.connect(port: 5001, outgoing: through)
    r.decision = .managed(link: en0, retry: nil, reason: .fillInOrder)
    let dialing = try #require(r.syn(port: 5002))
    r.director.captureStopped(.v6)
    #expect(!a.isGone && !through.aborted)
    r.director.captureStopped(.v4)
    #expect(a.aborted && o.aborted && !through.aborted)
    #expect(r.tcp.cancelled == [dialing.id] && r.closed.count == 2 && r.director.counters.tcpFlows == 1)
  }

  @Test func lostLinkResetsItsFlowsAndTellsThePolicy() throws {
    let r = DirectorRig()
    let (a, o) = try r.relay(port: 5000)
    let moved = try #require(r.syn(port: 5001))
    r.tcp.fail(moved.id, .linkDown)  // now dialing through en1
    r.director.linksChanged([LinkState(id: en0), LinkState(id: en1)])
    r.director.linksChanged([LinkState(id: en1)])
    #expect(a.aborted && o.aborted && r.lostLinks == [en0])
    #expect(r.tcp.cancelled.isEmpty && r.tcp.dials.count == 3 && r.director.counters.tcpFlows == 1)
  }

  @Test func sessionEndedAbortsEverythingAndDropsTheTable() throws {
    let r = DirectorRig()
    let (a, o) = try r.relay(port: 5000)
    let dial = try #require(r.syn(port: 5001))
    r.director.sessionEnded()
    #expect(a.aborted && o.aborted && r.tcp.cancelled == [dial.id])
    #expect(r.director.nat == nil && r.closed.count == 2 && r.director.counters.tcpFlows == 0)
  }

  @Test func dialOptionsFollowTheLink() throws {
    let r = DirectorRig()
    #expect(try #require(r.syn(port: 5000)).options == DialOptions(timeout: .seconds(3), keepAlive: .seconds(60)))
    let expensive = LinkState(id: en1, isExpensive: true, rtt: .milliseconds(700))
    r.director.linksChanged([LinkState(id: en0, rtt: .milliseconds(10)), expensive])
    #expect(try #require(r.syn(port: 5001)).options.timeout == .seconds(1))
    r.decision = .managed(link: en1, retry: nil, reason: .fillInOrder)
    let through = try #require(r.syn(port: 5002)).options
    #expect(through == DialOptions(timeout: .milliseconds(2100), keepAlive: .seconds(120)))
    r.decision = .passThrough(interface: utun9, reason: .naturalRouteNotDefault)
    #expect(try #require(r.syn(port: 5003)).options.timeout == .seconds(3))
  }

  @Test func takeBytesCountsManagedRelaysOnly() throws {
    let r = DirectorRig()
    let (a, o) = try r.relay(port: 5000)
    o.feed(.data([1, 2, 3]))
    a.feed(.data([4]))
    r.decision = .passThrough(interface: utun9, reason: .naturalRouteNotDefault)
    let (_, po) = try r.relay(port: 5001)
    po.feed(.data([9]))
    let moved = r.director.takeBytes()
    #expect(moved.count == 1 && moved.values.first == ByteCounts(rx: 3, tx: 1))
    let again = r.director.takeBytes()  // every live managed relay, zero counts included
    #expect(again.count == 1 && again.values.first == ByteCounts(rx: 0, tx: 0))
  }
}
