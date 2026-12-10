import WeftShared

/// The TCP header of a segment that fits in its packet (rule 4 of `process`).
struct TCPHeader {
  static let fin: UInt8 = 0x01
  static let syn: UInt8 = 0x02
  static let rst: UInt8 = 0x04
  static let ack: UInt8 = 0x10

  var source: Endpoint
  var destination: Endpoint
  var sequence: UInt32
  var acknowledgment: UInt32
  /// Byte 13 of the header: FIN, SYN, RST, PSH, ACK, URG, ECE, CWR.
  var flags: UInt8
  /// Data offset in bytes, at least 20.
  var headerLength: Int
  var checksum: UInt16
  var payloadLength: Int

  /// SEG.LEN (RFC 9293 section 3.1): payload bytes plus one for SYN and one for FIN.
  var segmentLength: UInt32 {
    var length = UInt32(payloadLength)
    if flags & Self.fin != 0 { length += 1 }
    if flags & Self.syn != 0 { length += 1 }
    return length
  }

  /// Nil when fewer than 20 bytes remain, the data offset is below 5, or the header runs past the packet.
  static func parse(_ p: [UInt8], ip: IPHeader) -> TCPHeader? {
    let at = ip.headerLength
    let limit = ip.totalLength
    guard limit - at >= 20,
      let sourcePort = u16(p, at, limit: limit), let destinationPort = u16(p, at + 2, limit: limit),
      let sequence = u32(p, at + 4, limit: limit), let acknowledgment = u32(p, at + 8, limit: limit),
      let offset = u8(p, at + 12, limit: limit), let flags = u8(p, at + 13, limit: limit),
      let checksum = u16(p, at + 16, limit: limit)
    else { return nil }
    let headerLength = Int(offset >> 4) * 4
    guard headerLength >= 20, at + headerLength <= limit else { return nil }
    return TCPHeader(
      source: Endpoint(ip.source, sourcePort), destination: Endpoint(ip.destination, destinationPort),
      sequence: sequence, acknowledgment: acknowledgment, flags: flags, headerLength: headerLength,
      checksum: checksum, payloadLength: limit - at - headerLength)
  }
}
