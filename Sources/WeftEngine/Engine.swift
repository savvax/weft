import WeftCore
import WeftShared

/// Facade of the engine: start, commands in, snapshots out. Everything runs on `EngineActor`;
/// no method awaits. Time comes from `now` and from `tick()`, called once per `tuning.tick` by the app.
/// Commands are handled in `Engine+Commands`, helper-session events in `Engine+Session`, site names and
/// the silent transfer in `Engine+Sites`.
@EngineActor public final class Engine {
  /// Called with every state change, and once per tick while `setListening(true)`.
  public var onSnapshot: (@EngineActor (StatusSnapshot) -> Void)?
  /// Unix time of the start of the current local day or month. The engine reads no clock and
  /// knows no calendar, so the app supplies it; nil -> quotas are not counted.
  public var periodStart: (@EngineActor (QuotaPeriod) -> Int64)?

  let ports: EnginePorts
  let tuning: Tuning
  let now: @EngineActor () -> Instant

  let session: HelperSession
  let oracle: RouteOracle
  let registry: LinkRegistry
  let mode: ModeController
  private let snapshotBuilder: SnapshotBuilder
  var meters = Meters()
  var quotas = QuotaMeter()
  var persistent = PersistentState()
  var appState: AppState = .off
  /// Total down rate per tick, oldest first.
  private var history: [Double] = []
  private var listening = false
  var decisionLogPending = false
  /// The last calibration report of the app, shown as is.
  var calibration: CalibrationReport?
  /// The share of the link bytes of the last tick that went through Weft; nil while not capturing.
  private var throughWeft: Double?
  /// Flow state the engine owns: the policy, the decision log and the relays'
  /// one read buffer. The NAT table is created with the adapter and lives in the director.
  var policy: FlowPolicy
  var decisionLog: DecisionLog
  private let readBuffer: ReadBuffer
  /// The packet path; lazy because its closures reach back into the engine.
  lazy var director = TcpDirector(
    tcp: ports.tcp, tuning: tuning, buffer: readBuffer,
    decide: { [weak self] in self?.decide($0) ?? .reject(.noRoute, reason: .noRoute) },
    writeToTun: { [weak self] packet, length in self?.session.tun?.write(packet, length: length) },
    now: now,
    flowClosed: { [weak self] id, now in self?.policy.flowClosed(id, now: now) },
    linkLost: { [weak self] link, now in self?.policy.linkLost(link, now: now) },
    linkFailed: { [weak self] link, _ in self?.registry.dialFailed(link) },
    transfer: { [weak self] id, chunk in self?.transferLink(id, chunk) },
    moved: { [weak self] flow, link in self?.moved(flow, to: link) })
  /// Datagrams and echo requests of the loop; lazy like the director.
  lazy var udp = UdpMux(
    datagrams: ports.datagrams, tuning: tuning,
    table: { [weak self] in self?.oracle.table ?? RoutingTable([]) },
    nextID: { [weak self] in self?.director.nextFlowID() ?? 0 },
    decide: { [weak self] in self?.decide($0) ?? .reject(.noRoute, reason: .noRoute) },
    writeToTun: { [weak self] packet, length in self?.session.tun?.write(packet, length: length) },
    now: now,
    flowClosed: { [weak self] id, now in self?.policy.flowClosed(id, now: now) },
    swarm: { [weak self] in self?.persistent.settings.swarm ?? true },
    site: { [weak self] in self?.policy.site(for: $0) })
  private lazy var echo = IcmpEcho(
    datagrams: ports.datagrams, table: { [weak self] in self?.oracle.table ?? RoutingTable([]) },
    writeToTun: { [weak self] packet, length in self?.session.tun?.write(packet, length: length) }, now: now)
  private lazy var loop: PacketLoop = {
    let loop = PacketLoop(director: director, tuning: tuning, now: now)
    loop.onUdp = { [weak self] datagram, buffer in
      guard let self else { return }
      self.udp.datagram(datagram, in: buffer)
    }
    loop.onEcho = { [weak self] request, buffer in
      guard let self else { return }
      self.echo.request(request, in: buffer)
    }
    return loop
  }()

