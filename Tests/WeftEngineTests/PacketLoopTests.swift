import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// The loop over a fake adapter, backed by a director with its NAT table.
@EngineActor private final class LoopRig {
  let d = DirectorRig()
  let tun = FakeTun()
  let loop: PacketLoop

  init() {
    loop = PacketLoop(director: d.director)
  }

  /// Drains the adapter and returns what the loop wrote to it.
  func drain() throws -> [TP.Parsed] {
    loop.readable(via: tun, nat: try #require(d.director.nat))
    return tun.takeWritten()
  }

  /// Establishes a managed flow and returns its pool endpoint.
  func establish() throws -> Endpoint {
    try d.connect()
  }
}

/// The packet loop and its fast path.
@Suite @EngineActor struct PacketLoopTests {
  @Test func readsEverythingQueuedInOneGo() throws {
    let r = LoopRig()
    r.tun.inject(
      TP.tcp(from: app, to: remote, flags: .syn, seq: 1000),
      TP.tcp(from: app, to: remote, flags: [.ack], seq: 5, ack: 6, payload: [1]),
      TP.raw(from: app.address, to: remote.address, proto: 47, payload: [0, 0]))
    let written = try r.drain()
    #expect(r.d.tcp.dials.count == 1 && written.count == 2 && r.d.written.isEmpty)
    #expect(written.first?.flags == [.rst] && written.last?.icmpType == 3)  // ACK answered with bare RST
    #expect(r.loop.counters.unsupportedProtocol == 1 && r.loop.counters.malformedPackets == 0)
    #expect(r.loop.counters.loopDrops == 0 && r.loop.droppedDatagrams == 0)
  }

  @Test func establishedFlowIsRewrittenBothWays() throws {
    let r = LoopRig()
    let pool = try r.establish()
    r.tun.inject(
      TP.tcp(from: app, to: remote, flags: [.ack, .psh], seq: 1001, ack: 1, payload: [1, 2]),
      TP.tcp(from: DirectorRig.listener, to: pool, flags: [.ack], seq: 1, ack: 1003, payload: [9]))
    let written = try r.drain()
    #expect(written.count == 2)
    let out = try #require(written.first)
    let back = try #require(written.last)
    #expect(out.sourceEndpoint == pool && out.destinationEndpoint == DirectorRig.listener && out.checksumsValid)
    #expect(back.sourceEndpoint == remote && back.destinationEndpoint == app && back.checksumsValid)
    #expect(r.loop.counters == EngineCounters())
  }

  @Test func countsMalformedAndLoopGuardAndIgnoresTheRest() throws {
    let r = LoopRig()
    var fragment = TP.tcp(from: app, to: remote, flags: .syn)
    fragment[7] = 1  // fragment offset 1: dropped in the MVP, not an error
    let foreign = Endpoint(.v4(0x0A00_0001), 1)
    let networkAddress = Endpoint(plan.network4.address, 5)
    r.tun.inject(
      [0x45],
      TP.tcp(from: foreign, to: Endpoint(.v4(0xC612_0002), 80), flags: .syn),
      TP.tcp(from: networkAddress, to: Endpoint(app.address, 80), flags: .syn),
      fragment,
      TP.raw(from: app.address, to: remote.address, proto: 1, payload: [3, 1, 0, 0, 0, 0, 0, 0]))
    #expect(try r.drain().isEmpty && r.d.tcp.dials.isEmpty)
    #expect(r.loop.counters.malformedPackets == 1 && r.loop.counters.loopDrops == 2)
    #expect(r.loop.counters.unsupportedProtocol == 0 && r.loop.droppedDatagrams == 0)
  }

  @Test func datagramsAreDroppedUntilHandled() throws {
    let r = LoopRig()
    let dns = Endpoint(.v4(0x0808_0808), 53)
    let packets = [
      TP.udp(from: app, to: dns, payload: [1, 2]),
      TP.echoRequest(from: app.address, to: remote.address, identifier: 77, sequence: 5, payload: [3]),
    ]
    r.tun.inject(packets[0], packets[1])
    #expect(try r.drain().isEmpty && r.loop.droppedDatagrams == 2)

    var datagrams: [(UdpDatagram, [UInt8])] = []
    var echoes: [(EchoRequest, [UInt8])] = []
    r.loop.onUdp = { datagram, buffer in datagrams.append((datagram, Array(buffer[datagram.payload]))) }
    r.loop.onEcho = { echo, buffer in echoes.append((echo, Array(buffer[echo.payload]))) }
    r.tun.inject(packets[0], packets[1])
    #expect(try r.drain().isEmpty && r.loop.droppedDatagrams == 2)
    #expect(datagrams.map(\.0.source) == [app] && datagrams.map(\.0.destination) == [dns])
    #expect(datagrams.map(\.1) == [[1, 2]])
    #expect(echoes.map(\.0.identifier) == [77] && echoes.map(\.0.sequence) == [5] && echoes.map(\.1) == [[3]])
  }
}
