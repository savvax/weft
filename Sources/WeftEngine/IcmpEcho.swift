import WeftCore
import WeftShared

/// Relays the app's pings. A request leaves through the interface of its destination's natural
/// route on one unprivileged echo socket per (family, interface) with Weft's own identifier and the app's
/// sequence; the reply comes back to the app as an IP packet with the app's identifier. Not the app's own
/// identifier on the wire: the kernel also hands the real reply to the app's own echo socket, and `ping` then
/// printed every reply twice (seen on a real Mac); with another identifier `ping` ignores that copy.
@EngineActor final class IcmpEcho {
  /// How long a request may stay unanswered; a chosen value.
  static let timeout = Duration.seconds(10)

  /// What identifies a request on the wire.
  struct Key: Hashable {
    var destination: IPAddress
    var identifier: UInt16
    var sequence: UInt16
  }

  private struct Outstanding {
    /// The app's address the reply goes to.
    var source: IPAddress
    /// The identifier the app used, restored in the reply.
    var identifier: UInt16
    var sentAt: Instant
  }

  private struct SocketKey: Hashable {
    var family: AddressFamily
    var interface: InterfaceID
  }

  private let datagrams: any DatagramsPort
  private let table: @EngineActor () -> RoutingTable
  private let writeToTun: @EngineActor ([UInt8], Int) -> Void
  private let now: @EngineActor () -> Instant
  /// Opened on first use and kept.
  private var sockets: [SocketKey: any DatagramSocket] = [:]
  private var outstanding: [Key: Outstanding] = [:]
  /// Weft's identifier for the next request.
  private var nextIdentifier: UInt16 = 0x5746
  private var received = [UInt8](repeating: 0, count: PacketLoop.bufferSize)
  private var reply = [UInt8](repeating: 0, count: PacketLoop.bufferSize)

  init(
    datagrams: any DatagramsPort, table: @escaping @EngineActor () -> RoutingTable,
    writeToTun: @escaping @EngineActor ([UInt8], Int) -> Void, now: @escaping @EngineActor () -> Instant
  ) {
    self.datagrams = datagrams
    self.table = table
    self.writeToTun = writeToTun
    self.now = now
  }

  /// An echo request from an app (`.echo` of `process`); its data is `buffer[payload]`.
  func request(_ request: EchoRequest, in buffer: [UInt8]) {
    // The interface of the destination's natural route; without a route there is nothing to send through.
    guard let route = table().naturalRoute(to: request.destination),
      let socket = socket(SocketKey(family: request.source.family, interface: route.interface))
    else { return }
    let wire = nextIdentifier
    nextIdentifier &+= 1
    let message = Self.message(request, identifier: wire, payload: buffer[request.payload])
    guard socket.send(message[...], to: Endpoint(request.destination, 0)) else { return }
    outstanding[Key(destination: request.destination, identifier: wire, sequence: request.sequence)] =
      Outstanding(source: request.source, identifier: request.identifier, sentAt: now())
  }

  /// Once per tick: requests unanswered for `timeout` are forgotten.
  func tick(now: Instant) {
    outstanding = outstanding.filter { now - $0.value.sentAt < IcmpEcho.timeout }
  }

  /// The adapter is gone: nothing can be relayed, so the sockets and the outstanding requests go.
  func sessionEnded() {
    for socket in sockets.values { socket.close() }
    sockets = [:]
    outstanding = [:]
  }

  /// One echo socket per (family, interface), opened on first use; nil when the system refuses it.
  private func socket(_ key: SocketKey) -> (any DatagramSocket)? {
    if let open = sockets[key] { return open }
    guard let socket = try? datagrams.open(.icmpEcho, family: key.family, via: key.interface) else { return nil }
    let id = ObjectIdentifier(socket)
    socket.onReadable = { [weak self] in self?.readable(id, key) }
    sockets[key] = socket
    return socket
  }

  /// Type 0 / 129 back from the wire goes to the app that asked, with the identifier it used.
  private func readable(_ id: ObjectIdentifier, _ key: SocketKey) {
    guard let socket = sockets[key], ObjectIdentifier(socket) == id else { return }
    // A bounded batch per signal, as the packet loop reads; the source fires again while replies wait.
    for _ in 0..<PacketLoop.batch {
      guard let (length, from) = socket.receive(into: &received) else { return }
      answer(from.address, message: received[0..<length], v6: key.family == .v6)
    }
  }

  private func answer(_ remote: IPAddress, message: ArraySlice<UInt8>, v6: Bool) {
    guard message.count >= 8, message[message.startIndex] == (v6 ? 129 : 0),
      let (key, entry) = take(
        Key(destination: remote, identifier: Self.word(message, 4), sequence: Self.word(message, 6)))
    else { return }
    let payload = message[(message.startIndex + 8)...]
    if let packet = PacketCodec.echoReply(
      from: remote, to: entry.source, identifier: entry.identifier, sequence: key.sequence, payload: payload,
      into: &reply)
    {
      writeToTun(reply, packet)
    }
  }

  /// Forgets and returns the request a reply answers. macOS may rewrite the identifier of an unprivileged
  /// echo socket's messages, so a reply with an unknown key goes to the oldest request with that
  /// destination and sequence.
  private func take(_ key: Key) -> (Key, Outstanding)? {
    if let entry = outstanding.removeValue(forKey: key) { return (key, entry) }
    let candidates = outstanding.filter {
      $0.key.destination == key.destination && $0.key.sequence == key.sequence
    }
    guard
      let oldest = candidates.min(by: { ($0.value.sentAt, $0.key.identifier) < ($1.value.sentAt, $1.key.identifier) })
    else { return nil }
    outstanding[oldest.key] = nil
    return (oldest.key, oldest.value)
  }

  /// The whole echo request message (RFC 792 section 4, RFC 4443 section 4.1): type 8 / 128, code 0, checksum (IPv4
  /// only: the kernel fills in the ICMPv6 one on a datagram socket), `identifier`, the app's sequence, data.
  private static func message(_ request: EchoRequest, identifier: UInt16, payload: ArraySlice<UInt8>) -> [UInt8] {
    let v6 = request.source.family == .v6
    var message: [UInt8] = [
      v6 ? 128 : 8, 0, 0, 0,
      UInt8(truncatingIfNeeded: identifier >> 8), UInt8(truncatingIfNeeded: identifier),
      UInt8(truncatingIfNeeded: request.sequence >> 8), UInt8(truncatingIfNeeded: request.sequence),
    ]
    message += payload
    if !v6 {
      let sum = checksum(message[...])
      message[2] = UInt8(truncatingIfNeeded: sum >> 8)
      message[3] = UInt8(truncatingIfNeeded: sum)
    }
    return message
  }

  private static func word(_ message: ArraySlice<UInt8>, _ offset: Int) -> UInt16 {
    let at = message.startIndex + offset
    return UInt16(message[at]) << 8 | UInt16(message[at + 1])
  }

  /// Internet checksum (RFC 1071); an odd last byte counts as the high byte of a word.
  private static func checksum(_ message: ArraySlice<UInt8>) -> UInt16 {
    var sum: UInt32 = 0
    var i = message.startIndex
    while i + 1 < message.endIndex {
      sum &+= UInt32(message[i]) << 8 | UInt32(message[i + 1])
      i += 2
    }
    if i < message.endIndex { sum &+= UInt32(message[i]) << 8 }
    while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
    return ~UInt16(sum)
  }
}
