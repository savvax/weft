import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// The echo relay over fakes: a routing table tests may change and what it wrote to the adapter.
@EngineActor final class EchoRig {
  let datagrams = FakeDatagrams()
  let clock = FakeClock()
  var table = RoutingTable(physicalRoutes)
  var written: [[UInt8]] = []
  lazy var echo = IcmpEcho(
    datagrams: datagrams, table: { [unowned self] in self.table },
    writeToTun: { [unowned self] packet, length in self.written.append(Array(packet[0..<length])) },
    now: { [unowned self] in self.clock.now })

  var writtenPackets: [TP.Parsed] { written.compactMap(TP.parse) }

  /// An echo request from `from`, handed over as the loop does: the data follows the IP and ICMP headers.
  func ping(
    from: IPAddress = app.address, to: IPAddress = remote.address, identifier: UInt16, sequence: UInt16,
    _ payload: [UInt8] = [1, 2]
  ) {
    let packet = TP.echoRequest(
      from: from, to: to, identifier: identifier, sequence: sequence, payload: payload)
    let header = from.family == .v4 ? 20 : 40
    echo.request(
      EchoRequest(
        source: from, destination: to, identifier: identifier, sequence: sequence,
        payload: header + 8..<packet.count),
      in: packet)
  }

  /// The echo reply to the first request sent through socket `i`, with the type set and whatever
  /// identifier and sequence the message carries.
  func replyMessage(socket i: Int = 0) throws -> [UInt8] {
    var reply = try #require(datagrams.sockets[i].sent.first?.payload)
    reply[0] = datagrams.sockets[i].family == .v6 ? 129 : 0
    return reply
  }
}

/// ICMP echo on the relay alone.
@Suite @EngineActor struct IcmpEchoTests {
  /// macOS may rewrite the identifier of an unprivileged echo socket's messages; the reply still reaches
  /// the app with the identifier it used, and the request is then forgotten.
  @Test func rewrittenIdentifierStillReachesTheApp() throws {
    let r = EchoRig()
    r.ping(identifier: 77, sequence: 5)
    let s = try #require(r.datagrams.sockets.first)
    #expect(s.kind == .icmpEcho && s.interface == en0)
    var reply = try r.replyMessage()
    reply[4] = 0x12
    reply[5] = 0x34
    s.deliver(reply, from: Endpoint(remote.address, 0))
    let p = try #require(r.writtenPackets.first)
    #expect(p.proto == 1 && p.icmpType == 0 && p.checksumsValid)
    #expect(p.source == remote.address && p.destination == app.address)
    #expect(p.payload == [0, 77, 0, 5, 1, 2])
    s.deliver(reply, from: Endpoint(remote.address, 0))
    #expect(r.written.count == 1)
  }

  /// The fallback matches destination and sequence: another sequence, or another destination, is not ours.
  @Test func replyWithoutOutstandingRequestIsDropped() throws {
    let r = EchoRig()
    r.ping(identifier: 77, sequence: 5)
    let s = try #require(r.datagrams.sockets.first)
    var other = try r.replyMessage()
    other[6] = 0
    other[7] = 6
    s.deliver(other, from: Endpoint(remote.address, 0))
    s.deliver(try r.replyMessage(), from: Endpoint(.v4(0x0909_0909), 0))
    #expect(r.written.isEmpty)
  }

  @Test func outstandingRequestsExpireAfterTenSeconds() throws {
    let r = EchoRig()
    r.ping(identifier: 77, sequence: 5)
    r.clock.advance(.seconds(9))
    r.echo.tick(now: r.clock.now)
    r.datagrams.sockets[0].deliver(try r.replyMessage(), from: Endpoint(remote.address, 0))
    #expect(r.written.count == 1)
    r.ping(identifier: 78, sequence: 6)
    r.clock.advance(.seconds(10))
    r.echo.tick(now: r.clock.now)
    r.datagrams.sockets[0].deliver(try r.replyMessage(), from: Endpoint(remote.address, 0))
    #expect(r.written.count == 1)
  }

