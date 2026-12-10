import Testing
import WeftCore
import WeftFakes
import WeftShared

/// Splits a whole packet from `TestPackets` into IP fragments the way a stack does: data of at most
/// `mtu` minus the headers, in 8-byte units, MF (IPv6: M) on all but the last. Independent of WeftCore's
/// fragmenter, so a shared bug cannot hide. The IPv4 header keeps DF and its identification as the
/// original had them (0x1234 from `TestPackets`).
func fragments(of packet: [UInt8], mtu: Int, identification: UInt32) -> [[UInt8]] {
  let v6 = packet[0] >> 4 == 6
  let header = v6 ? 40 : 20
  let fragmentHeader = v6 ? 8 : 0
  let step = (mtu - header - fragmentHeader) / 8 * 8
  let data = Array(packet[header...])
  var out: [[UInt8]] = []
  var offset = 0
  while offset < data.count {
    let end = min(offset + step, data.count)
    var p = Array(packet[0..<header])
    if v6 {
      p[6] = 44
      put16(&p, 4, UInt16(fragmentHeader + end - offset))
      p += [17, 0, 0, 0, 0, 0, 0, 0]
      put16(&p, 42, UInt16(offset / 8) << 3 | (end < data.count ? 1 : 0))
      put32(&p, 44, identification)
    } else {
      put16(&p, 2, UInt16(header + end - offset))
      put16(&p, 4, UInt16(truncatingIfNeeded: identification))
      put16(&p, 6, 0x4000 | (end < data.count ? 0x2000 : 0) | UInt16(offset / 8))
      fixChecksum(&p)
    }
    out.append(p + Array(data[offset..<end]))
    offset = end
  }
  return out
}

func put16(_ p: inout [UInt8], _ at: Int, _ value: UInt16) {
  p[at] = UInt8(value >> 8)
  p[at + 1] = UInt8(value & 0xFF)
}

func put32(_ p: inout [UInt8], _ at: Int, _ value: UInt32) {
  put16(&p, at, UInt16(value >> 16))
  put16(&p, at + 2, UInt16(truncatingIfNeeded: value))
}

func get16(_ p: [UInt8], _ at: Int) -> UInt16 { UInt16(p[at]) << 8 | UInt16(p[at + 1]) }

func fixChecksum(_ p: inout [UInt8]) {
  let c = TP.checksum(Array(p[0..<20]))
  p[10] = UInt8(c >> 8)
  p[11] = UInt8(c & 0xFF)
}

/// Test-only LCG, as in `PacketFuzzTests`: deterministic, no randomness in shipped code.
struct TestLCG {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11
  }
  mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
  mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }

  /// A deterministic permutation of `0..<count`.
  mutating func shuffled(_ count: Int) -> [Int] {
    var order = Array(0..<count)
    for i in stride(from: count - 1, through: 1, by: -1) { order.swapAt(i, below(i + 1)) }
    return order
  }
}

func deterministicPayload(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
}

/// Reassembly of app-bound fragments.
@Suite struct ReassemblerTests {
  /// Feeds the fragments in the given order and returns the one packet that comes out, if any.
  func reassemble(_ fragments: [[UInt8]], order: [Int]) -> [UInt8]? {
    var r = Reassembler(tuning: .standard)
    var out: [UInt8]?
    for i in order {
      if let packet = r.add(fragments[i][...], now: .zero) { out = packet }
    }
    return out
  }

  /// In order, reverse order and shuffled: the original packet, byte for byte (IPv4 and IPv6).
  @Test(arguments: [false, true], [3000, 65_000]) func rebuildsTheOriginalInAnyOrder(v6: Bool, size: Int) {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let packet = TP.udp(from: remote, to: app, payload: deterministicPayload(size))
    let step = v6 ? 1232 : 1480
    let pieces = fragments(of: packet, mtu: v6 ? 1280 : 1500, identification: 0x1234)
    #expect(pieces.count == (size + 8 + step - 1) / step)
    var rng = TestLCG(state: 7)
    for order in [Array(pieces.indices), Array(pieces.indices.reversed()), rng.shuffled(pieces.count)] {
      #expect(reassemble(pieces, order: order) == packet)
    }
  }

