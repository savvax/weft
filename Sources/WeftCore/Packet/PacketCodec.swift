import WeftShared

/// Parses one packet read from the adapter and rewrites it in place.
///
/// - Outbound TCP (app -> internet, NAT entry exists): source becomes the flow's pool endpoint, destination
///   becomes `local:listenerPort` of the family. IP and TCP checksums are updated.
/// - Inbound TCP (listener -> pool endpoint with a NAT entry): source becomes the original destination,
///   destination becomes the original source.
/// - Destination inside the adapter network without a NAT entry: `.drop(.loopGuard)`.
/// - Outbound TCP without an entry: SYN (SYN set, ACK clear) -> `.tcpOpen`; anything else ->
///   `.reply(.reset)` unless the segment itself carries RST (then `.drop(.ignored)`).
/// - Every length is checked before the byte is read; any input of any length returns without trapping.
///
/// Packets are raw IPv4 or IPv6 (the utun 4-byte header is removed by `TunPort`). `length` may be less than
/// `packet.count`; bytes past `length` are ignored.
public func process(_ packet: inout [UInt8], length: Int, nat: NatTable) -> PacketAction {
  // Rules 1-2: validation, then fragments and IPv6 extension headers.
  guard let ip = IPHeader.parse(packet, length: length) else { return .drop(.malformed) }
  if ip.isFragment { return .drop(.fragment) }
  if ip.isExtensionHeader { return .drop(.ignored) }
  let tcp = ip.protocol == 6 ? TCPHeader.parse(packet, ip: ip) : nil
  if ip.protocol == 6 && tcp == nil { return .drop(.malformed) }
  let toAdapterNetwork = nat.plan.network(ip.family).contains(ip.destination)

  if let tcp {
    if toAdapterNetwork {
      // Rule 3: only the listener may talk to a pool endpoint, and only for a live flow.
      guard ip.source == nat.plan.local(ip.family), tcp.source.port == nat.listener(ip.family).port,
        let flow = nat.flow(forPool: tcp.destination)
      else { return .drop(.loopGuard) }
      rewrite(&packet, ip, tcp, source: flow.destination, destination: flow.source)
      return .write(length: ip.totalLength)
    }
    if let pool = nat.pool(for: FlowKey(source: tcp.source, destination: tcp.destination)) {
      rewrite(&packet, ip, tcp, source: pool, destination: nat.listener(ip.family))
      return .write(length: ip.totalLength)
    }
    if tcp.flags & TCPHeader.syn != 0, tcp.flags & TCPHeader.ack == 0 {
      return .tcpOpen(TcpOpen(source: tcp.source, destination: tcp.destination, sequence: tcp.sequence))
    }
    if tcp.flags & TCPHeader.rst != 0 { return .drop(.ignored) }
    // Rule 4, RFC 9293 section 3.10.7.1: a segment with ACK is answered at its ACK number; one without at
    // SEG.SEQ + SEG.LEN, with an ACK flag so the stack accepts the reset.
    let hasAck = tcp.flags & TCPHeader.ack != 0
    let reply = PacketWriter.writeReset(
      &packet, from: tcp.destination, to: tcp.source, sequence: hasAck ? tcp.acknowledgment : 0,
      acknowledgment: hasAck ? 0 : tcp.sequence &+ tcp.segmentLength,
      flags: hasAck ? TCPHeader.rst : TCPHeader.rst | TCPHeader.ack)
    return .reply(length: reply, .reset)
  }
  if toAdapterNetwork { return .drop(.loopGuard) }

  let at = ip.headerLength
  let end = ip.totalLength
  switch (ip.protocol, ip.family) {
  case (17, _):
    // Rule 5: the UDP length field decides the datagram; it may not lie beyond the IP payload.
    guard let sourcePort = u16(packet, at, limit: end), let destinationPort = u16(packet, at + 2, limit: end),
      let datagramLength = u16(packet, at + 4, limit: end), datagramLength >= 8,
      at + Int(datagramLength) <= end
    else { return .drop(.malformed) }
    return .udp(
      UdpDatagram(
        source: Endpoint(ip.source, sourcePort), destination: Endpoint(ip.destination, destinationPort),
        payload: at + 8..<at + Int(datagramLength)))
  case (1, .v4), (58, .v6):
    // Rule 6: echo requests only; other ICMP (errors, neighbour discovery) has nothing to do here.
    guard let type = u8(packet, at, limit: end), let code = u8(packet, at + 1, limit: end) else {
      return .drop(.malformed)
    }
    guard code == 0, type == (ip.family == .v4 ? 8 : 128) else { return .drop(.ignored) }
    guard let identifier = u16(packet, at + 4, limit: end), let sequence = u16(packet, at + 6, limit: end)
    else { return .drop(.malformed) }
    return .echo(
      EchoRequest(
        source: ip.source, destination: ip.destination, identifier: identifier, sequence: sequence,
        payload: at + 8..<end))
  default:
    return protocolUnreachable(&packet, ip)
  }
}