  /// RFC 792 section 4: type 8, code 0, our checksum, Weft's identifier, the app's sequence and data, sent to port 0.
  /// Not the app's identifier: the kernel also gives the real reply to the app's own echo socket, and `ping`
  /// printed every reply twice on a real Mac. The reply to the app carries the app's identifier again.
  @Test func requestMessageCarriesWeftsIdentifierAndTheAppsSequenceAndData() throws {
    let r = EchoRig()
    r.ping(identifier: 0x1234, sequence: 0x5678, [9, 8, 7, 6, 5])  // odd length: the loose last byte
    let sent = try #require(r.datagrams.sockets.first?.sent.first)
    #expect(sent.to == Endpoint(remote.address, 0))
    #expect(Array(sent.payload.prefix(2)) == [8, 0] && Array(sent.payload.dropFirst(6).prefix(2)) == [0x56, 0x78])
    #expect(Array(sent.payload.dropFirst(4).prefix(2)) != [0x12, 0x34])
    r.datagrams.sockets[0].deliver(try r.replyMessage(), from: Endpoint(remote.address, 0))
    let back = try #require(r.writtenPackets.first)
    #expect(back.icmpType == 0 && back.checksumsValid)
    #expect(Array(back.payload.prefix(2)) == [0x12, 0x34])
    #expect(Array(sent.payload.suffix(5)) == [9, 8, 7, 6, 5])
    #expect(TP.checksum(sent.payload) == 0)
  }

  /// RFC 4443 section 4.1: type 128, code 0, checksum 0 for the kernel to fill; the socket is the family's own.
  @Test func ipv6LeavesTheChecksumToTheKernel() throws {
    let r = EchoRig()
    r.table = RoutingTable(physicalRoutes + [route("::/0", en0)])
    let far = try #require(IPAddress("2001:db8::1"))
    r.ping(from: plan.local6, to: far, identifier: 77, sequence: 5)
    let s = try #require(r.datagrams.sockets.first)
    #expect(s.family == .v6 && s.interface == en0)
    let request = try Array(#require(s.sent.first).payload.prefix(8))
    #expect(Array(request.prefix(4)) == [128, 0, 0, 0] && Array(request.suffix(2)) == [0, 5])
    s.deliver(try r.replyMessage(), from: Endpoint(far, 0))
    let p = try #require(r.writtenPackets.first)
    #expect(p.proto == 58 && p.icmpType == 129 && p.checksumsValid)
    #expect(p.source == far && p.destination == plan.local6 && p.payload == [0, 77, 0, 5, 1, 2])
  }

  @Test func oneSocketPerInterfaceKeptAcrossRequests() {
    let r = EchoRig()
    r.table = RoutingTable(physicalRoutes + [route("10.8.0.0/24", utun9)])
    r.ping(identifier: 1, sequence: 1)
    r.ping(to: .v4(0x0A08_0001), identifier: 2, sequence: 2)
    r.ping(identifier: 3, sequence: 3)
    #expect(r.datagrams.sockets.map(\.interface) == [en0, utun9])
    #expect(r.datagrams.sockets[0].sent.count == 2)
  }

  @Test func noRouteNoSocket() {
    let r = EchoRig()
    r.table = RoutingTable([])
    r.ping(identifier: 77, sequence: 5)
    #expect(r.datagrams.sockets.isEmpty)
  }

  @Test func endedSessionClosesSocketsAndForgetsRequests() throws {
    let r = EchoRig()
    r.ping(identifier: 77, sequence: 5)
    let s = try #require(r.datagrams.sockets.first)
    r.echo.sessionEnded()
    #expect(s.closed)
    s.deliver(try r.replyMessage(), from: Endpoint(remote.address, 0))
    #expect(r.written.isEmpty)
  }
}