  /// RFC 5722 for IPv6, the same for IPv4: an overlap or a conflicting duplicate drops the whole datagram,
  /// which then has a hole; a repeated fragment is ignored; a full retransmission still reassembles.
  @Test(arguments: [false, true]) func overlapDropsTheDatagram(v6: Bool) {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let packet = TP.udp(from: remote, to: app, payload: deterministicPayload(3000))
    let f = fragments(of: packet, mtu: v6 ? 1280 : 1500, identification: 0x1234)

    var lower = f[1]  // the second fragment five units (40 bytes) lower: it overlaps the first
    let units = (v6 ? 1232 : 1480) / 8 - 5
    if v6 {
      put16(&lower, 42, UInt16(units) << 3 | 1)
    } else {
      put16(&lower, 6, 0x4000 | 0x2000 | UInt16(units))
      fixChecksum(&lower)
    }
    var r = Reassembler(tuning: .standard)
    #expect(r.add(f[0][...], now: .zero) == nil)
    #expect(r.add(f[0][...], now: .zero) == nil)  // repeated: ignored
    #expect(r.add(lower[...], now: .zero) == nil)
    #expect(r.add(f[1][...], now: .zero) == nil)  // the datagram was dropped: a hole at 0 remains
    #expect(r.add(f[2][...], now: .zero) == nil)
    #expect(r.add(f[0][...], now: .zero) == packet)

    var changed = f[0]  // same offset, other bytes: the datagram goes as well
    changed[changed.count - 1] ^= 0xFF
    var q = Reassembler(tuning: .standard)
    #expect(q.add(f[0][...], now: .zero) == nil)
    #expect(q.add(changed[...], now: .zero) == nil)
    #expect(q.add(f[1][...], now: .zero) == nil)
    #expect(q.add(f[2][...], now: .zero) == nil)
  }

  /// A review finding: an atomic IPv6 fragment whose Fragment header names another Fragment header came out
  /// "reassembled" with Next Header 44, went back into the reassembler, and so on: nested headers made an
  /// unbounded recursion on the engine queue. Such a packet is refused.
  @Test func nestedIPv6FragmentHeaderIsRefused() {
    let packet = TP.udp(from: remote6, to: app6, payload: deterministicPayload(64))
    var outer = Array(packet[0..<40])
    outer[6] = 44
    let inner: [UInt8] = [17, 0, 0, 0, 0, 0, 0, 1] + Array(packet[40...])  // a second, atomic Fragment header
    put16(&outer, 4, UInt16(8 + inner.count))
    let nested = outer + [44, 0, 0, 0, 0, 0, 0, 2] + inner  // offset 0, M = 0: atomic
    var r = Reassembler(tuning: .standard)
    #expect(r.add(nested[...], now: .zero) == nil)
    // The same packet with one Fragment header still comes out whole.
    var single = outer
    put16(&single, 4, UInt16(inner.count))
    #expect(r.add((single + inner)[...], now: .zero) == packet)
  }

