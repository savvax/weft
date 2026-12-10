import Dispatch
import Synchronization
import WeftShared

/// Sends of one UDP socket, off the engine queue. On a real Mac a QUIC upload kept the engine thread at
/// 100 %, 70 % of it in `sendto` (about 10 us a datagram in the kernel), and capped the upload below the
/// direct one. A serial queue keeps the datagrams in order and lets the kernel's work run on another
/// core. At most `limit` bytes wait; past that a datagram is dropped, as a full socket buffer would.
///
/// Datagrams are batched: a `queue.async` per datagram (closure, dispatch and often a worker wakeup each)
/// cost as much CPU as the sends themselves. Datagrams that arrive while a drain is scheduled or running
/// join its next batch, and the drain loops until nothing waits, so a burst costs one wakeup.
///
/// A socket that has sent only to one destination is connected to it after `connectAfter` datagrams: on a
/// real Mac `send` on a connected socket cost 2.8 us of CPU and `sendto` on an unconnected one 9.2 us, as
/// the kernel looks the route up for each. A connected socket hears only its peer, so the first datagram to
/// another destination disconnects it for good: a swarm session must hear anyone.
final class DatagramSender: Sendable {
  static let limit = 4 << 20
  static let connectAfter = 16

  private struct Datagram {
    let bytes: [UInt8]
    let destination: Endpoint
  }

  private struct State {
    var pending: [Datagram] = []
    /// Bytes queued and not yet sent: `pending` plus the batch being sent.
    var bytes = 0
    /// A drain is scheduled or running; a new one is scheduled only when this is false.
    var draining = false
    /// Closed by the drain once nothing waits.
    var closing: Int32?
    /// Read and written only by the drain, which never runs twice at once.
    var peer = Peer()
  }

  private struct Peer {
    /// The one destination so far, and how many datagrams went to it.
    var only: Endpoint?
    var count = 0
    /// Sent to two destinations: never connected again.
    var shared = false
    var connected = false
  }

  private let queue: DispatchQueue

  /// `queue` is serial and shared by every socket: a queue per socket ran the sends of many sockets at
  /// once on a real Mac, they contended for the one interface in the kernel, and `sendto` cost twice as
  /// much CPU.
  init(queue: DispatchQueue) {
    self.queue = queue
  }
  private let state = Mutex(State())

  /// False when the datagram is dropped. A send that fails later in the kernel is not reported, as UDP
  /// would not either.
  func send(_ fd: Int32, _ payload: ArraySlice<UInt8>, to destination: Endpoint) -> Bool {
    let size = payload.count
    // Copied outside the lock: the caller's buffer is reused for the next packet.
    let datagram = Datagram(bytes: Array(payload), destination: destination)
    let verdict: (accepted: Bool, schedule: Bool) = state.withLock { state in
      guard state.bytes + size <= Self.limit else { return (false, false) }
      state.bytes += size
      state.pending.append(datagram)
      defer { state.draining = true }
      return (true, !state.draining)
    }
    if verdict.schedule { queue.async { self.drain(fd) } }
    return verdict.accepted
  }

  /// After every send already queued: the descriptor's number must not be reused under them.
  func close(_ fd: Int32) {
    let schedule = state.withLock { state in
      state.closing = fd
      defer { state.draining = true }
      return !state.draining
    }
    if schedule { queue.async { self.drain(fd) } }
  }

  private func drain(_ fd: Int32) {
    // Two arrays swap roles under the lock, so neither is reallocated once grown.
    var batch: [Datagram] = []
    var sent = 0
    var peer = state.withLock { $0.peer }
    while true {
      let next: (more: Bool, close: Int32?) = state.withLock { [peer] state in
        state.peer = peer
        state.bytes -= sent
        batch.removeAll(keepingCapacity: true)
        swap(&batch, &state.pending)
        guard batch.isEmpty else { return (true, nil) }
        state.draining = false
        defer { state.closing = nil }
        return (false, state.closing)
      }
      guard next.more else {
        if let closing = next.close { Fd.close(closing) }
        return
      }
      sent = 0
      for datagram in batch {
        Self.send(fd, datagram, &peer)
        sent += datagram.bytes.count
      }
    }
  }

  private static func send(_ fd: Int32, _ datagram: Datagram, _ peer: inout Peer) {
    let destination = datagram.destination
    if peer.only != destination {
      if peer.connected { Fd.disconnect(fd) }
      peer = Peer(only: destination, count: 0, shared: peer.shared || peer.only != nil, connected: false)
    }
    peer.count += 1
    if !peer.connected, !peer.shared, peer.count >= connectAfter, (try? Fd.connect(fd, to: destination)) == false {
      peer.connected = true
    }
    if peer.connected {
      while Fd.send(fd, datagram.bytes[...]) < 0, errno == EINTR {}
    } else {
      while Fd.sendto(fd, datagram.bytes[...], to: destination) < 0, errno == EINTR {}
    }
  }
}
