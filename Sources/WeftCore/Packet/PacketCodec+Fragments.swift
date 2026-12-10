import WeftShared

extension PacketCodec {
  /// A UDP datagram from a remote endpoint back to an app as IP fragments that each
  /// fit `mtu` (IPv4: identification `identification` truncated to 16 bits, MF and 8-byte offsets; IPv6:
  /// Fragment extension header with that identification). One packet, unfragmented, when it fits. The UDP
  /// checksum covers the whole datagram. Empty when the families differ, the datagram exceeds 65 507 bytes
  /// of payload, or `mtu` is below the family's minimum (IPv4 68, IPv6 1280).
  public static func udpFragments(
    from: Endpoint, to: Endpoint, payload: ArraySlice<UInt8>, mtu: Int, identification: UInt32
  ) -> [[UInt8]] {
    let family = from.address.family
    guard from.address.family == to.address.family, payload.count <= 65_507 else { return [] }
    // IPv4: 68 bytes is the minimum every reassembler accepts (RFC 791 section 3.2); IPv6: the minimum MTU of
    // RFC 8200 section 5. Behind the fixed header an IPv6 fragment also carries the 8-byte Fragment header.
    let fragmentHeader = family == .v6 ? 8 : 0
    let headerLength = PacketWriter.headerLength(family)
    guard mtu >= (family == .v6 ? PacketWriter.ipv6MinimumMTU : 68) else { return [] }
    // The whole datagram with its checksum, as the unfragmented reply would carry it.
    var whole: [UInt8] = []
    guard let length = udp(from: from, to: to, payload: payload, into: &whole) else { return [] }
    let packet = Array(whole[0..<length])
    if packet.count <= mtu { return [packet] }
    let step = (mtu - headerLength - fragmentHeader) / 8 * 8
    let datagram = Array(packet[headerLength...])
    var out: [[UInt8]] = []
    var offset = 0
    repeat {
      let end = min(offset + step, datagram.count)
      out.append(
        fragment(
          of: Array(datagram[offset..<end]), at: offset, more: end < datagram.count, family: family,
          source: from.address, destination: to.address, identification: identification,
          headerLength: headerLength, fragmentHeader: fragmentHeader))
      offset = end
    } while offset < datagram.count
    return out
  }

  /// One fragment: an IP header naming the offset and M(e) flag(s), the Fragment header for IPv6, the data.
  private static func fragment(
    of data: [UInt8], at offset: Int, more: Bool, family: AddressFamily, source: IPAddress,
    destination: IPAddress, identification: UInt32, headerLength: Int, fragmentHeader: Int
  ) -> [UInt8] {
    var p: [UInt8] = []
    PacketWriter.reserve(&p, headerLength + fragmentHeader + data.count)
    switch family {
    case .v4:
      PacketWriter.writeIPHeader(&p, source: source, destination: destination, protocol: 17, payloadLength: data.count)
      put16(&p, 4, UInt16(truncatingIfNeeded: identification))
      put16(&p, 6, (more ? 0x2000 : 0) | UInt16(offset / 8))
      PacketWriter.fixIPv4HeaderChecksum(&p, headerLength: headerLength)
    case .v6:
      PacketWriter.writeIPHeader(
        &p, source: source, destination: destination, protocol: 44, payloadLength: fragmentHeader + data.count)
      put8(&p, 40, 17)
      put8(&p, 41, 0)
      put16(&p, 42, UInt16(offset / 8) << 3 | (more ? 1 : 0))
      put32(&p, 44, identification)
    }
    p.replaceSubrange(headerLength + fragmentHeader..<p.count, with: data)
    return p
  }
}
