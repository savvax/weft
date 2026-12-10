import WeftCore
import WeftShared

/// Carries the app's UDP: each new session asks for its link, every (session,
/// interface) pair gets one outgoing socket so peers see a stable address, replies are packed for the
/// adapter, and idle sessions are closed. Decisions and time come in as closures, as in `TcpDirector`.
@EngineActor final class UdpMux {
  private let datagrams: any DatagramsPort
  private let tuning: Tuning
  private let decide: @EngineActor (FlowRequest) -> Decision
  /// The routing table without Weft's routes, consulted for each new destination of a session.
  private let table: @EngineActor () -> RoutingTable
  private let nextID: @EngineActor () -> FlowID
  private let writeToTun: @EngineActor ([UInt8], Int) -> Void
  private let now: @EngineActor () -> Instant
  private let flowClosed: @EngineActor (FlowID, Instant) -> Void
  /// Swarm mode switched off by the user: then a session keeps one link whatever it contacts, save for a
  /// destination with a known site.
  private let swarm: @EngineActor () -> Bool
  /// The site name known for an address, or nil.
  private let site: @EngineActor (IPAddress) -> String?

  private var sessions: [Endpoint: UdpSession] = [:]
  /// Holds `tuning.maxDatagram`, so the largest reply is never cut.
  private var received: [UInt8]
  private var reply = [UInt8](repeating: 0, count: PacketLoop.bufferSize)
  /// MTU of the adapter, nil without a session. A reply that does not fit goes out as fragments.
  var adapterMTU: Int?
  /// Identification of the next fragmented reply; one per reply, so the app's stack tells them apart.
  private var identification: UInt32 = 0
  private(set) var counters = EngineCounters()
  /// Bytes the managed flows moved since the last `takeBytes()`, by flow: rx from peers, tx to them.
  private var moved: [FlowID: ByteCounts] = [:]

  init(
    datagrams: any DatagramsPort, tuning: Tuning, table: @escaping @EngineActor () -> RoutingTable,
    nextID: @escaping @EngineActor () -> FlowID, decide: @escaping @EngineActor (FlowRequest) -> Decision,
    writeToTun: @escaping @EngineActor ([UInt8], Int) -> Void, now: @escaping @EngineActor () -> Instant,
    flowClosed: @escaping @EngineActor (FlowID, Instant) -> Void,
    swarm: @escaping @EngineActor () -> Bool = { true },
    site: @escaping @EngineActor (IPAddress) -> String? = { _ in nil }
  ) {
    self.datagrams = datagrams
    self.tuning = tuning
    self.table = table
    self.nextID = nextID
    self.decide = decide
    self.writeToTun = writeToTun
    self.now = now
    self.flowClosed = flowClosed
    self.swarm = swarm
    self.site = site
    received = [UInt8](repeating: 0, count: max(PacketLoop.bufferSize, tuning.maxDatagram))
  }

  /// A datagram from an app (`.udp` of `process`); its data is `buffer[payload]`.
  func datagram(_ datagram: UdpDatagram, in buffer: [UInt8]) {
    let at = now()
    var session: UdpSession
    if let known = sessions[datagram.source] {
      session = known
    } else {
      // At most `maxUdpSessions` live sessions; beyond that the datagram is dropped.
      guard sessions.count < tuning.maxUdpSessions else {
        counters.flowLimitHits += 1
        return
      }
      guard let opened = open(datagram, packet: Array(buffer[0..<datagram.payload.upperBound]), at: at) else {
        return
      }
      sessions[datagram.source] = opened
      counters.udpSessions = sessions.count
      session = opened
    }
    session.lastActivity = at
    // One link per session and no second decision, save for a new destination of a managed
    // session that `UdpSwarm` decides on its own (swarm, known site); only a
    // destination behind a more specific route (VPN subnet, split tunnel) leaves through that route's
    // interface. Without any route the app is told so, as it is for the first datagram of a session.
    guard let natural = table().naturalRoute(to: datagram.destination.address) else {
      return unreachable(Array(buffer[0..<datagram.payload.upperBound]))
    }
    let interface =
      session.link == nil
      ? (natural.isDefault ? session.interface : natural.interface)
      : session.swarm.outgoing(
        to: datagram.destination, natural: natural, source: session.source, interface: session.interface,
        at: at, swarmMode: swarm(), site: site(datagram.destination.address), nextID: nextID, decide: decide)
    sessions[datagram.source] = session
    send(buffer[datagram.payload], to: datagram.destination, via: interface, of: session)
  }

  /// The session of a socket's first datagram, from the policy's decision. Nil when the datagram
  /// was answered as a direct socket would be ("network unreachable" when there is no route; silence
  /// otherwise) or its flow was over the limit.
  private func open(_ datagram: UdpDatagram, packet: [UInt8], at: Instant) -> UdpSession? {
    let request = FlowRequest(
      id: nextID(), transport: .udp, source: datagram.source, destination: datagram.destination)
    switch decide(request) {
    case .managed(let link, _, _):
      return UdpSession(
        id: request.id, source: request.source, link: link, interface: link, lastActivity: at, tuning: tuning)
    case .passThrough(let interface, _):
      return UdpSession(
        id: request.id, source: request.source, link: nil, interface: interface, lastActivity: at,
        tuning: tuning)
    case .reject(let rejection, _):
      // The datagram ends where the IP packet does, so its bytes make the quote of the answer.
      reject(rejection, packet: packet)
      return nil
    }
  }

