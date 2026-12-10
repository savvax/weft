import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Moving a flow once its site is known, through the engine. The site is bound to Wi-Fi by a domain rule
/// "example.com only through en1": the first flow that names it is transferred there, and so is a later flow
/// to another address of the site that the address alone put on Ethernet.
@Suite @EngineActor struct SilentTransferTests {
  /// 93.185.216.35: another /24 of the site, so a flow decided by address alone has its own key.
  let other = Endpoint(.v4(0x5DB9_D823), 443)
  let hello = clientHello("www.example.com")
  /// What a transfer is logged as: the original request, moved to the site's link.
  let movedDecision = Decision.managed(link: en1, retry: nil, reason: .affinity)

  func log(_ h: Harness) -> [DecisionRecord] {
    h.engine.handle(.fetchDecisionLog)
    return h.snapshots.last?.decisionLog ?? []
  }

  /// The harness with the rule, and a first flow to `remote` whose ClientHello was re-dialled through en1:
  /// the site follows Wi-Fi from now on.
  func siteOnWifi() throws -> Harness {
    let h = Harness()
    h.engine.handle(.addRule(Rule(id: 1, match: .domain(suffix: "example.com"), action: .only(linkName: "en1"))))
    h.capture()
    let (a, o) = try #require(h.establish())
    let first = try #require(h.tcp.dials.first)
    a.feed(.data(hello))
    let transfer = try #require(h.tcp.dials.last)
    #expect(h.tcp.dials.count == 2 && transfer.id == first.id && transfer.interface == en1)
    #expect(transfer.destination == remote && transfer.options.timeout == .seconds(3))
    // Held: nothing left on en0, the app is not read; the server may still speak.
    #expect(o.received.isEmpty && !a.watchingReadable && o.watchingReadable)
    let moved = FakeStream()
    h.tcp.connect(transfer.id, moved)
    #expect(moved.received == hello && o.aborted && a.watchingReadable)
    #expect(log(h).filter { $0.decision == movedDecision }.map(\.flow) == [request(first)])
    return h
  }

  func request(_ dial: FakeTcp.Dial, from source: Endpoint = app) -> FlowRequest {
    FlowRequest(id: dial.id, transport: .tcp, source: source, destination: dial.destination)
  }

  /// A flow from port 50 001 to the site's other address: decided by address alone, so through en0.
  func flowByAddress(_ h: Harness) throws -> (app: FakeStream, out: FakeStream, dial: FakeTcp.Dial) {
    let dials = h.tcp.dials.count
    let (a, o) = try #require(h.establish(from: Endpoint(app.address, 50_001), to: other))
    let dial = try #require(h.tcp.dials.last)
    #expect(h.tcp.dials.count == dials + 1 && dial.interface == en0)
    return (a, o, dial)
  }