  /// A review finding: empty fragments at one offset never overlap each other, so every repeat was kept.
  /// They carry nothing and are not taken at all; the datagram still completes from real fragments.
  @Test func emptyFragmentsAreNotKept() {
    let packet = TP.udp(from: remote4, to: app4, payload: deterministicPayload(3000))
    let f = fragments(of: packet, mtu: 1500, identification: 0x1234)
    var empty = Array(f[0][0..<20])
    put16(&empty, 2, 20)
    fixChecksum(&empty)
    var r = Reassembler(tuning: .standard)
    for _ in 0..<1000 { #expect(r.add(empty[...], now: .zero) == nil) }
    #expect(f.map { r.add($0[...], now: .zero) }.last == packet)
  }

  /// Fragments of one datagram must all arrive within `reassemblyTimeout` of its first.
  @Test func unfinishedDatagramsExpire() {
    let packet = TP.udp(from: remote4, to: app4, payload: deterministicPayload(3000))
    let f = fragments(of: packet, mtu: 1500, identification: 0x1234)
    var r = Reassembler(tuning: .standard)
    _ = r.add(f[0][...], now: .zero)
    r.expire(now: Instant(.seconds(29)))
    #expect(r.add(f[1][...], now: Instant(.seconds(29))) == nil)
    #expect(r.add(f[2][...], now: Instant(.seconds(29))) == packet)

    _ = r.add(f[0][...], now: .zero)
    r.expire(now: Instant(.seconds(31)))
    #expect(r.add(f[1][...], now: Instant(.seconds(31))) == nil)
    #expect(r.add(f[2][...], now: Instant(.seconds(31))) == nil)
  }

  /// At most `maxReassemblies` datagrams at once: the oldest goes, whichever key it has.
  @Test func oldestDatagramIsDroppedAtTheLimit() {
    let packet = TP.udp(from: remote4, to: app4, payload: deterministicPayload(60))
    var first: [[UInt8]] = []
    var last: [[UInt8]] = []
    for n in 1...65 {
      let f = fragments(of: packet, mtu: 68, identification: UInt32(n))
      first.append(f[0])
      last.append(f[1])
    }
    var r = Reassembler(tuning: .standard)
    for n in 0..<64 { #expect(r.add(first[n][...], now: .zero) == nil) }
    #expect(r.add(first[64][...], now: .zero) == nil)  // full: datagram 1 left
    #expect(r.add(last[1][...], now: .zero) != nil)
    #expect(r.add(last[64][...], now: .zero) != nil)
    #expect(r.add(last[0][...], now: .zero) == nil)  // gone: a hole at 0
  }

  /// 100 000 damaged, truncated and arbitrary fragments never trap.
  @Test func randomFragmentsNeverTrap() {
    var rng = TestLCG(state: 42)
    let seeds = [
      fragments(of: TP.udp(from: remote4, to: app4, payload: deterministicPayload(3000)), mtu: 68, identification: 1),
      fragments(of: TP.udp(from: remote6, to: app6, payload: deterministicPayload(3000)), mtu: 1280, identification: 1),
      fragments(of: TP.udp(from: remote4, to: app4, payload: [1, 2, 3]), mtu: 68, identification: 1),
    ].flatMap { $0 }
    var r = Reassembler(tuning: .standard)
    for i in 0..<100_000 {
      var p: [UInt8]
      if i % 2 == 0 {
        p = seeds[rng.below(seeds.count)]
        for _ in 0..<rng.below(5) where !p.isEmpty { p[rng.below(p.count)] = rng.byte() }
        p = Array(p.prefix(rng.below(p.count + 1)))
      } else {
        p = (0..<rng.below(80)).map { _ in rng.byte() }
        if !p.isEmpty { p[0] = rng.below(2) == 0 ? 0x45 : 0x60 }
      }
      if let out = r.add(p[...], now: Instant(.seconds(i / 100))) { #expect(out.count <= 65_535) }
      if i % 5000 == 4999 { r.expire(now: Instant(.seconds(i / 100))) }
    }
  }

  /// Anything that is not a well-formed fragment is left alone.
  @Test func nonFragmentsAreIgnored() {
    var r = Reassembler(tuning: .standard)
    let whole = TP.udp(from: remote4, to: app4, payload: [1, 2, 3])
    #expect(r.add(whole[...], now: .zero) == nil)  // not fragmented
    #expect(r.add([], now: .zero) == nil)
    // IPv6: a Fragment header behind another extension header (here Hop-by-Hop) is not reached.
    let v6 = TP.udp(from: remote6, to: app6, payload: deterministicPayload(3000))
    var extensionFirst = fragments(of: v6, mtu: 1280, identification: 1)[0]
    extensionFirst[6] = 0  // Hop-by-Hop first: the Fragment header at 40 is not looked at
    #expect(r.add(extensionFirst[...], now: .zero) == nil)
    var truncated = fragments(of: whole, mtu: 68, identification: 1)[0]
    truncated[2] = 0xFF  // total length beyond the buffer
    #expect(r.add(truncated[...], now: .zero) == nil)
    // IPv6 with a Fragment header but too short for it.
    var short = TP.udp(from: remote6, to: app6, payload: [])
    short[6] = 44
    #expect(r.add(short[...], now: .zero) == nil)
  }
}
