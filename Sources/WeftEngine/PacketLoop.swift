import WeftCore

/// Reads the adapter dry and acts on each packet. One buffer for every
/// packet, no allocation and no clock on the `.write` path; what is dropped is counted for diagnostics.
/// Fragments go to a `Reassembler`; a completed packet is handled like a fresh read.
@EngineActor final class PacketLoop {
  /// The utun MTU never exceeds the largest IP packet, and `TunPort` requires at least this much room.
  static let bufferSize = 65_536

  private let director: TcpDirector
  private let now: @EngineActor () -> Instant
  private var buffer = [UInt8](repeating: 0, count: PacketLoop.bufferSize)
  private var reassembler: Reassembler
  private(set) var counters = EngineCounters()
  /// Datagrams and echo requests handed to the UDP path. Without a handler they are dropped and counted.
  var onUdp: (@EngineActor (UdpDatagram, inout [UInt8]) -> Void)?
  var onEcho: (@EngineActor (EchoRequest, inout [UInt8]) -> Void)?
  private(set) var droppedDatagrams: UInt64 = 0

  init(director: TcpDirector, tuning: Tuning = .standard, now: @escaping @EngineActor () -> Instant = { .zero }) {
    self.director = director
    self.now = now
    reassembler = Reassembler(tuning: tuning)
  }

  /// At most `batch` packets the adapter has queued; the device signals again for the rest, so the other
  /// work of the engine queue (sockets, the control socket, `off`) is never starved. `nat` is the
  /// engine's table as it is now.
  func readable(via tun: any TunPort, nat: NatTable) {
    for _ in 0..<Self.batch {
      guard let length = tun.read(into: &buffer) else { return }
      act(on: process(&buffer, length: length, nat: nat), length: length, via: tun, nat: nat)
    }
  }

  static let batch = 256

  /// Once per tick: datagrams whose fragments did not all arrive in time disappear.
  func tick(now: Instant) {
    reassembler.expire(now: now)
  }

  private func act(on action: PacketAction, length: Int, via tun: any TunPort, nat: NatTable) {
    switch action {
    case .write(let n), .reply(let n, _):
      tun.write(buffer, length: n)
      if case .reply(_, .protocolUnreachable) = action { counters.unsupportedProtocol += 1 }
    case .tcpOpen(let open):
      // The SYN is held until the outgoing connection exists.
      director.open(open, syn: Array(buffer[0..<length]))
    case .udp(let datagram):
      if let onUdp { onUdp(datagram, &buffer) } else { droppedDatagrams += 1 }
    case .echo(let echo):
      if let onEcho { onEcho(echo, &buffer) } else { droppedDatagrams += 1 }
    case .drop(.malformed):
      counters.malformedPackets += 1
    case .drop(.loopGuard):
      counters.loopDrops += 1
    case .drop(.fragment):
      reassembled(length: length, via: tun, nat: nat)
    case .drop(.ignored) where Self.isIPv6Fragment(buffer):
      reassembled(length: length, via: tun, nat: nat)
    case .drop:
      break  // nothing to do
    }
  }

  /// IPv6 Fragment header directly behind the fixed header (Next Header 44): the only IPv6 fragment
  /// `process` leaves whole, as it does IPv4 fragments.
  private static func isIPv6Fragment(_ buffer: [UInt8]) -> Bool {
    buffer[0] >> 4 == 6 && buffer[6] == 44
  }

  /// The fragment goes to the reassembler; a packet completed by it is processed
  /// exactly like one just read, in the same buffer (it fits: an IP packet is at most 65 535 bytes).
  private func reassembled(length: Int, via tun: any TunPort, nat: NatTable) {
    guard let packet = reassembler.add(buffer[0..<length], now: now()) else { return }
    buffer.replaceSubrange(0..<packet.count, with: packet)
    act(on: process(&buffer, length: packet.count, nat: nat), length: packet.count, via: tun, nat: nat)
  }
}
