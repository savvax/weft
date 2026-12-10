import WeftShared

/// The IP header of a packet that passed rule 1 of `process`: lengths are consistent, so every offset
/// derived from it lies inside `totalLength`.
struct IPHeader {
  /// Next Header values that are extension headers (RFC 8200 section 4): the transport protocol is behind them
  /// and unknown here, so the packet is ignored rather than answered.
  static let extensionHeaders: [UInt8] = [0, 43, 44, 60]

  var family: AddressFamily
  var headerLength: Int
  /// The packet length in the buffer; bytes past it are ignored.
  var totalLength: Int
  var `protocol`: UInt8
  var source: IPAddress
  var destination: IPAddress
  /// IPv4 with MF set or a non-zero fragment offset.
  var isFragment: Bool
  var isExtensionHeader: Bool

  /// Offset of the source address in the buffer.
  var sourceAt: Int { family == .v4 ? 12 : 8 }
  /// Offset of the destination address in the buffer.
  var destinationAt: Int { family == .v4 ? 16 : 24 }
  /// Offset of the transport header.
  var transportAt: Int { headerLength }

  /// Nil for anything malformed: too short, wrong version, inconsistent lengths, bad header length.
  static func parse(_ p: [UInt8], length: Int) -> IPHeader? {
    // Also proves `0 < length <= p.count`.
    guard let first = u8(p, 0, limit: length) else { return nil }
    switch first >> 4 {
    case 4:
      let ihl = Int(first & 0x0F)
      guard ihl >= 5,
        let totalLength = u16(p, 2, limit: length), ihl * 4 <= totalLength, totalLength <= length,
        let protocolNumber = u8(p, 9, limit: length),
        let flagsFragment = u16(p, 6, limit: length),
        let source = address(p, 12, family: .v4, limit: length),
        let destination = address(p, 16, family: .v4, limit: length)
      else { return nil }
      return IPHeader(
        family: .v4, headerLength: ihl * 4, totalLength: Int(totalLength), protocol: protocolNumber, source: source,
        destination: destination, isFragment: flagsFragment & 0x3FFF != 0, isExtensionHeader: false)
    case 6:
      guard let payloadLength = u16(p, 4, limit: length), let nextHeader = u8(p, 6, limit: length),
        let source = address(p, 8, family: .v6, limit: length),
        let destination = address(p, 24, family: .v6, limit: length)
      else { return nil }
      let totalLength = 40 + Int(payloadLength)
      guard totalLength <= length else { return nil }
      return IPHeader(
        family: .v6, headerLength: 40, totalLength: totalLength, protocol: nextHeader, source: source,
        destination: destination, isFragment: false,
        isExtensionHeader: extensionHeaders.contains(nextHeader))
    default:
      return nil
    }
  }
}
