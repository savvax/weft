import Testing
import WeftCore
import WeftFakes
import WeftShared

struct PacketBuilderTests {
  @Test(arguments: [false, true]) func resetAnswersHeldSyn(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let syn = TP.tcp(from: app, to: remote, flags: .syn, seq: 41)
    var out: [UInt8] = []
    let n = try #require(PacketCodec.reset(answering: syn, into: &out))
    let r = try #require(TP.parse(Array(out[0..<n])))
    #expect(r.flags == [.rst, .ack] && r.ack == 42 && r.seq == 0 && r.checksumsValid)
    #expect(r.sourceEndpoint == remote && r.destinationEndpoint == app)
  }

  @Test(arguments: [false, true]) func unreachableQuotesOriginal(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let syn = TP.tcp(from: app, to: remote, flags: .syn, seq: 41)
    var out: [UInt8] = []
    for (kind, v4code, v6code) in [(Unreachable.network, UInt8(0), UInt8(0)), (.host, 1, 3)] {
      let n = try #require(PacketCodec.unreachable(kind, answering: syn, into: &out))
      let r = try #require(TP.parse(Array(out[0..<n])))
      #expect(r.icmpType == (v6 ? 1 : 3) && r.icmpCode == (v6 ? v6code : v4code) && r.checksumsValid)
      #expect(r.source == remote.address && r.destination == app.address)
      // After 4 unused bytes the original IP header follows.
      let quoted = Array(r.payload.dropFirst(4))
      #expect(Array(quoted.prefix(v6 ? 48 : 28)) == Array(syn.prefix(v6 ? 48 : 28)))
    }
  }

  @Test(arguments: [false, true]) func udpReply(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    // A reused output buffer holds an old packet: its bytes must not leak into the checksum.
    var out = [UInt8](repeating: 0xAB, count: 128)
    let n = try #require(PacketCodec.udp(from: remote, to: app, payload: [1, 2, 3][...], into: &out))
    let r = try #require(TP.parse(Array(out[0..<n])))
    #expect(r.proto == 17 && r.sourceEndpoint == remote && r.destinationEndpoint == app)
    #expect(r.payload == [1, 2, 3] && r.checksumsValid)
    #expect(PacketCodec.udp(from: remote6, to: app4, payload: [1][...], into: &out) == nil)
  }

  @Test(arguments: [false, true]) func echoReply(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    var out: [UInt8] = []
    let n = try #require(
      PacketCodec.echoReply(
        from: remote.address, to: app.address, identifier: 7, sequence: 9, payload: [4, 5][...], into: &out))
    let r = try #require(TP.parse(Array(out[0..<n])))
    #expect(r.icmpType == (v6 ? 129 : 0) && r.icmpCode == 0 && r.checksumsValid)
    #expect(r.payload == [0, 7, 0, 9, 4, 5])
  }
}
