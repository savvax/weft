import WeftCore
import WeftShared

/// Holds the SYN of each new TCP flow, dials through the chosen link, repeats once through another on a
/// link failure, answers the app as a direct connection would, and joins the accepted socket with the
/// outgoing one in a `Relay`. Decisions and time come in as closures, so
/// a test needs only a stub `decide`. The silent transfer lives in `TcpDirector+Transfer.swift`.
@EngineActor final class TcpDirector {
  /// A connected flow whose listener accept stays out this long is closed: the kernel never finished its
  /// handshake with the listener, so the pool endpoint would stay taken. A chosen value.
  static let acceptTimeout = Duration.seconds(10)
  /// Room for the largest reply Weft builds: an ICMP error quoting the SYN.
  private static let replySize = 65_536

  let tcp: any TcpPort
  private let tuning: Tuning
  private let buffer: ReadBuffer
  private let decide: @EngineActor (FlowRequest) -> Decision
  private let writeToTun: @EngineActor ([UInt8], Int) -> Void
  let now: @EngineActor () -> Instant
  private let flowClosed: @EngineActor (FlowID, Instant) -> Void
  private let linkLost: @EngineActor (LinkID, Instant) -> Void
  /// A managed dial failed through its link; the registry then probes it.
  let linkFailed: @EngineActor (LinkID, Instant) -> Void
  /// The first chunk a relay read from the app of flow `id`; the link to re-dial
  /// the flow through (silent transfer), nil to carry on.
  let transfer: @EngineActor (FlowID, ArraySlice<UInt8>) -> LinkID?
  /// The re-dial succeeded: the policy's accounting and the decision log follow.
  let moved: @EngineActor (FlowRequest, LinkID) -> Void

  /// Address translation of the open session; the engine creates it with the adapter and drops it with it.
  var nat: NatTable?
  var flows: [FlowID: TcpFlow] = [:]
  /// The live flow of each app socket pair: a repeated SYN finds it and is ignored.
  private var live: [FlowKey: FlowID] = [:]
  /// Pool entries of flows that closed, kept until this instant: the kernel sends a released connection's
  /// RST only when the socket really closes, after `abort()` returned, and the loop guard drops that RST
  /// without the entry. The entry also keeps the endpoint from being given to a new flow
  /// meanwhile.
  private var retired: [FlowKey: Instant] = [:]
  /// Links as of the last change, for dial options.
  private var links: [LinkState] = []
  private var knownLinks: Set<LinkID> = []
  private var nextID: FlowID = 0
  private var reply = [UInt8](repeating: 0, count: TcpDirector.replySize)
  private(set) var counters = EngineCounters()

  init(
    tcp: any TcpPort, tuning: Tuning, buffer: ReadBuffer,
    decide: @escaping @EngineActor (FlowRequest) -> Decision,
    writeToTun: @escaping @EngineActor ([UInt8], Int) -> Void, now: @escaping @EngineActor () -> Instant,
    flowClosed: @escaping @EngineActor (FlowID, Instant) -> Void,
    linkLost: @escaping @EngineActor (LinkID, Instant) -> Void,
    linkFailed: @escaping @EngineActor (LinkID, Instant) -> Void = { _, _ in },
    transfer: @escaping @EngineActor (FlowID, ArraySlice<UInt8>) -> LinkID? = { _, _ in nil },
    moved: @escaping @EngineActor (FlowRequest, LinkID) -> Void = { _, _ in }
  ) {
    self.tcp = tcp
    self.tuning = tuning
    self.buffer = buffer
    self.decide = decide
    self.writeToTun = writeToTun
    self.now = now
    self.flowClosed = flowClosed
    self.linkLost = linkLost
    self.linkFailed = linkFailed
    self.transfer = transfer
    self.moved = moved
  }

  /// FlowIDs are one sequence for TCP and UDP (`UdpMux` asks here too): `FlowPolicy` keys its live flows by id.
  func nextFlowID() -> FlowID {
    nextID += 1
    return nextID
  }

  /// The SYN is held and the flow dialed, or answered at once when it cannot be carried.
  func open(_ open: TcpOpen, syn: [UInt8]) {
    guard live[open.key] == nil else { return }  // a repeated SYN while the first is pending
    let request = FlowRequest(id: nextFlowID(), transport: .tcp, source: open.source, destination: open.destination)
    switch decide(request) {
    case .managed(let link, let retry, _): dial(syn, request, interface: link, link: link, retry: retry)
    case .passThrough(let interface, _): dial(syn, request, interface: interface, link: nil, retry: nil)
    case .reject(let rejection, _): reject(syn, request, rejection)
    }
  }

