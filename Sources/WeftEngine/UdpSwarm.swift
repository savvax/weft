import WeftCore
import WeftShared

/// State of one session. Until the session is a swarm every destination stays on the session's
/// interface; from then on each destination not seen before gets its own decision and is pinned
/// to the link the policy chose, and a peer that writes first is pinned to the interface its datagram
/// arrived on. Outside swarm mode only a destination whose address has a known site is decided on its own
/// The map keeps at most `maxUdpSessions` destinations; beyond it nothing is pinned.
struct UdpSwarm {
  private var detector: SwarmDetector
  private let limit: Int
  private(set) var isSwarm = false
  /// Destination -> interface it leaves through; also what tells a new destination from a seen one.
  private(set) var destinations: [Endpoint: InterfaceID] = [:]
  /// The destinations that got their own decision and the flow id each was given. The policy hears of them
  /// when the session ends, and their bytes are counted under their own id, not the session's.
  private(set) var decided: [Endpoint: FlowID] = [:]

  /// Destinations of one session that get their own decision.
  static let maxDecided = 256

  init(tuning: Tuning) {
    detector = SwarmDetector(tuning: tuning)
    limit = tuning.maxUdpSessions
  }

  /// The interface for the session's (source, own interface) next datagram to `destination`, whose natural
  /// route is `natural`. `swarmMode` is the user's setting: with it the session's destinations count towards
  /// swarm detection and each new destination is decided; without it only a destination whose address has
  /// a known site (`site`) is, so that it follows its site's link instead of the session's.
  @EngineActor mutating func outgoing(
    to destination: Endpoint, natural: Route, source: Endpoint, interface: InterfaceID, at now: Instant,
    swarmMode: Bool, site: String?, nextID: @escaping @EngineActor () -> FlowID,
    decide: @escaping @EngineActor (FlowRequest) -> Decision
  ) -> InterfaceID {
    // The destination that makes the session a swarm is still an ordinary one: only later ones are decided.
    let swarm = isSwarm
    if swarmMode, !isSwarm { isSwarm = detector.record(destination, now: now) }
    // A destination behind a more specific route follows the route, whatever the map says.
    guard natural.isDefault else { return natural.interface }
    if let pinned = destinations[destination] { return pinned }
    // Destinations before the swarm, and every destination once the map is full, stay on the session's link.
    guard destinations.count < limit else { return interface }
    destinations[destination] = interface
    // Each decided destination is a live UDP flow of the policy: without a cap one torrent client would use
    // up `maxUdpSessions` and other apps' new sessions would be refused.
    // ponytail: fixed cap per session; later destinations stay on the session's link.
    guard swarm || site != nil, decided.count < Self.maxDecided else { return interface }
    let request = FlowRequest(id: nextID(), transport: .udp, source: source, destination: destination, site: site)
    decided[destination] = request.id
    var pinned = interface
    if case .managed(let link, _, _) = decide(request) { pinned = link }
    destinations[destination] = pinned
    return pinned
  }

  /// The flow a destination got with its own decision; nil for one carried by the session's flow.
  func flow(for destination: Endpoint) -> FlowID? { decided[destination] }

  /// A datagram from an endpoint the session never sent to arrived on `interface`: it is pinned there.
  mutating func arrived(from endpoint: Endpoint, on interface: InterfaceID) {
    guard isSwarm, destinations[endpoint] == nil, destinations.count < limit else { return }
    destinations[endpoint] = interface
  }

  /// A link that went away takes its pins with it; those destinations are decided again.
  mutating func linksChanged(_ current: Set<LinkID>) {
    destinations = destinations.filter { current.contains($0.value) }
  }

  /// The session ends: the policy forgets every destination that got its own decision, in id order.
  @EngineActor func close(now: Instant, flowClosed: @escaping @EngineActor (FlowID, Instant) -> Void) {
    for id in decided.values.sorted() { flowClosed(id, now) }
  }
}
