import Dispatch
import WeftCore
import WeftEngine
import WeftShared

/// `ProbePort`: one plain HTTP GET to `host` through the link's interface.
/// The name is resolved with `getaddrinfo` on a private queue, never the engine queue; the connection
/// is a `TcpSockets` dial bound to the interface; the answer is read through its `StreamPort` and judged
/// by `ProbeResponse`. Every probe ends in exactly one `onResult`: a verdict, or `.failure` when no
/// address could be dialled, the connection reset, `timeout` passed for the whole probe, or the answer
/// is not HTTP. Nothing goes anywhere but to `host`.
@EngineActor public final class Prober: ProbePort {
  public var onResult: (@EngineActor (LinkID, ProbeOutcome) -> Void)?

  private struct Probe {
    var link: LinkID
    /// Addresses left to dial, IPv4 first.
    var addresses: [IPAddress]
    /// When the current dial started; the RTT ends at `.connected`.
    var dialled: ContinuousClock.Instant?
    var rtt: Duration?
    var timer: DispatchSourceTimer
    var stream: (any StreamPort)?
    /// Request bytes not yet written.
    var pending: ArraySlice<UInt8>
    var response: [UInt8] = []
  }

  /// Beyond this the answer is not Apple's page; the reader stops and judges what it has.
  private static let responseLimit = 16_384

  private let host: String
  private let port: UInt16
  private let timeout: Duration
  private let request: [UInt8]
  private let tcp = TcpSockets()
  /// Concurrent: one resolution stuck behind a dead primary link must not hold the others.
  private let resolver = DispatchQueue(label: "weft.resolver", qos: .userInitiated, attributes: .concurrent)
  /// The last addresses the name resolved to. A probe dials them at once and the name is resolved again in
  /// the background: the system resolver goes through the primary link, and a probe of another link must
  /// not wait for it (when the primary is dead, every probe failed by timeout).
  private var known: [IPAddress] = []
  private let clock = ContinuousClock()
  private var probes: [FlowID: Probe] = [:]
  private var nextID: FlowID = 0

