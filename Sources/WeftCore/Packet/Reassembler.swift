import WeftShared

/// Rebuilds an app's fragmented datagram (IPv4 MF/offset; IPv6 Fragment header
/// directly after the fixed header) into one unfragmented IP packet that `PacketCodec.process` then handles
/// like any other. Fragments are attacker-shaped input: every length and offset is checked,
/// overlaps and anything past `tuning.maxDatagram` drop the whole datagram, at most `tuning.maxReassemblies`
/// datagrams are kept (the oldest goes), and unfinished ones expire after `tuning.reassemblyTimeout`.
public struct Reassembler: Sendable {
  /// What fragments of one datagram share (RFC 791 section 2.3, RFC 8200 section 4.5); IPv6 has no protocol here.
  private struct Key: Hashable {
    var source: IPAddress
    var destination: IPAddress
    var identification: UInt32
    var `protocol`: UInt8
  }

  private struct Fragment {
    var key: Key
    /// In bytes.
    var offset: Int
    var more: Bool
    var data: [UInt8]
    /// The offset-0 fragment's IP header (IPv4 with its options) and, for IPv6, the Next Header its
    /// Fragment header names: the only header the rebuilt packet can be built from.
    var header: [UInt8]?
    var nextHeader: UInt8
  }

  private struct Piece {
    var offset: Int
    var data: [UInt8]
    var end: Int { offset + data.count }
  }

  /// One datagram in progress. `datagrams` keeps them in arrival order of their first fragment, so the
  /// oldest to drop never depends on dictionary order.
  private struct Datagram {
    var key: Key
    var started: Instant
    var header: [UInt8]?
    var nextHeader: UInt8 = 0
    /// By offset, never overlapping.
    var pieces: [Piece] = []
    /// End of the data once the last fragment (MF = 0 / M = 0) has arrived.
    var end: Int?
  }

  private let tuning: Tuning
  private var datagrams: [Datagram] = []

  public init(tuning: Tuning) {
    self.tuning = tuning
  }

  /// One fragment read from the adapter (`packet[0..<length]`). Returns the whole packet - IP header of
  /// the first fragment with fragment fields cleared (IPv6: Fragment header removed, Next Header taken from
  /// it), payload length and IPv4 header checksum fixed - when this fragment completes it; nil otherwise
  /// and for anything that is not a well-formed fragment.
  public mutating func add(_ packet: ArraySlice<UInt8>, now: Instant) -> [UInt8]? {
    let p = [UInt8](packet)
    // An empty fragment adds nothing and never overlaps another empty one, so repeats of it would pile up.
    guard let fragment = parse(p), !fragment.data.isEmpty else { return nil }
    // A non-last fragment that is not a multiple of 8 long, or data past the largest UDP datagram, means
    // a broken sender: the datagram goes rather than waiting for a hole that never fills.
    if fragment.more && fragment.data.count % 8 != 0
      || fragment.offset + fragment.data.count > tuning.maxDatagram + 8
    {
      datagrams.removeAll { $0.key == fragment.key }
      return nil
    }
    let index =
      datagrams.firstIndex { $0.key == fragment.key }
      ?? begin(fragment.key, now: now)
    return insert(fragment, at: index)
  }

  /// Drops datagrams older than the timeout. Called once per tick.
  public mutating func expire(now: Instant) {
    datagrams.removeAll { now - $0.started > tuning.reassemblyTimeout }
  }

  /// A new datagram; the oldest leaves when the table is full (bounded memory).
  private mutating func begin(_ key: Key, now: Instant) -> Int {
    if datagrams.count >= tuning.maxReassemblies { datagrams.removeFirst() }
    datagrams.append(Datagram(key: key, started: now))
    return datagrams.count - 1
  }

