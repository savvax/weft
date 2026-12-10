import WeftShared

/// Builds and parses packets for tests, independently of WeftCore's codec, so codec bugs cannot hide
/// behind a shared implementation. Simple and slow on purpose.
public enum TestPackets {
  public struct TcpFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let fin = TcpFlags(rawValue: 0x01)
    public static let syn = TcpFlags(rawValue: 0x02)
    public static let rst = TcpFlags(rawValue: 0x04)
    public static let psh = TcpFlags(rawValue: 0x08)
    public static let ack = TcpFlags(rawValue: 0x10)
  }

  public static func tcp(
    from: Endpoint, to: Endpoint, flags: TcpFlags, seq: UInt32 = 1000, ack: UInt32 = 0, payload: [UInt8] = []
  ) -> [UInt8] {
    var l4: [UInt8] = []
    put16(&l4, from.port)
    put16(&l4, to.port)
    put32(&l4, seq)
    put32(&l4, ack)
    l4 += [0x50, flags.rawValue, 0xFF, 0xFF, 0, 0, 0, 0]
    l4 += payload
    return ip(from: from.address, to: to.address, proto: 6, l4: l4, checksumAt: 16)
  }

  public static func udp(from: Endpoint, to: Endpoint, payload: [UInt8]) -> [UInt8] {
    var l4: [UInt8] = []
    put16(&l4, from.port)
    put16(&l4, to.port)
    put16(&l4, UInt16(8 + payload.count))
    l4 += [0, 0]
    l4 += payload
    return ip(from: from.address, to: to.address, proto: 17, l4: l4, checksumAt: 6)
  }

  public static func echoRequest(
    from: IPAddress, to: IPAddress, identifier: UInt16, sequence: UInt16, payload: [UInt8]
  ) -> [UInt8] {
    let v6 = from.family == .v6
    var l4: [UInt8] = [v6 ? 128 : 8, 0, 0, 0]
    put16(&l4, identifier)
    put16(&l4, sequence)
    l4 += payload
    return ip(from: from, to: to, proto: v6 ? 58 : 1, l4: l4, checksumAt: 2)
  }

  /// A packet of any other protocol (e.g. 47 GRE), payload unchecked.
  public static func raw(from: IPAddress, to: IPAddress, proto: UInt8, payload: [UInt8]) -> [UInt8] {
    ip(from: from, to: to, proto: proto, l4: payload, checksumAt: nil)
  }

  public struct Parsed: Sendable, Hashable {
    public var proto: UInt8
    public var source: IPAddress
    public var destination: IPAddress
    /// TCP/UDP ports; zero for ICMP.
    public var sourcePort: UInt16
    public var destinationPort: UInt16
    public var flags: TcpFlags
    public var seq: UInt32
    public var ack: UInt32
    public var icmpType: UInt8
    public var icmpCode: UInt8
    /// Transport payload (after the TCP/UDP header, or after the 4-byte ICMP header).
    public var payload: [UInt8]
    public var checksumsValid: Bool

    public var sourceEndpoint: Endpoint { Endpoint(source, sourcePort) }
    public var destinationEndpoint: Endpoint { Endpoint(destination, destinationPort) }
  }

  public static func parse(_ p: [UInt8]) -> Parsed? {
    guard let first = p.first else { return nil }
    let v6 = first >> 4 == 6
    let hl = v6 ? 40 : Int(first & 0x0F) * 4
    guard p.count >= hl, hl >= 20 else { return nil }
    let total = v6 ? 40 + Int(get16(p, 4)) : Int(get16(p, 2))
    guard total <= p.count, total >= hl else { return nil }
    let proto = v6 ? p[6] : p[9]
    let src = address(v6 ? Array(p[8..<24]) : Array(p[12..<16]))
    let dst = address(v6 ? Array(p[24..<40]) : Array(p[16..<20]))
    let l4 = Array(p[hl..<total])
    var r = Parsed(
      proto: proto, source: src, destination: dst, sourcePort: 0, destinationPort: 0, flags: [], seq: 0, ack: 0,
      icmpType: 0, icmpCode: 0, payload: [], checksumsValid: true)
    if !v6 { r.checksumsValid = checksum(Array(p[0..<hl])) == 0 }
    switch proto {
    case 6:
      guard l4.count >= 20 else { return nil }
      r.sourcePort = get16(l4, 0)
      r.destinationPort = get16(l4, 2)
      r.seq = get32(l4, 4)
      r.ack = get32(l4, 8)
      r.flags = TcpFlags(rawValue: l4[13] & 0x3F)
      let off = Int(l4[12] >> 4) * 4
      guard off >= 20, off <= l4.count else { return nil }
      r.payload = Array(l4[off...])
    case 17:
      guard l4.count >= 8 else { return nil }
      r.sourcePort = get16(l4, 0)
      r.destinationPort = get16(l4, 2)
      r.payload = Array(l4[8...])
    case 1, 58:
      guard l4.count >= 4 else { return nil }
      r.icmpType = l4[0]
      r.icmpCode = l4[1]
      r.payload = Array(l4[4...])
    default:
      r.payload = l4
      return r
    }
    let pseudo = proto == 1 ? [] : pseudoHeader(src, dst, proto, l4.count)
    r.checksumsValid = r.checksumsValid && checksum(pseudo + l4) == 0
    return r
  }

  // MARK: - helpers

  private static func ip(from: IPAddress, to: IPAddress, proto: UInt8, l4: [UInt8], checksumAt: Int?) -> [UInt8] {
    var l4 = l4
    if let at = checksumAt {
      let pseudo = proto == 1 ? [] : pseudoHeader(from, to, proto, l4.count)
      var c = checksum(pseudo + l4)
      if c == 0 && proto == 17 { c = 0xFFFF }
      l4[at] = UInt8(c >> 8)
      l4[at + 1] = UInt8(c & 0xFF)
    }
    var h: [UInt8] = []
    if from.family == .v6 {
      h = [0x60, 0, 0, 0]
      put16(&h, UInt16(l4.count))
      h += [proto, 64]
      h += bytes(from) + bytes(to)
    } else {
      h = [0x45, 0]
      put16(&h, UInt16(20 + l4.count))
      h += [0x12, 0x34, 0x40, 0, 64, proto, 0, 0]
      h += bytes(from) + bytes(to)
      let c = checksum(h)
      h[10] = UInt8(c >> 8)
      h[11] = UInt8(c & 0xFF)
    }
    return h + l4
  }

  private static func pseudoHeader(_ src: IPAddress, _ dst: IPAddress, _ proto: UInt8, _ length: Int) -> [UInt8] {
    var p = bytes(src) + bytes(dst)
    if src.family == .v6 {
      put32(&p, UInt32(length))
      p += [0, 0, 0, proto]
    } else {
      p += [0, proto]
      put16(&p, UInt16(length))
    }
    return p
  }

  /// Internet checksum; 0 when computed over data that already contains a correct checksum.
  public static func checksum(_ data: [UInt8]) -> UInt16 {
    var sum: UInt32 = 0
    var i = 0
    while i + 1 < data.count {
      sum += UInt32(data[i]) << 8 | UInt32(data[i + 1])
      i += 2
    }
    if i < data.count { sum += UInt32(data[i]) << 8 }
    while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
    return ~UInt16(sum)
  }

  /// Network-order bytes, independent of `IPAddress.bytes`.
  public static func bytes(_ a: IPAddress) -> [UInt8] {
    switch a {
    case .v4(let v): (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - 8 * $0)) }
    case .v6(let v): (0..<16).map { UInt8(truncatingIfNeeded: v >> (120 - 8 * $0)) }
    }
  }

  public static func address(_ b: [UInt8]) -> IPAddress {
    if b.count == 4 { return .v4(b.reduce(0) { $0 << 8 | UInt32($1) }) }
    return .v6(b.reduce(0) { $0 << 8 | UInt128($1) })
  }

  static func put16(_ a: inout [UInt8], _ v: UInt16) { a += [UInt8(v >> 8), UInt8(v & 0xFF)] }
  static func put32(_ a: inout [UInt8], _ v: UInt32) {
    put16(&a, UInt16(v >> 16))
    put16(&a, UInt16(v & 0xFFFF))
  }
  static func get16(_ a: [UInt8], _ o: Int) -> UInt16 { UInt16(a[o]) << 8 | UInt16(a[o + 1]) }
  static func get32(_ a: [UInt8], _ o: Int) -> UInt32 { UInt32(get16(a, o)) << 16 | UInt32(get16(a, o + 2)) }
}