  /// 30 s after the last datagram of a session nobody answered, 120 s after one that was answered.
  func tick(now: Instant) {
    closeAll { now - $0.lastActivity >= ($0.answered ? tuning.udpIdleAnswered : tuning.udpIdleUnanswered) }
  }

  /// A family stopped capturing; its managed sessions are closed so they do not bypass the tunnel.
  func captureStopped(_ family: AddressFamily) {
    closeAll { $0.link != nil && $0.family == family }
  }

  /// Likewise for sessions: those of a link that is gone are closed. The policy hears of the link from the
  /// director, so closing here only releases the ids it still knows.
  func linksChanged(_ links: [LinkState]) {
    let current = Set(links.map(\.id))
    closeAll { session in session.link.map { !current.contains($0) } ?? false }
    // Destinations pinned to a link that is gone are decided again.
    for source in sessions.keys { sessions[source]?.swarm.linksChanged(current) }
  }

  /// The adapter is gone: every session loses its sockets, pass-through included.
  func sessionEnded() {
    closeAll { _ in true }
    adapterMTU = nil
  }

  /// Bytes each managed flow (a session, or a destination decided on its own) moved since the last call:
  /// for `FlowPolicy.observe` and the share through Weft.
  func takeBytes() -> [FlowID: ByteCounts] {
    let counts = moved
    moved = [:]
    return counts
  }

  // MARK: - Sending

  /// Through the session's socket on `interface`, opened on first use; a datagram whose socket
  /// cannot be opened is dropped. The payload goes whole (a reassembled one too): the kernel
  /// fragments it as the MTU of the link requires.
  private func send(
    _ payload: ArraySlice<UInt8>, to destination: Endpoint, via interface: InterfaceID, of session: UdpSession
  ) {
    let socket = session.sockets[interface] ?? open(interface, of: session)
    if socket?.send(payload, to: destination) == true, session.link != nil {
      moved[session.swarm.flow(for: destination) ?? session.id, default: ByteCounts(rx: 0, tx: 0)].tx +=
        UInt64(payload.count)
    }
  }

  private func open(_ interface: InterfaceID, of session: UdpSession) -> (any DatagramSocket)? {
    guard let socket = try? datagrams.open(.udp, family: session.family, via: interface) else { return nil }
    let key = ObjectIdentifier(socket)
    socket.onReadable = { [weak self] in self?.readable(key, on: interface, of: session.source) }
    sessions[session.source]?.sockets[interface] = socket
    return socket
  }

  /// A reply from any remote endpoint reaches the app as if from that endpoint (STUN, WebRTC, games).
  private func readable(_ key: ObjectIdentifier, on interface: InterfaceID, of source: Endpoint) {
    guard var session = sessions[source], let socket = session.sockets[interface],
      ObjectIdentifier(socket) == key
    else { return }
    var count = 0
    // A bounded batch per signal, as the packet loop reads: the source fires again while datagrams wait,
    // and a fast download cannot hold the engine queue (ticks, the helper's heartbeat) in this loop.
    while count < PacketLoop.batch, let (length, from) = socket.receive(into: &received) {
      count += 1
      if session.link != nil {
        moved[session.swarm.flow(for: from) ?? session.id, default: ByteCounts(rx: 0, tx: 0)].rx +=
          UInt64(length)
      }
      // A peer of a swarm session that writes first is answered where its datagram came from.
      if swarm(), session.link != nil { session.swarm.arrived(from: from, on: interface) }
      // One that fits the adapter's MTU goes as it is; a larger one as fragments
      // with one identification, one write each.
      guard let mtu = adapterMTU,
        let packet = PacketCodec.udp(from: from, to: source, payload: received[0..<length], into: &reply)
      else { continue }
      if packet <= mtu {
        writeToTun(reply, packet)
      } else {
        identification &+= 1
        for fragment in PacketCodec.udpFragments(
          from: from, to: source, payload: received[0..<length], mtu: mtu, identification: identification)
        {
          writeToTun(fragment, fragment.count)
        }
      }
    }
    if count > 0 {
      session.answered = true
      session.lastActivity = now()
      sessions[source] = session
    }
  }

  // MARK: - Closing

  private func closeAll(where condition: (UdpSession) -> Bool) {
    let now = self.now()
    // Sorted: the policy hears of the closures in a fixed order whatever the dictionary order.
    for session in sessions.values.filter(condition).sorted(by: { $0.id < $1.id }) { close(session, now: now) }
  }

  /// The sockets go first, then our record and the policy's flows: the session's and those of its
  /// destinations that got their own decision.
  private func close(_ session: UdpSession, now: Instant) {
    for socket in session.sockets.values { socket.close() }
    sessions[session.source] = nil
    counters.udpSessions = sessions.count
    flowClosed(session.id, now)
    session.swarm.close(now: now, flowClosed: flowClosed)
  }

  /// A session Weft cannot carry is answered as a direct socket would be ("network unreachable"
  /// when there is no route; silence otherwise) and forgotten.
  private func reject(_ rejection: Rejection, packet: [UInt8]) {
    if rejection == .noRoute { unreachable(packet) }
    if rejection == .flowLimit { counters.flowLimitHits += 1 }
  }

  private func unreachable(_ packet: [UInt8]) {
    if let answer = PacketCodec.unreachable(.network, answering: packet, into: &reply) { writeToTun(reply, answer) }
  }
}