  /// The transfer: the ClientHello is held, the flow is re-dialled through the site's link under its own
  /// id with the options of any dial (rtt of en1 -> 1 s), and the held bytes leave on the new connection.
  @Test func laterAddressMovesToTheSiteLink() throws {
    let h = try siteOnWifi()
    h.probe.finish(en1, .success(rtt: .milliseconds(10)))
    let (a, o, dial) = try flowByAddress(h)
    a.feed(.data(hello))
    let transfer = try #require(h.tcp.dials.last)
    #expect(h.tcp.dials.count == 4 && transfer.id == dial.id && transfer.interface == en1)
    #expect(transfer.destination == other && transfer.options.timeout == .seconds(1))
    #expect(o.received.isEmpty && !a.watchingReadable && o.watchingReadable)
    a.feed(.data([9]))  // paused while the transfer dials
    #expect(o.received.isEmpty)
    let moved = FakeStream()
    h.tcp.connect(transfer.id, moved)
    #expect(moved.received == hello + [9] && o.aborted && a.watchingReadable)
    moved.feed(.data([8]))
    #expect(a.received == [8])
    #expect(
      log(h).filter { $0.decision == movedDecision }.map(\.flow)
        == [request(h.tcp.dials[0]), request(dial, from: Endpoint(app.address, 50_001))])
    // The policy moved the flow: the next connection to the address follows the site's link at once.
    _ = try #require(h.establish(from: Endpoint(app.address, 50_002), to: other))
    #expect(h.tcp.dials.last?.interface == en1)
  }

  /// On failure the original connection stays and the held bytes go out on it.
  @Test(arguments: [DialFailure.refused, .timeout])
  func failedTransferKeepsTheOriginal(failure: DialFailure) throws {
    let h = try siteOnWifi()
    let (a, o, _) = try flowByAddress(h)
    a.feed(.data(hello))
    let transfer = try #require(h.tcp.dials.last)
    h.tcp.fail(transfer.id, failure)
    #expect(o.received == hello && a.watchingReadable && h.tcp.dials.count == 4)
    #expect(log(h).filter { $0.decision == movedDecision }.map(\.flow) == [request(h.tcp.dials[0])])
    a.feed(.data([9]))
    #expect(o.received == hello + [9])
    o.feed(.data([8]))
    #expect(a.received == [8])
  }

  /// A server that speaks first rules the transfer out: the first segment goes out where the flow is.
  @Test func serverSpeakingFirstRulesTheTransferOut() throws {
    let h = try siteOnWifi()
    let (a, o, _) = try flowByAddress(h)
    o.feed(.data([7]))
    #expect(a.received == [7])
    a.feed(.data(hello))
    #expect(o.received == hello && h.tcp.dials.count == 3)
  }

  /// A server byte that reaches the app while the transfer dials abandons it: the held chunk is released
  /// on the original, and the connection that arrives anyway is dropped.
  @Test func serverByteDuringTheDialAbandonsTheTransfer() throws {
    let h = try siteOnWifi()
    let (a, o, _) = try flowByAddress(h)
    a.feed(.data(hello))
    let transfer = try #require(h.tcp.dials.last)
    o.feed(.data([7]))
    #expect(a.received == [7] && o.received == hello && a.watchingReadable)
    let late = FakeStream()
    h.tcp.connect(transfer.id, late)
    #expect(late.aborted && late.received.isEmpty)
    a.feed(.data([9]))
    #expect(o.received == hello + [9])
    #expect(log(h).filter { $0.decision == movedDecision }.map(\.flow) == [request(h.tcp.dials[0])])
  }

  /// The setting switched off: the site is learned, nothing is re-dialled.
  @Test func settingOffLearnsTheSiteOnly() throws {
    var settings = Settings()
    settings.silentTransfer = false
    let h = Harness()
    h.engine.handle(.updateSettings(settings))
    h.engine.handle(.addRule(Rule(id: 1, match: .domain(suffix: "example.com"), action: .only(linkName: "en1"))))
    h.capture()
    let (a, o) = try #require(h.establish())
    a.feed(.data(hello))
    #expect(o.received == hello && h.tcp.dials.count == 1 && a.watchingReadable)
    let (a2, o2) = try #require(h.establish(from: Endpoint(app.address, 50_001)))
    a2.feed(.data(hello))
    #expect(o2.received == hello && h.tcp.dials.count == 2)
    #expect(log(h).filter { $0.flow.destination == remote }.map(\.site) == [nil, "www.example.com"])
    #expect(log(h).filter { $0.decision == movedDecision }.isEmpty)
  }

  /// The flow ends while the transfer dials (a server reset reaches the app, which is still read): the dial
  /// is cancelled and its connection dropped.
  @Test func resetDuringTheDialCancelsTheTransfer() throws {
    let h = try siteOnWifi()
    let (a, o, _) = try flowByAddress(h)
    a.feed(.data(hello))
    let transfer = try #require(h.tcp.dials.last)
    o.feed(.reset)
    #expect(a.aborted && o.closed && h.tcp.cancelled == [transfer.id])
    let late = FakeStream()
    h.tcp.connect(transfer.id, late)
    #expect(late.aborted)
  }
}
