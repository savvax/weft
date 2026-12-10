import Darwin
import Dispatch
import OSLog
import WeftCore
import WeftEngine
import WeftShared

/// `TcpPort` over BSD sockets. The listeners accept on `EngineActor.queue`; a dial is a
/// non-blocking `connect` bound to one interface, finished by its write source or cut by its timer.
/// Contract: `onEvent` is set before the first command and is called only on the engine queue, never from
/// inside a command; a dial ends in exactly one `.connected` or `.failed`, in none after `cancel`, and
/// `stopListening` leaves dials alone. Every descriptor closes in the cancel handler of its last source,
/// or at once when it has none.
@EngineActor public final class TcpSockets: TcpPort {
  public var onEvent: (@EngineActor (TcpEvent) -> Void)?

  /// One dial in flight; `fd` is -1 when the socket is gone and only its event is still pending.
  private struct Dial {
    var fd: Int32
    var source: DispatchSourceWrite?
    var timer: DispatchSourceTimer?
  }

  private enum Outcome {
    case connected
    case failed(DialFailure)
  }

  private var listeners: [AddressFamily: DispatchSourceRead] = [:]
  private var dials: [FlowID: Dial] = [:]
  /// Descriptors whose source is being cancelled; the cancel handler closes them.
  private var closing: Set<Int32> = []

  public init() {}

  public func listen(on address: IPAddress) throws(SocketError) -> UInt16 {
    stopListening(address.family)
    let fd = try Fd.streamSocket(family: address.family)
    do {
      try Fd.setReuseAddress(fd)
      try Fd.setNonBlocking(fd)
      try Fd.bind(fd, to: Endpoint(address, 0))
      try Fd.listen(fd)
      let port = try Fd.localEndpoint(fd).port
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      // Strong on purpose: `stopListening()` cancels the source, which ends the cycle and closes the listener.
      source.setEventHandler { [unowned source] in
        EngineActor.assumeIsolated { self.acceptConnections(on: fd, source: source) }
      }
      source.setCancelHandler { Fd.close(fd) }
      listeners[address.family] = source
      source.resume()
      return port
    } catch {
      Logger(subsystem: "org.weft", category: "tcp").error(
        "listener \(String(describing: address.family), privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      Fd.close(fd)
      throw error
    }
  }

  public func dial(_ id: FlowID, to destination: Endpoint, via interface: InterfaceID, options: DialOptions) {
    if dials[id] != nil { cancel(id) }
    var dial = Dial(fd: -1)
    do {
      dial.fd = try Fd.streamSocket(family: destination.address.family)
      try Fd.setNonBlocking(dial.fd)
      try Fd.setNoSigPipe(dial.fd)
      try Fd.setNoDelay(dial.fd)
      try Fd.setKeepAlive(dial.fd, idle: options.keepAlive)
      try Fd.bindInterface(dial.fd, family: destination.address.family, index: interface.index)
      if try Fd.connect(dial.fd, to: destination) {
        let fd = dial.fd
        // Both handlers hold `self` strongly on purpose: `finish` / `cancel` cancels source and timer,
        // which ends the cycles.
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: EngineActor.queue)
        source.setEventHandler { EngineActor.assumeIsolated { self.writable(id) } }
        source.setCancelHandler { EngineActor.assumeIsolated { self.sourceCancelled(fd) } }
        let timer = DispatchSource.makeTimerSource(queue: EngineActor.queue)
        timer.schedule(deadline: .now() + .milliseconds(milliseconds(options.timeout)))
        timer.setEventHandler { EngineActor.assumeIsolated { self.finish(id, .failed(.timeout)) } }
        dial.source = source
        dial.timer = timer
        dials[id] = dial
        source.resume()
        timer.resume()
        return
      }
    } catch {
      if dial.fd >= 0 { Fd.close(dial.fd) }
      dials[id] = Dial(fd: -1)
      let failure = Fd.dialFailure(error)
      EngineActor.queue.async { EngineActor.assumeIsolated { self.finish(id, .failed(failure)) } }
      return
    }
    // Connected inside `connect` (loopback does that): still report it from the queue, not from `dial`.
    dials[id] = dial
    EngineActor.queue.async { EngineActor.assumeIsolated { self.finish(id, .connected) } }
  }

  public func cancel(_ id: FlowID) {
    if let dial = dials.removeValue(forKey: id) { abandon(dial) }
  }

  public func stopListening() {
    for source in listeners.values { source.cancel() }
    listeners = [:]
  }

  private func stopListening(_ family: AddressFamily) {
    if let source = listeners.removeValue(forKey: family) { source.cancel() }
  }

  // MARK: On the engine queue

  private func acceptConnections(on listener: Int32, source: DispatchSourceRead) {
    while true {
      switch Fd.accept(from: listener) {
      case .none:
        return
      case .socket(let fd, let peer):
        if let peer, (try? Fd.setAcceptedOptions(fd)) != nil {
          onEvent?(.accepted(StreamSocket(fd: fd), peer: peer))
        } else {
          Fd.close(fd)
        }
      case .exhausted:
        // Out of descriptors: the listener would fire again at once and spin the engine queue. It pauses
        // instead; the app's handshake waits in the backlog (its SYN is held) until descriptors free up.
        source.suspend()
        EngineActor.queue.asyncAfter(deadline: .now() + .milliseconds(Self.exhaustedPauseMilliseconds)) {
          source.resume()
        }
        return
      }
    }
  }

  /// How long a listener rests after running out of descriptors.
  static let exhaustedPauseMilliseconds = 100

  private func writable(_ id: FlowID) {
    guard let dial = dials[id] else { return }
    let error = Fd.pendingError(dial.fd)
    finish(id, error == 0 ? .connected : .failed(Fd.dialFailure(error)))
  }

  /// Ends the dial: stops its sources, hands the socket over or closes it, then reports `outcome`.
  private func finish(_ id: FlowID, _ outcome: Outcome) {
    guard let dial = dials.removeValue(forKey: id) else { return }
    switch outcome {
    case .connected:
      dial.timer?.cancel()
      dial.source?.cancel()
      onEvent?(.connected(id, StreamSocket(fd: dial.fd)))
    case .failed(let failure):
      abandon(dial)
      onEvent?(.failed(id, failure))
    }
  }

  /// Closes the dial's socket without an event: through the cancel handler while a source is alive.
  private func abandon(_ dial: Dial) {
    dial.timer?.cancel()
    if let source = dial.source {
      closing.insert(dial.fd)
      source.cancel()
    } else if dial.fd >= 0 {
      Fd.close(dial.fd)
    }
  }

  private func sourceCancelled(_ fd: Int32) {
    if closing.remove(fd) != nil { Fd.close(fd) }
  }
}

/// A dial timeout for `DispatchSourceTimer`, in whole milliseconds.
private func milliseconds(_ duration: Duration) -> Int {
  let parts = duration.components
  return Int(min(parts.seconds, 1_000_000_000)) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
}