/// Rule 7: quotes the packet in place behind the new headers. A buffer too small for the
/// quote cannot come from a real read; the packet is then simply dropped.
func protocolUnreachable(_ p: inout [UInt8], _ ip: IPHeader) -> PacketAction {
  let headerLength = PacketWriter.headerLength(ip.family)
  let quote: Int =
    ip.family == .v4
    ? ip.headerLength + min(8, ip.totalLength - ip.headerLength)
    : min(ip.totalLength, PacketWriter.ipv6MinimumMTU - headerLength - 8)
  guard p.count >= headerLength + 8 + quote else { return .drop(.ignored) }
  shiftForward(&p, from: 0, to: headerLength + 8, count: quote)
  let reply = PacketWriter.writeICMPError(
    &p, source: ip.destination, destination: ip.source,
    type: ip.family == .v4 ? 3 : 4, code: ip.family == .v4 ? 2 : 1, pointer: ip.family == .v4 ? 0 : 6,
    quotedLength: quote)
  return .reply(length: reply, .protocolUnreachable)
}

/// Changes the addresses and ports of a TCP packet and nothing else. The TCP checksum follows the changed
/// words word by word (RFC 1624): the words are the same in the header and in the pseudo-header. The IPv4
/// header checksum covers options too, so it is recomputed.
func rewrite(
  _ p: inout [UInt8], _ ip: IPHeader, _ tcp: TCPHeader, source: Endpoint, destination: Endpoint
) {
  var sum = UInt32(~tcp.checksum)
  for i in 0..<wordCount(ip.family) {
    sum = Checksum.updated(sum, old: addressWord(ip.source, i), new: addressWord(source.address, i))
    sum = Checksum.updated(sum, old: addressWord(ip.destination, i), new: addressWord(destination.address, i))
  }
  sum = Checksum.updated(sum, old: tcp.source.port, new: source.port)
  sum = Checksum.updated(sum, old: tcp.destination.port, new: destination.port)
  putAddress(&p, ip.sourceAt, source.address)
  putAddress(&p, ip.destinationAt, destination.address)
  put16(&p, ip.headerLength, source.port)
  put16(&p, ip.headerLength + 2, destination.port)
  put16(&p, ip.headerLength + 16, ~Checksum.fold(sum))
  if ip.family == .v4 { PacketWriter.fixIPv4HeaderChecksum(&p, headerLength: ip.headerLength) }
}

/// Builders for packets Weft writes into the adapter. Each writes into `out` (resizing it if needed) and
/// returns the packet length, or nil when the input is malformed or the families do not match.
/// Built packets have TTL / hop limit 64 and correct checksums.
public enum PacketCodec {
  /// RST+ACK answering a held SYN: from the SYN's destination to its source, seq 0, ack = SYN seq + 1.
  public static func reset(answering syn: [UInt8], into out: inout [UInt8]) -> Int? {
    guard let ip = IPHeader.parse(syn, length: syn.count), let tcp = TCPHeader.parse(syn, ip: ip) else {
      return nil
    }
    PacketWriter.reserve(&out, ip.headerLength + 20)
    return PacketWriter.writeReset(
      &out, from: tcp.destination, to: tcp.source, sequence: 0, acknowledgment: tcp.sequence &+ 1,
      flags: TCPHeader.rst | TCPHeader.ack)
  }

