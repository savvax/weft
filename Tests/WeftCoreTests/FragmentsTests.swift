import Testing
import WeftCore
import WeftFakes
import WeftShared

/// `PacketCodec.udpFragments` for replies larger than the adapter MTU.
@Suite struct FragmentsTests {
  /// Feeds the fragments in a deterministic shuffled order; the packet that comes out.
  func reassembled(_ fragments: [[UInt8]]) throws -> [UInt8] {
    var r = Reassembler(tuning: .standard)
    var out: [UInt8]?
    var rng = TestLCG(state: 11)
    for i in rng.shuffled(fragments.count) {
      if let packet = r.add(fragments[i][...], now: .zero) { out = packet }
    }
    return try #require(out, "the fragments did not reassemble")
  }

  @Test(arguments: [false, true], [3000, 65_000]) func roundTrip(v6: Bool, size: Int) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let payload = deterministicPayload(size)
    let mtu = v6 ? 1280 : 1500
    let step = mtu - (v6 ? 48 : 20)
    let pieces = PacketCodec.udpFragments(
      from: remote, to: app, payload: payload[...], mtu: mtu, identification: 0x1234_5678)
    #expect(pieces.count == (size + 8 + step - 1) / step)
    for (i, f) in pieces.enumerated() {
      let last = i == pieces.count - 1
      #expect(f.count <= mtu)
      if v6 {
        #expect(f[6] == 44 && f[40] == 17 && Array(f[44..<48]) == [0x12, 0x34, 0x56, 0x78])
        #expect(get16(f, 42) >> 3 == i * step / 8 && get16(f, 42) & 1 == (last ? 0 : 1))
        #expect(get16(f, 4) == f.count - 40)
      } else {
        #expect(Array(f[4..<6]) == [0x56, 0x78])  // identification truncated to 16 bits
        #expect(get16(f, 6) & 0x1FFF == i * step / 8 && get16(f, 6) & 0x2000 == (last ? 0 : 0x2000))
        #expect(get16(f, 2) == f.count && TP.checksum(Array(f[0..<20])) == 0)
      }
      if !last { #expect(f.count == mtu) }
    }
    let parsed = try #require(TP.parse(try reassembled(pieces)))
    #expect(parsed.proto == 17 && parsed.checksumsValid && parsed.payload == payload)
    #expect(parsed.sourceEndpoint == remote && parsed.destinationEndpoint == app)
  }

  /// One packet, equal to `PacketCodec.udp`, when the datagram fits the MTU - exactly, too.
  @Test(arguments: [false, true]) func fitsInOnePacket(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let mtu = v6 ? 1280 : 68
    var whole: [UInt8] = []
    let payload = deterministicPayload(mtu - (v6 ? 48 : 28))
    let n = try #require(PacketCodec.udp(from: remote, to: app, payload: payload[...], into: &whole))
    #expect(
      PacketCodec.udpFragments(from: remote, to: app, payload: payload[...], mtu: mtu, identification: 9)
        == [Array(whole[0..<n])])
    let longer = payload + [0]
    #expect(
      PacketCodec.udpFragments(from: remote, to: app, payload: longer[...], mtu: mtu, identification: 9).count == 2)
  }

  /// Empty when the families differ, the payload exceeds 65 507 bytes (IPv6: 65 487, the most its 16-bit
  /// payload length leaves behind the fixed header and the UDP header), or the MTU is below the family's
  /// minimum.
  @Test func refusesWhatItCannotCarry() {
    #expect(PacketCodec.udpFragments(from: remote6, to: app4, payload: [1][...], mtu: 1500, identification: 1).isEmpty)
    #expect(
      PacketCodec.udpFragments(
        from: remote4, to: app4, payload: deterministicPayload(65_508)[...], mtu: 1500, identification: 1
      )
      .isEmpty)
    #expect(PacketCodec.udpFragments(from: remote4, to: app4, payload: [1][...], mtu: 67, identification: 1).isEmpty)
    #expect(PacketCodec.udpFragments(from: remote6, to: app6, payload: [1][...], mtu: 1279, identification: 1).isEmpty)
    #expect(
      PacketCodec.udpFragments(
        from: remote6, to: app6, payload: deterministicPayload(65_487)[...], mtu: 1280, identification: 1
      ).count == 54)
    #expect(
      PacketCodec.udpFragments(
        from: remote6, to: app6, payload: deterministicPayload(65_488)[...], mtu: 1280, identification: 1
      )
      .isEmpty)
  }
}
