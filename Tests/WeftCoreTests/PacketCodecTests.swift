import Testing
import WeftCore
import WeftFakes
import WeftShared

struct PacketCodecTests {
  @Test func synWithoutEntryIsHeld() {
    let syn = TP.tcp(from: app4, to: remote4, flags: .syn, seq: 777)
    let (action, _) = run(syn, makeNat())
    #expect(action == .tcpOpen(TcpOpen(source: app4, destination: remote4, sequence: 777)))
  }

  @Test(arguments: [false, true]) func outboundAndInboundRewrite(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    var nat = makeNat()
    let poolOpt = nat.insert(FlowKey(source: app, destination: remote))
    let pool = try #require(poolOpt)
    let listener = nat.listener(v6 ? .v6 : .v4)

    let out = TP.tcp(from: app, to: remote, flags: [.ack, .psh], seq: 5, ack: 9, payload: Array("hello".utf8))
    let (a1, p1) = run(out, nat)
    guard case .write = a1, let p1 else {
      Issue.record("expected write, got \(a1)")
      return
    }
    #expect(p1.sourceEndpoint == pool && p1.destinationEndpoint == listener)
    #expect(p1.checksumsValid && p1.payload == Array("hello".utf8) && p1.seq == 5 && p1.ack == 9)

    let back = TP.tcp(from: listener, to: pool, flags: [.ack], seq: 9, ack: 10, payload: [1, 2, 3])
    let (a2, p2) = run(back, nat)
    guard case .write = a2, let p2 else {
      Issue.record("expected write, got \(a2)")
      return
    }
    #expect(p2.sourceEndpoint == remote && p2.destinationEndpoint == app)
    #expect(p2.checksumsValid && p2.payload == [1, 2, 3])
  }

  @Test func segmentWithoutEntryGetsReset() throws {
    let ack = TP.tcp(from: app4, to: remote4, flags: [.ack], seq: 100, ack: 200, payload: [9])
    let (action, p) = run(ack, makeNat())
    #expect(action == .reply(length: 40, .reset))
    let r = try #require(p)
    #expect(r.flags.contains(.rst) && r.checksumsValid)
    #expect(r.sourceEndpoint == remote4 && r.destinationEndpoint == app4)
    #expect(r.seq == 200)  // RFC 9293: RST for a segment with ACK takes seq = SEG.ACK
  }

  @Test func resetWithoutEntryIsIgnored() {
    let rst = TP.tcp(from: app4, to: remote4, flags: [.rst], seq: 1)
    #expect(run(rst, makeNat()).0 == .drop(.ignored))
  }

  @Test func adapterNetworkWithoutEntryIsDropped() {
    let toLocal = TP.tcp(from: app4, to: Endpoint(plan.local4, 7001), flags: [.ack])
    let toPool = TP.tcp(from: Endpoint(plan.local4, 7001), to: Endpoint(.v4(0xC612_0005), 1234), flags: [.ack])
    let synToPool = TP.tcp(from: app4, to: Endpoint(.v4(0xC612_0005), 80), flags: [.syn])
    let udpToPool = TP.udp(from: app4, to: Endpoint(.v4(0xC612_0005), 53), payload: [1])
    for p in [toLocal, toPool, synToPool, udpToPool] {
      #expect(run(p, makeNat()).0 == .drop(.loopGuard))
    }
  }

