import WeftShared

/// Decides the route of each new flow and keeps what that needs: affinities, group accounting, capacity
/// estimates, learned site names. Deterministic: the same calls
/// with the same arguments give the same decisions - never iterate a `Dictionary` or
/// `Set` where order can change a result; sort first.
///
/// `decide` order, first match wins:
/// 1. Family not `.capturing` in `world.modes` -> `.passThrough(natural route interface, .notCapturing)`.
/// 2. No natural route -> `.reject(.noRoute, .noRoute)`.
///    Natural route not `/0` -> `.passThrough(its interface, .naturalRouteNotDefault)`.
///    `/0` on an interface that is not one of `world.links` -> `.passThrough(it, .naturalRouteNotManaged)`.
/// 3. Live flows of this transport (decided, not yet closed) >= `maxTcpFlows` / `maxUdpSessions` ->
///    `.reject(.flowLimit, .flowLimit)`. A repeated `decide` for a live id (new UDP destination) does not count twice.
/// 4. First matching rule (`world.rules`, site = request site or learned site):
///    `.primary` -> `.passThrough(default route interface, .rulePrimary)`;
///    `.only(name)` -> `.managed(that link, retry: nil, .rulePinned)` when usable and has the family, else
///    `.reject(.strictRuleUnavailable, ...)` if strict, else continue as if no rule;
///    `.downloader` -> bulk class (reason `.ruleDownloader`); `.distribute` -> continue.
/// 5. No usable link (`LinkState.isUsable`) with the family -> `.passThrough(natural, .noLinkForFamily)`.
/// 6. Scheduler: ordinary flows follow the destination key's affinity (`.affinity`) or fill in
///    order (`.fillInOrder`); bulk flows and saturated links use smooth weighted round-robin by capacity
///    counting the group's already assigned flows (`.proportional`), or the link with the highest measured
///    speed per connection (`.equalize`); unknown capacity gets `.explore` share.
///    `retry` is the next usable link of the family in fill order, nil if there is none.
///    Fill order: active links by capacity, descending (manual capacity, else estimate, else unknown = 10% of
///    the fastest); overflow links last; ties -> the link of the ordinary default route first, then by name.
///
/// Destination key: registrable domain of the known site, else the /24 (IPv4) or /48 (IPv6) prefix.
public struct FlowPolicy: Sendable {
  private let scheduler: Scheduler
  /// Read by `FlowPolicy+Sites.swift` too, hence not `private`.
  let tuning: Tuning
  private var estimator: CapacityEstimator
  /// Read and moved by `FlowPolicy+Sites.swift` too, hence not `private`.
  var affinities: AffinityTable
  var flows: [FlowID: LiveFlow] = [:]
  var sites: [IPAddress: String] = [:]
  /// Insertion order of `sites`, oldest first: the oldest address leaves when `Tuning.siteLimit` is reached,
  /// so eviction never depends on dictionary order.
  var siteOrder: [IPAddress] = []
  private var anticipation: AnticipatedLoad
  private var transportCounts: [Transport: Int] = [:]
  /// Live managed flows per link.
  private var linkCounts: [LinkID: Int] = [:]
  /// Measured download rate per managed flow on each link in the last sample; 0 when unknown.
  private var ratePerFlow: [LinkID: Double] = [:]
  /// The highest interface rate each link has shown since it appeared: a floor for a capacity not yet
  /// measured. Seen on a real Mac: a link carrying 800 Mbit/s with no estimate ranked below a 48 Mbit/s link
  /// with one (the unknown share is 10 % of the fastest known).
  private var observedPeak: [LinkID: Rate] = [:]
  /// The flows live at the last `observe` that moved bytes, counted there.
  private var lastSummary = FlowSummary(activeFlows: 0, activeKeys: 0, largestKeyShare: 0, ipv6Flows: 0)

  public init(tuning: Tuning) {
    self.tuning = tuning
    scheduler = Scheduler(tuning: tuning)
    estimator = CapacityEstimator(tuning: tuning)
    affinities = AffinityTable(linger: tuning.affinityLinger)
    anticipation = AnticipatedLoad(anticipation: tuning.anticipation)
  }

