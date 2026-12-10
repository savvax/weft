import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

private func u16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }

private func u24(_ value: Int) -> [UInt8] { [UInt8(value >> 16 & 0xFF)] + u16(value) }

/// A TLS record with a ClientHello naming `host` (RFC 8446 section 4.1.2, RFC 6066 section 3), as a browser's first bytes.
func clientHello(_ host: String) -> [UInt8] {
  let name = Array(host.utf8)
  let entry = [0] + u16(name.count) + name
  let list = u16(entry.count) + entry
  let extensions = u16(0) + u16(list.count) + list
  var hello: [UInt8] = [0x03, 0x03] + [UInt8](repeating: 0x11, count: 32)
  hello += [4, 1, 2, 3, 4]  // session id
  hello += u16(2) + [0x13, 0x01]  // one cipher suite
  hello += [1, 0]  // compression methods
  hello += u16(extensions.count) + extensions
  let handshake = [1] + u24(hello.count) + hello
  return [22] + u16(0x0303) + u16(handshake.count) + handshake
}

/// Site naming through the engine: the first segment of a relayed flow names the site. Nothing changes for
/// that flow; the name shows in the decision log of the flows that follow, which follow the site's link.
@Suite @EngineActor struct SiteNameTests {
  /// The decision log as the app fetches it.
  func log(_ h: Harness) -> [DecisionRecord] {
    h.engine.handle(.fetchDecisionLog)
    return h.snapshots.last?.decisionLog ?? []
  }

  /// Establishes a flow from `port` to `remote` and returns its streams.
  func flow(_ h: Harness, port: UInt16) throws -> (app: FakeStream, out: FakeStream) {
    try #require(h.establish(from: Endpoint(app.address, port)))
  }

  @Test(arguments: [443, 80]) func firstSegmentNamesTheSiteForLaterFlows(port: UInt16) throws {
    let h = Harness()
    h.capture()
    let first = try flow(h, port: 50_000)
    let request =
      port == 443 ? clientHello("WWW.Example.COM") : Array("GET / HTTP/1.1\r\nHost: www.example.com\r\n\r\n".utf8)
    first.app.feed(.data(request))
    #expect(first.out.received == request)  // nothing is changed, nothing held
    #expect(h.tcp.dials.count == 1)

    let second = try flow(h, port: 50_001)
    #expect(second.out.received.isEmpty && h.tcp.dials.count == 2)
    let records = log(h).filter { $0.flow.destination == remote }
    #expect(records.map(\.site) == [nil, "www.example.com"])
    #expect(records.last?.decision == .managed(link: en0, retry: en1, reason: .affinity))
  }

  /// Switched off in the settings, the first segment is not looked at at all.
  @Test func settingOffReadsNothing() throws {
    var settings = Settings()
    settings.readSiteNames = false
    let h = Harness()
    h.engine.handle(.updateSettings(settings))
    h.capture()
    let first = try flow(h, port: 50_000)
    first.app.feed(.data(clientHello("www.example.com")))
    #expect(first.out.received == Array(clientHello("www.example.com")))
    _ = try flow(h, port: 50_001)
    #expect(log(h).filter { $0.flow.destination == remote }.map(\.site) == [nil, nil])
  }

  /// Switched on after a flow began, the setting counts at the moment the first segment comes.
  @Test func settingIsReadWhenTheFirstSegmentComes() throws {
    var settings = Settings()
    settings.readSiteNames = false
    let h = Harness()
    h.engine.handle(.updateSettings(settings))
    h.capture()
    let first = try flow(h, port: 50_000)
    settings.readSiteNames = true
    h.engine.handle(.updateSettings(settings))
    first.app.feed(.data(clientHello("www.example.com")))
    _ = try flow(h, port: 50_001)
    #expect(log(h).filter { $0.flow.destination == remote }.map(\.site) == [nil, "www.example.com"])
  }

  /// Only the first chunk is looked at: a name in a later one is not read.
  @Test func laterSegmentsAreNotRead() throws {
    let h = Harness()
    h.capture()
    let first = try flow(h, port: 50_000)
    first.app.feed(.data([0x16, 0x03, 0x01, 0x00, 0x00]))  // a truncated record: no name
    first.app.feed(.data(clientHello("www.example.com")))
    #expect(first.out.received.count == 5 + clientHello("www.example.com").count)
    _ = try flow(h, port: 50_001)
    #expect(log(h).filter { $0.flow.destination == remote }.map(\.site) == [nil, nil])
  }
}