  /// ICMP destination unreachable (IPv4) or ICMPv6 destination unreachable answering `packet`, sent from
  /// the packet's destination address to its source, quoting the original IP header plus the first
  /// 8 bytes of payload (IPv4) or as much as fits in 1280 bytes (IPv6).
  public static func unreachable(_ kind: Unreachable, answering packet: [UInt8], into out: inout [UInt8]) -> Int? {
    guard let ip = IPHeader.parse(packet, length: packet.count) else { return nil }
    let headerLength = PacketWriter.headerLength(ip.family)
    let quote: Int =
      ip.family == .v4
      ? ip.headerLength + min(8, ip.totalLength - ip.headerLength)
      : min(ip.totalLength, PacketWriter.ipv6MinimumMTU - headerLength - 8)
    let type: UInt8 = ip.family == .v4 ? 3 : 1
    let code: UInt8 = kind == .network ? 0 : (ip.family == .v4 ? 1 : 3)
    PacketWriter.reserve(&out, headerLength + 8 + quote)
    out.replaceSubrange(headerLength + 8..<headerLength + 8 + quote, with: packet[0..<quote])
    return PacketWriter.writeICMPError(
      &out, source: ip.destination, destination: ip.source, type: type, code: code, pointer: 0,
      quotedLength: quote)
  }

  /// A UDP packet from a remote endpoint back to an app.
  public static func udp(from: Endpoint, to: Endpoint, payload: ArraySlice<UInt8>, into out: inout [UInt8]) -> Int? {
    guard from.address.family == to.address.family else { return nil }
    let headerLength = PacketWriter.headerLength(from.address.family)
    let datagramLength = 8 + payload.count
    guard headerLength + datagramLength <= PacketWriter.maxPacket else { return nil }
    PacketWriter.reserve(&out, headerLength + datagramLength)
    PacketWriter.writeIPHeader(
      &out, source: from.address, destination: to.address, protocol: 17, payloadLength: datagramLength)
    out.replaceSubrange(headerLength + 8..<headerLength + datagramLength, with: payload)
    put16(&out, headerLength, from.port)
    put16(&out, headerLength + 2, to.port)
    put16(&out, headerLength + 4, UInt16(datagramLength))
    put16(&out, headerLength + 6, 0)
    let sum =
      Checksum.pseudoHeader(
        source: from.address, destination: to.address, protocol: 17, length: datagramLength
      ) &+ Checksum.sum(out, from: headerLength, to: headerLength + datagramLength)
    // A computed zero is sent as all ones (RFC 768): zero means "no checksum" in UDP.
    let checksum = ~Checksum.fold(sum)
    put16(&out, headerLength + 6, checksum == 0 ? 0xFFFF : checksum)
    return headerLength + datagramLength
  }

  /// ICMP echo reply (type 0) or ICMPv6 echo reply (type 129) to an app.
  public static func echoReply(
    from: IPAddress, to: IPAddress, identifier: UInt16, sequence: UInt16, payload: ArraySlice<UInt8>,
    into out: inout [UInt8]
  ) -> Int? {
    guard from.family == to.family else { return nil }
    let headerLength = PacketWriter.headerLength(from.family)
    let messageLength = 8 + payload.count
    guard headerLength + messageLength <= PacketWriter.maxPacket else { return nil }
    PacketWriter.reserve(&out, headerLength + messageLength)
    PacketWriter.writeIPHeader(
      &out, source: from, destination: to, protocol: from.family == .v4 ? 1 : 58, payloadLength: messageLength)
    out.replaceSubrange(headerLength + 8..<headerLength + messageLength, with: payload)
    put8(&out, headerLength, from.family == .v4 ? 0 : 129)
    put8(&out, headerLength + 1, 0)
    put16(&out, headerLength + 2, 0)
    put16(&out, headerLength + 4, identifier)
    put16(&out, headerLength + 6, sequence)
    var sum = Checksum.sum(out, from: headerLength, to: headerLength + messageLength)
    if from.family == .v6 {
      sum = Checksum.pseudoHeader(source: from, destination: to, protocol: 58, length: messageLength) &+ sum
    }
    put16(&out, headerLength + 2, ~Checksum.fold(sum))
    return headerLength + messageLength
  }
}