  @Test func udpAndEchoAreHandedOver() {
    let udp = TP.udp(from: app4, to: Endpoint(.v4(0x0808_0808), 53), payload: [1, 2, 3, 4])
    #expect(
      run(udp, makeNat()).0
        == .udp(UdpDatagram(source: app4, destination: Endpoint(.v4(0x0808_0808), 53), payload: 28..<32)))
    let echo = TP.echoRequest(from: app6.address, to: remote6.address, identifier: 7, sequence: 3, payload: [5, 6])
    #expect(
      run(echo, makeNat()).0
        == .echo(
          EchoRequest(source: app6.address, destination: remote6.address, identifier: 7, sequence: 3, payload: 48..<50))
    )
  }

  @Test(arguments: [false, true]) func otherProtocolGetsProtocolUnreachable(v6: Bool) throws {
    let (app, remote) = v6 ? (app6, remote6) : (app4, remote4)
    let gre = TP.raw(from: app.address, to: remote.address, proto: 47, payload: [0, 0, 8, 0])
    let (action, p) = run(gre, makeNat())
    guard case .reply(_, .protocolUnreachable) = action else {
      Issue.record("got \(action)")
      return
    }
    let r = try #require(p)
    #expect(r.source == remote.address && r.destination == app.address && r.checksumsValid)
    #expect(v6 ? (r.icmpType == 4 && r.icmpCode == 1) : (r.icmpType == 3 && r.icmpCode == 2))
    // ICMPv6 points at Next Header (byte 6) with all 32 bits; a review finding: it was shifted into the top byte.
    #expect(Array(r.payload.prefix(4)) == (v6 ? [0, 0, 0, 6] : [0, 0, 0, 0]))
  }

  @Test func shortOrInconsistentPacketsAreMalformed() {
    var good = TP.tcp(from: app4, to: remote4, flags: .syn)
    #expect(run(Array(good.prefix(30)), makeNat()).0 == .drop(.malformed))
    good[2] = 0xFF  // total length beyond the data
    #expect(run(good, makeNat()).0 == .drop(.malformed))
    var b = buffer([])
    #expect(process(&b, length: 0, nat: makeNat()) == .drop(.malformed))
    #expect(process(&b, length: b.count + 1, nat: makeNat()) == .drop(.malformed))
  }

  @Test func fragmentsAreDropped() {
    var p = TP.udp(from: app4, to: remote4, payload: [1, 2, 3, 4])
    p[6] = 0x20  // more fragments
    #expect(run(p, makeNat()).0 == .drop(.fragment))
  }

  @Test func unknownIPv6SegmentGetsReset() throws {
    let segment = TP.tcp(from: app6, to: remote6, flags: [.ack], seq: 1, ack: 99)
    let (action, p) = run(segment, makeNat())
    #expect(action == .reply(length: 60, .reset))
    let r = try #require(p)
    #expect(r.flags == [.rst] && r.seq == 99 && r.ack == 0 && r.checksumsValid)
    #expect(r.sourceEndpoint == remote6 && r.destinationEndpoint == app6)
  }

  @Test func finWithoutAckGetsResetAtSequencePlusLength() throws {
    let fin = TP.tcp(from: app4, to: remote4, flags: [.fin, .psh], seq: 10, payload: [1, 2])
    let (action, p) = run(fin, makeNat())
    #expect(action == .reply(length: 40, .reset))
    let r = try #require(p)
    // 10 + two payload bytes + one for FIN.
    #expect(r.flags == [.rst, .ack] && r.seq == 0 && r.ack == 13 && r.checksumsValid)
  }

  @Test func udpWithLyingLengthFieldIsMalformed() {
    var p = TP.udp(from: app4, to: remote4, payload: [1, 2, 3, 4])
    p[24] = 0
    p[25] = 7  // shorter than the header itself
    #expect(run(p, makeNat()).0 == .drop(.malformed))
    p[25] = 100  // beyond the IP payload
    #expect(run(p, makeNat()).0 == .drop(.malformed))
  }

  @Test func ipv4OptionsSurviveRewrite() throws {
    var nat = makeNat()
    let allocated = nat.insert(FlowKey(source: app4, destination: remote4))
    let pool = try #require(allocated)
    let plain = TP.tcp(from: app4, to: remote4, flags: [.ack, .psh], seq: 5, ack: 9, payload: [7, 8, 9])
    // Four NOP options after the IPv4 header: IHL 6, total length 47, header checksum redone.
    var p = Array(plain[0..<20]) + [1, 1, 1, 1] + Array(plain[20...])
    p[0] = 0x46
    p[2] = 0
    p[3] = UInt8(p.count)
    let c = TP.checksum(Array(p[0..<24]))
    p[10] = UInt8(c >> 8)
    p[11] = UInt8(c & 0xFF)
    let (action, out) = run(p, nat)
    #expect(action == .write(length: 47))
    let r = try #require(out)
    #expect(r.sourceEndpoint == pool && r.destinationEndpoint == nat.listener(.v4))
    #expect(r.checksumsValid && r.payload == [7, 8, 9] && r.seq == 5 && r.ack == 9)
  }

  @Test func echoWithoutData() {
    let echo = TP.echoRequest(from: app4.address, to: remote4.address, identifier: 1, sequence: 2, payload: [])
    #expect(
      run(echo, makeNat()).0
        == .echo(
          EchoRequest(source: app4.address, destination: remote4.address, identifier: 1, sequence: 2, payload: 28..<28))
    )
  }

  @Test func poolEndpointFromAnyoneButTheListenerIsDropped() throws {
    var nat = makeNat()
    let allocated = nat.insert(FlowKey(source: app4, destination: remote4))
    let pool = try #require(allocated)
    let stranger = TP.tcp(from: Endpoint(.v4(0x0101_0101), 80), to: pool, flags: [.ack])
    #expect(run(stranger, nat).0 == .drop(.loopGuard))
    let wrongPort = TP.tcp(from: Endpoint(plan.local4, 7002), to: pool, flags: [.ack])
    #expect(run(wrongPort, nat).0 == .drop(.loopGuard))
    let echo = TP.echoRequest(from: remote4.address, to: .v4(0xC612_0005), identifier: 1, sequence: 1, payload: [])
    #expect(run(echo, nat).0 == .drop(.loopGuard))
  }

  @Test func trailingBytesBeyondTheIpPacketAreNotWritten() throws {
    var nat = makeNat()
    let allocated = nat.insert(FlowKey(source: app4, destination: remote4))
    _ = try #require(allocated)
    var b = buffer(TP.tcp(from: app4, to: remote4, flags: [.ack]))
    #expect(process(&b, length: b.count, nat: nat) == .write(length: 40))
  }
}