  public init(host: String = "captive.apple.com", port: UInt16 = 80, timeout: Duration = .seconds(5)) {
    self.host = host
    self.port = port
    self.timeout = timeout
    request = Array("GET /hotspot-detect.html HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8)
    tcp.onEvent = { [weak self] in self?.tcpEvent($0) }
  }

  public func probe(_ link: LinkID) {
    nextID += 1
    let id = nextID
    let timer = DispatchSource.makeTimerSource(queue: EngineActor.queue)
    timer.schedule(deadline: .now() + .milliseconds(milliseconds(timeout)))
    // Strong on purpose: `finish` cancels the timer, which ends the cycle.
    timer.setEventHandler { EngineActor.assumeIsolated { self.finish(id, .failure) } }
    probes[id] = Probe(
      link: link, addresses: [], dialled: nil, rtt: nil, timer: timer, stream: nil, pending: request[...])
    timer.resume()
    let host = self.host
    let port = self.port
    let waiting: FlowID? = known.isEmpty ? id : nil
    if waiting == nil { resolved(id, known) }
    resolver.async {
      let addresses = Prober.resolve(host, port: port)
      EngineActor.queue.async {
        EngineActor.assumeIsolated {
          if !addresses.isEmpty { self.known = addresses }
          if let waiting { self.resolved(waiting, addresses) }
        }
      }
    }
  }

  /// `getaddrinfo` for a TCP connection to `host:port`; blocking, so it runs off the engine queue.
  nonisolated private static func resolve(_ host: String, port: UInt16) -> [IPAddress] {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var result: UnsafeMutablePointer<addrinfo>?
    defer { if let result { freeaddrinfo(result) } }
    guard getaddrinfo(host, "\(port)", &hints, &result) == 0 else { return [] }
    var addresses: [IPAddress] = []
    var cursor = result
    while let info = cursor {
      cursor = info.pointee.ai_next
      if let address = address(info.pointee) { addresses.append(address) }
    }
    return addresses
  }

  private nonisolated static func address(_ info: addrinfo) -> IPAddress? {
    guard let pointer = info.ai_addr else { return nil }
    var storage = sockaddr_storage()
    memcpy(&storage, pointer, min(Int(info.ai_addrlen), MemoryLayout<sockaddr_storage>.size))
    return Fd.endpoint(storage)?.address
  }

  // MARK: On the engine queue

  private func resolved(_ id: FlowID, _ addresses: [IPAddress]) {
    guard var probe = probes[id] else { return }
    var seen = Set<IPAddress>()
    // IPv4 first, then by address: the same order every time, whatever the resolver returned.
    probe.addresses = addresses.filter { seen.insert($0).inserted }.sorted { a, b in
      a.family == b.family ? a < b : a.family == .v4
    }
    probes[id] = probe
    dial(id)
  }

  /// Dials the next address of the probe, or ends it when none is left.
  private func dial(_ id: FlowID) {
    guard var probe = probes[id] else { return }
    guard let address = probe.addresses.first else {
      finish(id, .failure)
      return
    }
    probe.addresses.removeFirst()
    probe.dialled = clock.now
    probes[id] = probe
    tcp.dial(
      id, to: Endpoint(address, port), via: probe.link, options: DialOptions(timeout: timeout, keepAlive: timeout))
  }

  private func tcpEvent(_ event: TcpEvent) {
    switch event {
    case .accepted:
      break
    case .connected(let id, let stream):
      guard var probe = probes[id] else {
        stream.close()
        return
      }
      probe.rtt = probe.dialled.map { $0.duration(to: clock.now) }
      probe.stream = stream
      probes[id] = probe
      stream.onEvent = { [weak self] in self?.streamEvent(id, $0) }
      write(id)
    case .failed(let id, _):
      if probes[id] != nil { dial(id) }
    }
  }

  private func streamEvent(_ id: FlowID, _ event: StreamEvent) {
    switch event {
    case .readable: read(id)
    case .writable: write(id)
    }
  }

  private func write(_ id: FlowID) {
    guard var probe = probes[id], let stream = probe.stream else { return }
    switch stream.write(probe.pending) {
    case .wrote(let count): probe.pending = probe.pending.dropFirst(count)
    case .wouldBlock: break
    case .reset:
      finish(id, .failure)
      return
    }
    probes[id] = probe
    stream.watch(readable: true, writable: !probe.pending.isEmpty)
  }

  private func read(_ id: FlowID) {
    guard var probe = probes[id], let stream = probe.stream else { return }
    var buffer = [UInt8](repeating: 0, count: 4096)
    var ended = false
    reading: while !ended, probe.response.count < Self.responseLimit {
      switch stream.read(into: &buffer) {
      case .data(let count): probe.response.append(contentsOf: buffer[..<count])
      case .wouldBlock: break reading
      case .end: ended = true
      case .reset:
        finish(id, .failure)
        return
      }
    }
    probes[id] = probe
    let over = ended || probe.response.count >= Self.responseLimit
    switch ProbeResponse.classify(probe.response, ended: over) {
    case .needMore: break
    case .success: finish(id, .success(rtt: probe.rtt ?? .zero))
    case .captivePortal: finish(id, .captivePortal)
    case .malformed: finish(id, .failure)
    }
  }

  /// Ends the probe for good: stops its timer, abandons its dial, closes its stream, reports once.
  private func finish(_ id: FlowID, _ outcome: ProbeOutcome) {
    guard let probe = probes.removeValue(forKey: id) else { return }
    probe.timer.cancel()
    tcp.cancel(id)
    probe.stream?.close()
    onResult?(probe.link, outcome)
  }
}

/// A probe timeout for `DispatchTime`, in whole milliseconds.
private func milliseconds(_ duration: Duration) -> Int {
  let parts = duration.components
  return Int(min(parts.seconds, 1_000_000_000)) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
}