  public init(ports: EnginePorts, tuning: Tuning, now: @escaping @EngineActor () -> Instant) {
    self.ports = ports
    self.tuning = tuning
    self.now = now
    session = HelperSession(helper: ports.helper, tcp: ports.tcp)
    oracle = RouteOracle(routes: ports.routes)
    registry = LinkRegistry(tuning: tuning)
    mode = ModeController(tuning: tuning)
    snapshotBuilder = SnapshotBuilder(registry: registry, tuning: tuning)
    policy = FlowPolicy(tuning: tuning)
    decisionLog = DecisionLog(capacity: tuning.decisionLogCapacity)
    readBuffer = ReadBuffer(size: tuning.relayBufferMin)
  }

  /// Loads persistent state and subscribes to port events. Does not enable Weft.
  public func start() {
    persistent = ports.store.load()
    meters.sample(ports.links.counters(), at: now())
    oracle.refresh()
    refreshLinks()
    ports.helper.onEvent = { [weak self] in self?.helperEvent($0) }
    ports.routes.onChange = { [weak self] in self?.routesChanged() }
    ports.links.onChange = { [weak self] in self?.linksChanged() }
    ports.probe.onResult = { [weak self] link, outcome in self?.probeFinished(link, outcome) }
    ports.tcp.onEvent = { [weak self] in self?.tcpEvent($0) }
  }

  public func tick() {
    let now = self.now()
    session.beat()
    let counters = ports.links.counters()
    let received = meters.sample(counters, at: now)
    // Counted before the links are rebuilt, so a quota used up now demotes its link this tick.
    if quotas.count(counters, of: registry.facts, in: &persistent.profiles, periodStart: periodStart, at: now) {
      ports.store.save(persistent)
    }
    refreshLinks()
    director.tick(now: now)
    udp.tick(now: now)
    echo.tick(now: now)
    loop.tick(now: now)
    for name in received { registry.dataReceived(named: name, at: now) }
    for link in registry.takeDueProbes(at: now, activeProbe: persistent.settings.activeProbe) {
      ports.probe.probe(link)
    }
    // Once per tick the policy sees what actually moved, TCP relays and UDP flows alike;
    // the same bytes make the share through Weft.
    var managed = director.takeBytes()
    for (id, counts) in udp.takeBytes() { managed[id] = counts }
    let sample = meters.trafficSample(flows: managed, links: registry.links, now: now)
    policy.observe(sample, links: registry.links)
    evaluate(at: now)
    throughWeft = Meters.throughWeft(links: sample.links, managed: managed, capturing: !mode.capturing.isEmpty)
    history.append(registry.links.reduce(0) { $0 + $1.rate.down })
    if history.count > tuning.chartSeconds { history.removeFirst() }
    if listening { push() }
  }

  public func setListening(_ on: Bool) {
    listening = on
    if on { push() }
  }

  public var snapshot: StatusSnapshot { makeSnapshot() }

  // MARK: - State

  var isEnabled: Bool {
    switch appState {
    case .starting, .on: true
    default: false
    }
  }

  func enable() {
    guard !isEnabled else { return }
    appState = .starting
    session.open()
  }

  func disable() {
    guard isEnabled else {
      appState = .off
      return
    }
    for family in mode.capturing { captureStopped(family) }
    sessionEnded()
    session.close()
    mode.reset()
    oracle.adapterChanged(to: nil)
    appState = .off
  }

  func fail(_ problem: HelperProblem) {
    appState = .helper(problem)
    push()
  }

  static func problem(for refusal: HelperRefusal) -> HelperProblem {
    switch refusal {
    case .notInstalled: .notInstalled
    case .disabledInSettings: .disabledInSettings
    case .versionMismatch: .needsUpdate
    case .clientRejected: .needsApproval
    case .busy, .failed: .unavailable
    }
  }

