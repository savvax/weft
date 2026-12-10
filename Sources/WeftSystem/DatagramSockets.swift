import Darwin
import Dispatch
import WeftCore
import WeftEngine
import WeftShared

/// `DatagramsPort` over BSD sockets. Both kinds are bound to the interface with `IP_BOUND_IF` /
/// `IPV6_BOUND_IF`. A UDP socket is also bound to the wildcard address with port 0 and never connected: one
/// socket per link sends to any destination and hears from any source. ICMP echo uses the unprivileged
/// `SOCK_DGRAM` echo sockets of macOS; the engine builds and reads whole ICMP messages.
@EngineActor public final class DatagramSockets: DatagramsPort {
  /// One for all UDP sockets, see `DatagramSender`.
  private let sendQueue = DispatchQueue(label: "org.weft.udp-send", qos: .userInitiated)

  public init() {}

  public func open(_ kind: DatagramKind, family: AddressFamily, via interface: InterfaceID) throws(SocketError)
    -> any DatagramSocket
  {
    let fd = try Fd.datagramSocket(kind, family: family)
    do {
      try Fd.setNonBlocking(fd)
      try Fd.bindInterface(fd, family: family, index: interface.index)
      if kind == .udp { try Fd.bind(fd, to: Endpoint(family == .v4 ? .v4(0) : .v6(0), 0)) }
      return BoundDatagram(fd: fd, kind: kind, family: family, sendQueue: sendQueue)
    } catch {
      Fd.close(fd)
      throw error
    }
  }
}

/// One UDP or ICMP echo socket, created by `DatagramSockets` with its options already set.
/// Contract: `send` never blocks (a UDP one only queues the datagram, see `DatagramSender`) and `receive` is
/// a single syscall that never blocks; `onReadable` fires on the engine
/// queue while it is set and a datagram waits; after `close` every method is inert and nothing fires. The
/// descriptor closes in the cancel handler of the source, or at once when none is alive.
@EngineActor final class BoundDatagram: DatagramSocket {
  var onReadable: (@EngineActor () -> Void)? {
    didSet { watch(reading: onReadable != nil) }
  }

  let fd: Int32
  private let kind: DatagramKind
  private let family: AddressFamily
  /// UDP only: an echo socket carries a few probes, not traffic.
  private let sender: DatagramSender?
  private var source: DispatchSourceRead?
  /// Sources created whose cancel handler has not run yet.
  private var liveSources = 0
  private var closed = false

  init(fd: Int32, kind: DatagramKind, family: AddressFamily, sendQueue: DispatchQueue) {
    self.fd = fd
    self.kind = kind
    self.family = family
    sender = kind == .udp ? DatagramSender(queue: sendQueue) : nil
  }

  func send(_ payload: ArraySlice<UInt8>, to destination: Endpoint) -> Bool {
    guard !closed else { return false }
    if let sender { return sender.send(fd, payload, to: destination) }
    // The port of an ICMP destination means nothing to the kernel.
    let target = kind == .icmpEcho ? Endpoint(destination.address, 0) : destination
    while true {
      if Fd.sendto(fd, payload, to: target) >= 0 { return true }
      if errno != EINTR { return false }
    }
  }

  func receive(into buffer: inout [UInt8]) -> (length: Int, from: Endpoint)? {
    guard !closed, !buffer.isEmpty else { return nil }
    while true {
      let (count, sender) = Fd.recvfrom(fd, into: &buffer)
      guard count >= 0 else {
        if errno == EINTR { continue }
        return nil  // EAGAIN or an error: nothing to deliver either way
      }
      guard let from = sender else { continue }
      switch kind {
      case .udp:
        return (count, from)
      case .icmpEcho:
        if let length = echoReply(in: &buffer, count: count) { return (length, Endpoint(from.address, 0)) }
      }
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    if let source = source {
      self.source = nil
      source.cancel()
    }
    if liveSources == 0 { release() }
  }

  private func watch(reading: Bool) {
    guard !closed else { return }
    if reading, source == nil {
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      // Strong on purpose: the owner's `close()` cancels the source, which ends the cycle and closes the socket.
      source.setEventHandler { EngineActor.assumeIsolated { if !self.closed { self.onReadable?() } } }
      source.setCancelHandler { EngineActor.assumeIsolated { self.sourceCancelled() } }
      liveSources += 1
      self.source = source
      source.resume()
    } else if !reading, let source = source {
      self.source = nil
      source.cancel()
    }
  }

  private func sourceCancelled() {
    liveSources -= 1
    if closed, liveSources == 0 { release() }
  }

  private func release() {
    if let sender { sender.close(fd) } else { Fd.close(fd) }
  }

  /// The echo reply among the `count` bytes read, moved to the front of `buffer`: macOS puts the IPv4 header
  /// in front of it, which is dropped here (IHL x 4 bytes); IPv6 arrives bare. Nil for any other ICMP
  /// message or a malformed one, which is skipped.
  private func echoReply(in buffer: inout [UInt8], count: Int) -> Int? {
    switch family {
    case .v4:
      guard count >= 20, buffer[0] >> 4 == 4 else { return nil }
      let header = Int(buffer[0] & 0x0f) * 4
      guard header >= 20, count >= header + 8, buffer[header] == UInt8(ICMP_ECHOREPLY) else { return nil }
      let length = count - header
      buffer.replaceSubrange(0..<length, with: Array(buffer[header..<count]))
      return length
    case .v6:
      guard count >= 8, buffer[0] == UInt8(ICMP6_ECHO_REPLY) else { return nil }
      return count
    }
  }
}
