import WeftShared

/// What the engine must do with one packet read from the adapter. A value: no allocation.
public enum PacketAction: Sendable, Hashable {
  /// The buffer now holds `length` bytes to write back to the adapter: the packet with addresses rewritten.
  case write(length: Int)
  /// The buffer now holds a reply built by Weft (RST or ICMP) to write to the adapter.
  case reply(length: Int, ReplyKind)
  /// A TCP SYN without a NAT entry: hold a copy of the packet and ask `FlowPolicy`.
  case tcpOpen(TcpOpen)
  /// A UDP datagram from an app; the payload is `buffer[payload]`.
  case udp(UdpDatagram)
  /// An ICMP / ICMPv6 echo request; the echo data is `buffer[payload]`.
  case echo(EchoRequest)
  case drop(DropReason)
}

public enum ReplyKind: Sendable, Hashable {
  /// TCP segment without a NAT entry and not a SYN.
  case reset
  /// Protocol other than TCP, UDP, ICMP echo.
  case protocolUnreachable
}

public enum DropReason: Sendable, Hashable {
  /// Too short, wrong version, inconsistent lengths, bad header length.
  case malformed
  /// Destination is the adapter's own network and there is no NAT entry.
  case loopGuard
  /// IP fragment: dropped in MVP; reassembled in version 1.0.
  case fragment
  /// Valid but nothing to do (ICMP other than echo request, IPv6 extension headers, ...).
  case ignored
}

/// A held SYN: who connects to whom, and its sequence number.
public struct TcpOpen: Sendable, Hashable {
  public var source: Endpoint
  public var destination: Endpoint
  public var sequence: UInt32

  public init(source: Endpoint, destination: Endpoint, sequence: UInt32) {
    self.source = source
    self.destination = destination
    self.sequence = sequence
  }

  public var key: FlowKey { FlowKey(source: source, destination: destination) }
}

public struct UdpDatagram: Sendable, Hashable {
  public var source: Endpoint
  public var destination: Endpoint
  public var payload: Range<Int>

  public init(source: Endpoint, destination: Endpoint, payload: Range<Int>) {
    self.source = source
    self.destination = destination
    self.payload = payload
  }
}

public struct EchoRequest: Sendable, Hashable {
  public var source: IPAddress
  public var destination: IPAddress
  public var identifier: UInt16
  public var sequence: UInt16
  public var payload: Range<Int>

  public init(source: IPAddress, destination: IPAddress, identifier: UInt16, sequence: UInt16, payload: Range<Int>) {
    self.source = source
    self.destination = destination
    self.identifier = identifier
    self.sequence = sequence
    self.payload = payload
  }
}

/// ICMP "unreachable" variants Weft sends to apps.
public enum Unreachable: Sendable, Hashable {
  /// IPv4 type 3 code 0; IPv6 type 1 code 0.
  case network
  /// IPv4 type 3 code 1; IPv6 type 1 code 3.
  case host
}