  /// Every change of state is pushed at once.
  private func setAppState(_ new: AppState) {
    guard appState != new else { return }
    appState = new
    push()
  }

  // MARK: - Links, routes, modes

  private func refreshLinks() {
    let facts = ports.links.current()
    LinkProfile.rekey(&persistent.profiles, for: facts)  // Keys saved before the MAC was known
    registry.refresh(
      facts: facts, routes: oracle.table, profiles: persistent.profiles, rates: meters.rates,
      quotasCounted: periodStart != nil)
    // A link without a manual capacity starts from the estimate cached for its network.
    for link in registry.links where link.manualCapacity == nil {
      if let cached = registry.capacities[link.id], policy.capacity(of: link.id) == nil {
        policy.setCapacity(cached, for: link.id)
      }
    }
    director.linksChanged(registry.links)
    udp.linksChanged(registry.links)
  }

  private func routesChanged() {
    oracle.refresh()
    linksChanged()
    // Capture routes removed by someone else (a VPN client, `route flush`) are noticed
    // here, in the kernel's table rather than the helper's word: a confirmed family whose routes are gone
    // counts as not captured, and the next evaluation asks for them again, as after a mismatching reply.
    // After the evaluation on purpose: a mode change it made is not a lost confirmation.
    for family in mode.confirmedCapturing where !oracle.hasCaptureRoutes(family) { mode.lost(family) }
  }

  func linksChanged() {
    refreshLinks()
    evaluate(at: now())
  }

  private func probeFinished(_ link: LinkID, _ outcome: ProbeOutcome) {
    let now = self.now()
    registry.probeFinished(link, outcome, at: now)
    director.linksChanged(registry.links)  // rtt and health feed dial timeouts
    evaluate(at: now)
  }

  /// Runs the mode controller; it decides only while a session is open.
  func evaluate(at now: Instant) {
    guard session.isOpen else { return }
    var desired = desiredMode(links: registry.links, routes: oracle.table)
    // No IPv6 listener on the adapter: IPv6 cannot be relayed, so it is never captured.
    if !session.hasIPv6 { desired.v6 = .waiting(.noFamily) }
    let change = mode.update(desired: desired, now: now)
    if let capture = change.capture { ports.helper.setCapture(v4: capture.v4, v6: capture.v6) }
    for family in change.stopped { captureStopped(family) }
    setAppState(.on(v4: change.modes.v4, v6: change.modes.v6))
  }

  /// A family stopped capturing: its managed flows are closed so they do not bypass the tunnel.
  func captureStopped(_ family: AddressFamily) {
    director.captureStopped(family)
    udp.captureStopped(family)
  }

  /// The adapter is gone (disabled or lost): every flow loses its sockets, pass-through included.
  func sessionEnded() {
    director.sessionEnded()
    udp.sessionEnded()
    echo.sessionEnded()
  }

  func tcpEvent(_ event: TcpEvent) {
    director.handle(event)
  }

  func tunReadable() {
    guard let tun = session.tun, let nat = director.nat else { return }
    loop.readable(via: tun, nat: nat)
  }

  /// Every decision is logged, with what it was made from.
  private func decide(_ flow: FlowRequest) -> Decision {
    let decision = policy.decide(flow, in: world)
    decisionLog.append(
      DecisionRecord(at: now(), flow: flow, site: policy.site(for: flow.destination.address), decision: decision))
    return decision
  }

  func push() {
    var snapshot = makeSnapshot()
    if decisionLogPending {
      snapshot.decisionLog = decisionLog.records
      decisionLogPending = false
    }
    onSnapshot?(snapshot)
  }

  private func makeSnapshot() -> StatusSnapshot {
    snapshotBuilder.build(
      state: appState, modes: mode.applied, history: history, throughWeft: throughWeft,
      version: session.version, stored: persistent,
      counters: Meters.counters(loop: loop.counters, director: director.counters, udp: udp.counters),
      calibration: calibration, flows: policy.summary())
  }
}