  /// Adds a checked fragment to its datagram and returns the rebuilt packet when it completes it.
  private mutating func insert(_ f: Fragment, at index: Int) -> [UInt8]? {
    let end = f.offset + f.data.count
    // RFC 5722 for IPv6, the same for IPv4: an overlapping fragment is an attack, the datagram goes. A
    // repeated fragment (same offset, same bytes) is ignored.
    if let piece = datagrams[index].pieces.first(where: { $0.offset < end && f.offset < $0.end }) {
      if piece.offset != f.offset || piece.data != f.data { datagrams.remove(at: index) }
      return nil
    }
    // Data past the end the last fragment announced can never fit.
    if let announced = datagrams[index].end, end > announced {
      datagrams.remove(at: index)
      return nil
    }
    if f.offset == 0 {
      datagrams[index].header = f.header
      datagrams[index].nextHeader = f.nextHeader
    }
    if !f.more { datagrams[index].end = end }
    let at = datagrams[index].pieces.firstIndex { $0.offset > f.offset } ?? datagrams[index].pieces.count
    datagrams[index].pieces.insert(Piece(offset: f.offset, data: f.data), at: at)
    return completed(index)
  }

  /// The whole packet once the last fragment is there and the data has no holes from 0 to its end.
  private mutating func completed(_ index: Int) -> [UInt8]? {
    let d = datagrams[index]
    guard let end = d.end, var packet = d.header, let first = d.pieces.first, first.offset == 0,
      zip(d.pieces, d.pieces.dropFirst()).allSatisfy({ $0.end == $1.offset }), d.pieces.last?.end == end
    else { return nil }
    datagrams.remove(at: index)
    let data = d.pieces.flatMap(\.data)
    switch d.key.source.family {
    case .v4:
      // With options the largest datagram no longer fits 16 bits of total length.
      guard packet.count + data.count <= PacketWriter.maxPacket, let field = u16(packet, 6, limit: packet.count)
      else { return nil }
      put16(&packet, 2, UInt16(packet.count + data.count))
      put16(&packet, 6, field & 0x4000)  // MF and offset cleared; DF kept (it is 0 on a fragment anyway)
      PacketWriter.fixIPv4HeaderChecksum(&packet, headerLength: packet.count)
    case .v6:
      // Another Fragment header inside would send the packet back here, one level deeper each time.
      guard d.nextHeader != 44 else { return nil }
      put8(&packet, 6, d.nextHeader)
      put16(&packet, 4, UInt16(data.count))
    }
    return packet + data
  }

  /// Nil for anything that is not a well-formed fragment; every range is validated before it is used.
  private func parse(_ p: [UInt8]) -> Fragment? {
    let limit = p.count
    guard let ip = IPHeader.parse(p, length: limit) else { return nil }
    switch ip.family {
    case .v4:
      guard ip.isFragment, let identification = u16(p, 4, limit: limit), let field = u16(p, 6, limit: limit)
      else { return nil }
      return Fragment(
        key: Key(
          source: ip.source, destination: ip.destination, identification: UInt32(identification),
          protocol: ip.protocol),
        offset: Int(field & 0x1FFF) * 8, more: field & 0x2000 != 0,
        data: Array(p[ip.headerLength..<ip.totalLength]),
        header: Array(p[0..<ip.headerLength]), nextHeader: ip.protocol)
    case .v6:
      // The Fragment header must follow the fixed header directly; behind other extension headers the
      // transport is unknown here, so the packet is left alone (as `process` does).
      guard ip.protocol == 44, ip.totalLength >= 48, let nextHeader = u8(p, 40, limit: limit),
        let field = u16(p, 42, limit: limit), let identification = u32(p, 44, limit: limit)
      else { return nil }
      return Fragment(
        key: Key(
          source: ip.source, destination: ip.destination, identification: identification, protocol: 0),
        offset: Int(field >> 3) * 8, more: field & 1 != 0,
        data: Array(p[48..<ip.totalLength]), header: Array(p[0..<40]), nextHeader: nextHeader)
    }
  }
}