  /// `TcpPort` events for the flows.
  func handle(_ event: TcpEvent) {
    switch event {
    case .accepted(let stream, let peer): accepted(stream, peer: peer)
    case .connected(let id, let stream): connected(id, stream)
    case .failed(let id, let failure): failed(id, failure)
    }
  }

  /// Answer like a direct connection; one repeated attempt through the retry link on a link
  /// failure, nothing at all after a silence.
  func failed(_ id: FlowID, _ failure: DialFailure) {
    guard let flow = flows[id] else { return }
    if flow.transfer != nil { return transferFailed(id, flow, failure) }  // silent transfer failed
    guard case .dialing(let syn, _, let retry, let attempt) = flow.phase else { return }
    switch failure {
    case .refused:
      close(flow, answering: PacketCodec.reset(answering: syn, into: &reply))
    case .unreachable(let kind):
      close(flow, answering: PacketCodec.unreachable(kind, answering: syn, into: &reply))
    case .linkDown, .timeout:
      if let link = flow.link { linkFailed(link, now()) }
      if attempt == 1, let retry {
        var again = flow
        again.link = retry
        again.phase = .dialing(syn: syn, interface: retry, retry: nil, attempt: 2)
        flows[id] = again
        tcp.dial(id, to: flow.request.destination, via: retry, options: options(through: retry))
      } else if failure == .linkDown {
        close(flow, answering: PacketCodec.unreachable(.network, answering: syn, into: &reply))
      } else {
        close(flow, answering: nil)  // the app times out on its own
      }
    }
  }

  /// The outgoing connection exists, so the SYN is released with translated addresses; the
  /// kernel then completes the app's handshake with the listener.
  func connected(_ id: FlowID, _ stream: any StreamPort) {
    guard let flow = flows[id] else {
      stream.abort()
      return
    }
    if let link = flow.transfer { return transferred(id, flow, link: link, stream: stream) }  // silent transfer done
    guard case .dialing(let syn, _, _, _) = flow.phase else {
      stream.abort()
      return
    }
    var packet = syn
    guard let length = translate(&packet, for: flow.key) else {
      stream.abort()
      close(flow, answering: PacketCodec.reset(answering: syn, into: &reply))
      return
    }
    writeToTun(packet, length)
    flows[id]?.phase = .connected(outgoing: stream, since: now())
  }

  /// Only the listener's accept of a peer with a NAT entry joins its outgoing stream.
  func accepted(_ stream: any StreamPort, peer: Endpoint) {
    guard let key = nat?.flow(forPool: peer), let id = live[key], let flow = flows[id],
      case .connected(let outgoing, _) = flow.phase
    else {
      stream.abort()
      return
    }
    let relay = Relay(app: stream, outgoing: outgoing, buffer: buffer) { [weak self] _ in self?.finished(id) }
    relay.onFirstChunk = { [weak self] chunk in self?.firstChunk(id, chunk) ?? false }
    flows[id]?.phase = .relaying(relay)
    relay.start()
  }

  /// Once per tick: a connected flow the listener did not accept in time is closed, and the pool entries
  /// whose grace ran out are released.
  func tick(now: Instant) {
    for key in retired.filter({ now >= $0.value }).keys {
      nat?.remove(key)
      retired[key] = nil
    }
    let expired = flows.values.filter { flow in
      if case .connected(_, let since) = flow.phase { return now - since >= Self.acceptTimeout }
      return false
    }
    for flow in expired { abort(flow.id) }
  }

  /// A family stopped capturing, so its managed flows are closed before they bypass the tunnel;
  /// pass-through flows keep their natural route.
  func captureStopped(_ family: AddressFamily) {
    for flow in flows.values.filter({ $0.link != nil && $0.request.family == family }) { abort(flow.id) }
  }

  /// A link that went away takes its flows with it, and the policy hears of it.
  func linksChanged(_ links: [LinkState]) {
    self.links = links
    let current = Set(links.map(\.id))
    for link in knownLinks.subtracting(current).sorted() {
      for flow in flows.values.filter({ $0.link == link }) { abort(flow.id) }
      linkLost(link, now())
    }
    knownLinks = current
  }