  public mutating func decide(_ flow: FlowRequest, in world: World) -> Decision {
    anticipation.expire(now: world.now)
    guard let natural = world.routes.naturalRoute(to: flow.destination.address) else {
      return .reject(.noRoute, reason: .noRoute)
    }
    let family = flow.family
    let site = flow.site ?? self.site(for: flow.destination.address)
    let key = DestinationKey(site: site, address: flow.destination.address)
    guard case .capturing = world.modes[family] else {
      return passThrough(flow, key: key, interface: natural.interface, reason: .notCapturing)
    }
    guard natural.isDefault else {
      return passThrough(flow, key: key, interface: natural.interface, reason: .naturalRouteNotDefault)
    }
    guard world.links.contains(where: { $0.id == natural.interface }) else {
      return passThrough(flow, key: key, interface: natural.interface, reason: .naturalRouteNotManaged)
    }
    let limit = flow.transport == .tcp ? tuning.maxTcpFlows : tuning.maxUdpSessions
    if flows[flow.id] == nil, transportCounts[flow.transport, default: 0] >= limit {
      return .reject(.flowLimit, reason: .flowLimit)
    }

    let rule = world.rules.match(destination: flow.destination, site: site)
    switch rule?.action {
    case .primary:
      let primary = world.routes.defaultRoute(family)?.interface ?? natural.interface
      return passThrough(flow, key: key, interface: primary, reason: .rulePrimary)
    case .only(let name):
      if let link = world.links.first(where: { $0.id.name == name }), link.isUsable, link.has(family) {
        register(flow, key: key, link: link.id, affinity: false, in: world)
        return .managed(link: link.id, retry: nil, reason: .rulePinned)
      }
      if rule?.strict == true { return .reject(.strictRuleUnavailable, reason: .strictRuleUnavailable) }
    case .downloader, .distribute, .none:
      break
    }

    let usable = world.links.filter { $0.isUsable && $0.has(family) }
    if usable.isEmpty {
      return passThrough(flow, key: key, interface: natural.interface, reason: .noLinkForFamily)
    }
    let order = Scheduler.fillOrder(
      candidates(usable, of: key, world: world), defaultInterface: world.routes.defaultRoute(family)?.interface)
    let choice = scheduler.choose(
      groupSize: affinities.group(key).count, affinity: affinities.link(of: key, now: world.now),
      downloader: rule?.action == .downloader, order: order)
    // Only ordinary flows bind their key to a link; bulk flows have no affinity.
    let affinity = choice.reason == .affinity || choice.reason == .fillInOrder
    register(flow, key: key, link: choice.link, affinity: affinity, in: world)
    return .managed(link: choice.link, retry: order.first { $0.link != choice.link }?.link, reason: choice.reason)
  }

  /// The flow ended. Its affinity lingers `affinityLinger` after the last flow of the key ends.
  public mutating func flowClosed(_ id: FlowID, now: Instant) {
    if let flow = withdraw(id, now: now) { transportCounts[flow.transport, default: 0] -= 1 }
  }

  /// Once per tick: replaces anticipated load with measured load and updates capacity estimates
  /// (up at once when exceeded; down when a group stays below the estimate longer than
  /// `capacityDecreaseAfter` and new flows do not raise it). Links with `manualCapacity` are not estimated.
  public mutating func observe(_ sample: TrafficSample, links: [LinkState]) {
    anticipation.expire(now: sample.now)
    anticipation.measured(sample.flows)
    lastSummary = summarize(sample)
    guard sample.interval > .zero else { return }
    var active: [LinkID: (down: Int, up: Int)] = [:]
    // Bulk load is a group (rate of the group): demand-limited flows of many keys
    // say nothing about the link, so they must not lower its estimate (invariant 5).
    for (id, bytes) in sample.flows {
      guard let flow = flows[id], let link = flow.link, affinities.count(of: flow.key) >= tuning.bulkGroupSize
      else { continue }
      if bytes.rx > 0 { active[link, default: (0, 0)].down += 1 }
      if bytes.tx > 0 { active[link, default: (0, 0)].up += 1 }
    }
    for link in links {
      guard let bytes = sample.links[link.id] else { continue }
      let measured = Rate(
        down: Double(bytes.rx) * 8 / sample.interval.seconds,
        up: Double(bytes.tx) * 8 / sample.interval.seconds)
      let peak = observedPeak[link.id] ?? .zero
      observedPeak[link.id] = Rate(down: max(peak.down, measured.down), up: max(peak.up, measured.up))
      let count = linkCounts[link.id] ?? 0
      ratePerFlow[link.id] = count > 0 ? measured.down / Double(count) : 0
      let flows = active[link.id] ?? (0, 0)
      estimator.observe(
        link: link, measured: measured, activeDown: flows.down, activeUp: flows.up, interval: sample.interval)
    }
    affinities.purge(now: sample.now)
  }

  /// The link went away: forget its flows, move its site affinities and drop what was learned of
  /// its capacity - it belonged to that network, so the next one starts from the per-network cache or unknown.
  public mutating func linkLost(_ link: LinkID, now: Instant) {
    // Sorted ids: the same floating-point subtractions in the same order whatever the dictionary order.
    for id in flows.filter({ $0.value.link == link }).map(\.key).sorted() {
      if let flow = withdraw(id, now: now) { transportCounts[flow.transport, default: 0] -= 1 }
    }
    anticipation.linkLost(link)
    affinities.forget(link, now: now)
    estimator.forget(link)
    observedPeak[link] = nil
  }

  /// Initial capacity from calibration or the per-network cache.
  public mutating func setCapacity(_ capacity: Rate, for link: LinkID) {
    estimator.set(capacity, for: link)
  }

