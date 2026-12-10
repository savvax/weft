import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

private func u16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }

private func u32(_ value: UInt32) -> [UInt8] { u16(Int(value >> 16)) + u16(Int(value & 0xFFFF)) }

/// Splits a UDP packet of `TestPackets` into IP fragments the way a stack does: data in 8-byte units that
/// fit `mtu`, MF (IPv6: M) on all but the last. Independent of WeftCore's fragmenter, so a shared bug
/// cannot hide.
func fragments(of packet: [UInt8], mtu: Int, identification: UInt32) -> [[UInt8]] {
  let v6 = packet[0] >> 4 == 6
  let header = v6 ? 40 : 20
  let step = (mtu - header - (v6 ? 8 : 0)) / 8 * 8
  let data = Array(packet[header...])
  var out: [[UInt8]] = []
  var offset = 0
  repeat {
    let end = min(offset + step, data.count)
    let more = end < data.count
    var p = Array(packet[0..<header])
    if v6 {
      p[6] = 44
      p.replaceSubrange(4..<6, with: u16(8 + end - offset))
      p += [17, 0] + u16((offset / 8) << 3 | (more ? 1 : 0)) + u32(identification)
    } else {
      p.replaceSubrange(2..<4, with: u16(header + end - offset))
      p.replaceSubrange(4..<6, with: u16(Int(identification & 0xFFFF)))
      p.replaceSubrange(6..<8, with: u16(0x4000 | (more ? 0x2000 : 0) | offset / 8))
      p.replaceSubrange(10..<12, with: [0, 0])
      let c = TP.checksum(p)
      p.replaceSubrange(10..<12, with: [UInt8(c >> 8), UInt8(c & 0xFF)])
    }
    out.append(p + Array(data[offset..<end]))
    offset = end
  } while offset < data.count
  return out
}

/// What the app's stack rebuilds from `fragments`: the first packet they complete, nil when they never do.
func reassembled(_ fragments: [[UInt8]]) -> TP.Parsed? {
  var reassembler = Reassembler(tuning: .standard)
  for fragment in fragments {
    if let whole = reassembler.add(fragment[...], now: .zero) { return TP.parse(whole) }
  }
  return nil
}

/// Large datagrams through the engine: an app datagram larger than the adapter MTU arrives in
/// fragments and reaches the session socket whole; a reply that does not fit leaves as fragments.
@Suite @EngineActor struct LargeDatagramTests {
  let session = Endpoint(plan.local4, 5353)
  let dns = Endpoint(.v4(0x0808_0808), 53)
  let session6 = Endpoint(plan.local6, 5353)
  let dns6 = Endpoint(.v6(0x2001_4860_4860_0000_0000_0000_0000_8888), 53)

  func payload(_ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) } }

  /// Injects packets one by one, as the device queues them.
  func inject(_ h: Harness, _ packets: [[UInt8]]) {
    for packet in packets { h.tun.inject(packet) }
  }

  /// 4 000 bytes in three IPv4 fragments, and the largest datagram in 48, reach the socket whole.
  @Test(arguments: [4000, 65_507])
  func fragmentedDatagramReachesTheSocketWhole(size: Int) throws {
    let h = Harness()
    h.capture()
    let data = payload(size)
    let parts = fragments(of: TP.udp(from: session, to: dns, payload: data), mtu: 1400, identification: 0x1234)
    #expect(parts.count == (size == 4000 ? 3 : 48))
    inject(h, parts)
    let s = try #require(h.datagrams.sockets.first)
    #expect(s.sent.map(\.payload) == [data] && s.sent.map(\.to) == [dns])
    #expect(h.engine.snapshot.counters.malformedPackets == 0)
  }

  /// IPv6: the Fragment header right behind the fixed header is reassembled the same way.
  @Test func ipv6FragmentsAreReassembledToo() throws {
    let h = Harness()
    h.routes.set(RoutingTable(physicalRoutes + [route("::/0", en0)]))
    h.capture()
    let data = payload(4000)
    let parts = fragments(of: TP.udp(from: session6, to: dns6, payload: data), mtu: 1400, identification: 7)
    #expect(parts.count == 3 && parts.allSatisfy { $0[6] == 44 })
    inject(h, parts)
    let s = try #require(h.datagrams.sockets.first)
    #expect(s.family == .v6 && s.sent.map(\.payload) == [data])
  }

  /// Fragments out of order complete the datagram as well; one that never completes disappears, and its
  /// remains expire on the tick.
  @Test func outOfOrderCompletesAndIncompleteExpires() throws {
    let h = Harness()
    h.capture()
    let parts = fragments(
      of: TP.udp(from: session, to: dns, payload: [UInt8](repeating: 1, count: 4000)), mtu: 1400, identification: 5)
    inject(h, [parts[2], parts[0]])
    #expect(h.datagrams.sockets.isEmpty)
    inject(h, [parts[1]])
    let s = try #require(h.datagrams.sockets.first)
    #expect(s.sent.map(\.payload.count) == [4000])

    let h2 = Harness()
    h2.capture()
    let late = fragments(
      of: TP.udp(from: session, to: dns, payload: [UInt8](repeating: 2, count: 4000)), mtu: 1400, identification: 6)
    inject(h2, [late[0], late[1]])
    h2.tick(31)
    inject(h2, [late[2]])
    #expect(h2.datagrams.sockets.isEmpty)
  }

  /// To the app: a 4 000-byte reply with MTU 1 500 leaves as three fragments of at most 1 500 bytes, each
  /// with a valid IP header checksum, that reassemble into the reply with a valid UDP checksum; the largest
  /// one as 45.
  @Test(arguments: [4000, 65_507])
  func oversizedReplyLeavesAsFragments(size: Int) throws {
    let h = Harness()
    h.capture()
    h.tun.inject(TP.udp(from: session, to: dns, payload: [1]))
    let s = try #require(h.datagrams.sockets.first)
    let data = payload(size)
    s.deliver(data, from: dns)
    let parts = h.tun.written
    #expect(parts.count == (size == 4000 ? 3 : 45))
    #expect(parts.allSatisfy { $0.count <= 1500 && TP.checksum(Array($0[0..<20])) == 0 })
    let whole = try #require(reassembled(parts))
    #expect(whole.checksumsValid && whole.payload == data)
    #expect(whole.proto == 17 && whole.sourceEndpoint == dns && whole.destinationEndpoint == session)
    // Every fragmented reply has its own identification; a small one still goes as one packet.
    h.tun.written = []
    s.deliver(data, from: dns)
    let again = h.tun.written
    #expect(again.count == parts.count && Array(again[0][4..<6]) != Array(parts[0][4..<6]))
    h.tun.written = []
    s.deliver([3], from: dns)
    #expect(h.tun.written.count == 1)
  }

  /// IPv6 replies too: Fragment header, 8-byte units, one identification per reply.
  @Test func ipv6ReplyLeavesAsFragments() throws {
    let h = Harness()
    h.routes.set(RoutingTable(physicalRoutes + [route("::/0", en0)]))
    h.capture()
    h.tun.inject(TP.udp(from: session6, to: dns6, payload: [1]))
    let s = try #require(h.datagrams.sockets.first)
    let data = payload(4000)
    s.deliver(data, from: dns6)
    let parts = h.tun.written
    #expect(parts.count == 3 && parts.allSatisfy { $0.count <= 1500 && $0[6] == 44 })
    #expect(Set(parts.map { Array($0[44..<48]) }).count == 1)
    let whole = try #require(reassembled(parts))
    #expect(whole.checksumsValid && whole.payload == data && whole.sourceEndpoint == dns6)
  }
}
