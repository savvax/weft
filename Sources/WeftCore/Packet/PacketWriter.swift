import WeftShared

/// Writes whole packets at offset 0 of a buffer: the builders of `PacketCodec` and the replies `process`
/// makes. Every caller makes room first (`reserve`) or holds a parsed packet, so no write here can run
/// past the buffer; length fields fit because callers bound them to 65 535.
enum PacketWriter {
  static let hopLimit: UInt8 = 64
  static let maxPacket: Int = 65_535
  /// The smallest MTU every IPv6 link has (RFC 8200 section 5); an ICMPv6 error may not exceed it.
  static let ipv6MinimumMTU = 1280

  static func headerLength(_ family: AddressFamily) -> Int { family == .v4 ? 20 : 40 }

  /// Grows `out` to at least `count` bytes; a larger buffer keeps its size.
  static func reserve(_ out: inout [UInt8], _ count: Int) {
    if out.count < count { out.append(contentsOf: repeatElement(0, count: count - out.count)) }
  }

  /// IPv4 (identification 0, DF set) or IPv6 header with a zero IPv4 header checksum, then that checksum.
  static func writeIPHeader(
    _ p: inout [UInt8], source: IPAddress, destination: IPAddress, `protocol`: UInt8, payloadLength: Int
  ) {
    switch source.family {
    case .v4:
      put8(&p, 0, 0x45)
      put8(&p, 1, 0)
      put16(&p, 2, UInt16(payloadLength + 20))
      put16(&p, 4, 0)
      put8(&p, 6, 0x40)
      put8(&p, 7, 0)
      put8(&p, 8, hopLimit)
      put8(&p, 9, `protocol`)
      put16(&p, 10, 0)
      putAddress(&p, 12, source)
      putAddress(&p, 16, destination)
      fixIPv4HeaderChecksum(&p, headerLength: 20)
    case .v6:
      put32(&p, 0, 0x6000_0000)
      put16(&p, 4, UInt16(payloadLength))
      put8(&p, 6, `protocol`)
      put8(&p, 7, hopLimit)
      putAddress(&p, 8, source)
      putAddress(&p, 24, destination)
    }
  }

  /// Recomputes the checksum of the IPv4 header at offset 0 (options included).
  static func fixIPv4HeaderChecksum(_ p: inout [UInt8], headerLength: Int) {
    put16(&p, 10, 0)
    put16(&p, 10, ~Checksum.fold(Checksum.sum(p, from: 0, to: headerLength)))
  }

  /// A TCP segment without payload, 20 bytes of header: `sequence`, `acknowledgment`, `flags`, window 0.
  static func writeReset(
    _ p: inout [UInt8], from: Endpoint, to: Endpoint, sequence: UInt32, acknowledgment: UInt32, flags: UInt8
  ) -> Int {
    let at = headerLength(from.address.family)
    writeIPHeader(&p, source: from.address, destination: to.address, protocol: 6, payloadLength: 20)
    put16(&p, at, from.port)
    put16(&p, at + 2, to.port)
    put32(&p, at + 4, sequence)
    put32(&p, at + 8, acknowledgment)
    put8(&p, at + 12, 0x50)
    put8(&p, at + 13, flags)
    put16(&p, at + 14, 0)
    put16(&p, at + 16, 0)
    put16(&p, at + 18, 0)
    let sum =
      Checksum.pseudoHeader(source: from.address, destination: to.address, protocol: 6, length: 20)
      &+ Checksum.sum(p, from: at, to: at + 20)
    put16(&p, at + 16, ~Checksum.fold(sum))
    return at + 20
  }

  /// ICMPv4 or ICMPv6 error message (RFC 792 section 3.1, RFC 4443 section 3.1, section 3.4): `type`, `code`, checksum,
  /// `pointer` in the first of four otherwise unused bytes, then the `quotedLength` bytes of the offending
  /// packet that the caller already placed right after this 8-byte header. Returns the packet length.
  static func writeICMPError(
    _ p: inout [UInt8], source: IPAddress, destination: IPAddress, type: UInt8, code: UInt8, pointer: UInt8,
    quotedLength: Int
  ) -> Int {
    let at = headerLength(source.family)
    let messageLength = 8 + quotedLength
    writeIPHeader(
      &p, source: source, destination: destination, protocol: source.family == .v4 ? 1 : 58,
      payloadLength: messageLength)
    put8(&p, at, type)
    put8(&p, at + 1, code)
    put16(&p, at + 2, 0)
    // ICMPv4's pointer is the first byte of the field; ICMPv6's is the whole 32 bits (RFC 4443 section 3.4).
    put32(&p, at + 4, source.family == .v4 ? UInt32(pointer) << 24 : UInt32(pointer))
    var sum = Checksum.sum(p, from: at, to: at + messageLength)
    // ICMPv6 covers its pseudo-header; ICMPv4 does not.
    if source.family == .v6 {
      sum =
        Checksum.pseudoHeader(source: source, destination: destination, protocol: 58, length: messageLength)
        &+ sum
    }
    put16(&p, at + 2, ~Checksum.fold(sum))
    return at + messageLength
  }
}