  /// Current estimate, nil when unknown. Manual capacity is not reflected here; it lives in `LinkState`.
  public func capacity(of link: LinkID) -> Rate? {
    estimator.capacity(of: link)
  }

  /// Live flows (managed and pass-through, both transports) as of the last `observe`: active =
  /// moved bytes in that sample; keys are the flows' destination keys; IPv6 by destination family.
  public func summary() -> FlowSummary {
    lastSummary
  }

  /// Counts only, so the sample's dictionary order changes nothing.
  private func summarize(_ sample: TrafficSample) -> FlowSummary {
    var perKey: [DestinationKey: Int] = [:]
    var active = 0
    var ipv6 = 0
    for (id, bytes) in sample.flows {
      guard let flow = flows[id], bytes.rx > 0 || bytes.tx > 0 else { continue }
      active += 1
      perKey[flow.key, default: 0] += 1
      if flow.family == .v6 { ipv6 += 1 }
    }
    let largest = Double(perKey.values.max() ?? 0)
    return FlowSummary(
      activeFlows: active, activeKeys: perKey.count,
      largestKeyShare: active > 0 ? largest / Double(active) : 0, ipv6Flows: ipv6)
  }

  /// A pass-through flow is still live: it counts towards the flow limit until it closes.
  private mutating func passThrough(
    _ flow: FlowRequest, key: DestinationKey, interface: InterfaceID, reason: Reason
  ) -> Decision {
    if flows[flow.id] == nil {
      flows[flow.id] = LiveFlow(
        transport: flow.transport, key: key, destination: flow.destination, link: nil, affinity: false)
      transportCounts[flow.transport, default: 0] += 1
    }
    return .passThrough(interface: interface, reason: reason)
  }

  /// A repeated `decide` of a live id moves its accounting to the new link; the flow count stays the same.
  private mutating func register(
    _ flow: FlowRequest, key: DestinationKey, link: LinkID, affinity: Bool, in world: World
  ) {
    place(
      flow.id,
      LiveFlow(
        transport: flow.transport, key: key, destination: flow.destination, link: link, affinity: affinity),
      now: world.now)
  }

  /// Puts a managed flow on its link: one already live leaves its old link first (a repeated `decide`, or
  /// the silent transfer of `moved`), so the transport count only grows for a new flow.
  mutating func place(_ id: FlowID, _ flow: LiveFlow, now: Instant) {
    guard let link = flow.link else { return }
    if flows[id] != nil { withdraw(id, now: now) } else { transportCounts[flow.transport, default: 0] += 1 }
    flows[id] = flow
    linkCounts[link, default: 0] += 1
    affinities.assign(flow.key, to: link, affinity: flow.affinity, now: now)
    anticipation.add(id, link: link, rate: ratePerFlow[link] ?? 0, now: now)
  }

  /// Takes a live flow out of the accounting; returns it, nil when it was not live.
  @discardableResult
  private mutating func withdraw(_ id: FlowID, now: Instant) -> LiveFlow? {
    guard let flow = flows.removeValue(forKey: id) else { return nil }
    if let link = flow.link {
      linkCounts[link, default: 0] -= 1
      affinities.release(flow.key, from: link, now: now)
    }
    anticipation.closed(id)
    return flow
  }

  /// The scheduler's view of the usable links of one family.
  private func candidates(_ links: [LinkState], of key: DestinationKey, world: World) -> [Scheduler.Candidate] {
    func known(_ link: LinkState) -> Rate? { link.manualCapacity ?? estimator.capacity(of: link.id) }
    // Unknown capacity: a conservative share of the fastest known link.
    let fastest = links.compactMap(known).max { $0.down < $1.down } ?? tuning.minimumCapacity
    let unknown = Rate(
      down: fastest.down * tuning.unknownCapacityShare, up: fastest.up * tuning.unknownCapacityShare)
    let pending = anticipation.pending(now: world.now)
    let group = affinities.group(key).flows
    return links.map { link in
      let peak = observedPeak[link.id] ?? .zero
      let capacity = known(link) ?? Rate(down: max(unknown.down, peak.down), up: max(unknown.up, peak.up))
      // Load per direction, the larger one counts; a direction without a capacity is ignored. Anticipated
      // load is download only, like the per-flow rate it is made of. Without a known capacity the measured
      // interface rate is left out: against the unknown share any real traffic (Weft's or not) reads as a
      // many-fold load, which on a real Mac sent every flow to the slow link; only what Weft placed counts.
      func load(_ rate: Double, _ capacity: Double) -> Double { capacity > 0 ? rate / capacity : 0 }
      let measured = known(link) == nil ? Rate.zero : link.rate
      let load = max(
        load(measured.down + (pending[link.id] ?? 0), capacity.down), load(measured.up, capacity.up))
      return Scheduler.Candidate(
        link: link.id, role: link.role, capacity: capacity, load: load,
        verified: link.manualCapacity != nil || estimator.isVerified(link.id),
        groupFlows: group[link.id] ?? 0, perFlow: ratePerFlow[link.id] ?? 0)
    }
  }
}