  /// The session ended: every flow, pass-through included, loses its sockets, and the NAT table with them.
  func sessionEnded() {
    for id in flows.keys.sorted() { abort(id) }
    nat = nil
    retired = [:]
  }

  /// Bytes each live managed relay moved since the last call (rx: internet -> app), for `FlowPolicy.observe`.
  func takeBytes() -> [FlowID: ByteCounts] {
    var moved: [FlowID: ByteCounts] = [:]
    for (id, flow) in flows where flow.link != nil {
      if case .relaying(let relay) = flow.phase { moved[id] = relay.takeBytes() }
    }
    return moved
  }

  // MARK: - Transitions

  private func dial(
    _ syn: [UInt8], _ request: FlowRequest, interface: InterfaceID, link: LinkID?, retry: LinkID?
  ) {
    let flow = TcpFlow(
      id: request.id, request: request, link: link,
      phase: .dialing(syn: syn, interface: interface, retry: retry, attempt: 1))
    flows[request.id] = flow
    live[flow.key] = request.id
    counters.tcpFlows = flows.count
    tcp.dial(request.id, to: request.destination, via: interface, options: options(through: interface))
  }

  /// The policy cannot carry the flow, so the app gets what a direct connection would get.
  private func reject(_ syn: [UInt8], _ request: FlowRequest, _ rejection: Rejection) {
    let answer: Int?
    switch rejection {
    case .flowLimit, .strictRuleUnavailable:
      if rejection == .flowLimit { counters.flowLimitHits += 1 }
      answer = PacketCodec.reset(answering: syn, into: &reply)
    case .noRoute:
      answer = PacketCodec.unreachable(.network, answering: syn, into: &reply)
    }
    if let answer { writeToTun(reply, answer) }
    flowClosed(request.id, now())  // the policy saw the id in `decide`
  }

  /// Gives the flow its pool endpoint and translates the held SYN in place. Nil without a session or when
  /// the table is full; the entry is released again if the SYN did not translate.
  private func translate(_ packet: inout [UInt8], for key: FlowKey) -> Int? {
    // In place: a copy of the table to insert into would copy both of its dictionaries on every SYN.
    guard nat?.insert(key) != nil, let table = nat else { return nil }
    guard case .write(let length) = process(&packet, length: packet.count, nat: table) else {
      nat?.remove(key)
      return nil
    }
    return length
  }

  /// Both peers get RST and a pending dial is cancelled; the app gets no answer.
  private func abort(_ id: FlowID) {
    guard let flow = flows[id] else { return }
    switch flow.phase {
    case .relaying(let relay): relay.abort()  // its `onFinish` closes the flow
    case .connected(let outgoing, _):
      outgoing.abort()
      close(flow, answering: nil)
    case .dialing:
      tcp.cancel(id)
      close(flow, answering: nil)
    }
  }

  private func finished(_ id: FlowID) {
    if flows[id]?.transfer != nil { tcp.cancel(id) }  // a transfer still dialing goes with its flow
    if let flow = flows[id] { close(flow, answering: nil) }
  }

  /// Terminal: the reply goes out first, then the policy's flow and our own record. The NAT entry goes at
  /// once only for a flow whose SYN never left; otherwise it stays for `tuning.natEntryGrace` (`retired`).
  private func close(_ flow: TcpFlow, answering answer: Int?) {
    if let answer { writeToTun(reply, answer) }
    switch flow.phase {
    case .connected, .relaying: retired[flow.key] = now() + tuning.natEntryGrace
    case .dialing: nat?.remove(flow.key)
    }
    flowClosed(flow.id, now())
    flows[flow.id] = nil
    live[flow.key] = nil
    counters.tcpFlows = flows.count
  }

  // MARK: - Dial options

  /// The timeout follows the link's rtt when known, else the maximum; an expensive link keeps
  /// its connections alive less often.
  func options(through interface: InterfaceID) -> DialOptions {
    let link = links.first { $0.id == interface }
    let timeout =
      link?.rtt.map {
        min(max($0 * tuning.dialTimeoutRttFactor, tuning.dialTimeoutMin), tuning.dialTimeoutMax)
      } ?? tuning.dialTimeoutMax
    return DialOptions(
      timeout: timeout, keepAlive: link?.isExpensive == true ? tuning.keepAliveExpensive : tuning.keepAlive)
  }
}
