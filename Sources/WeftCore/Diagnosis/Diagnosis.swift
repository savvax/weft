/// Explanations for the user.
public enum Diagnosis {
  /// A link below this share of its capacity counts as idle; 100 kbit/s when it is unknown.
  private static let idleShare = 0.01
  private static let idleFloor = 100_000.0

  /// One reason per link. `capacities` are the current estimates or manual values.
  public static func linkReasons(
    links: [LinkState], capacities: [LinkID: Rate], modes: FamilyModes, quotaExhausted: Set<LinkID>,
    tuning: Tuning
  ) -> [LinkID: LinkReason] {
    var reasons: [LinkID: LinkReason] = [:]
    for link in links {
      let others = links.filter { $0.id != link.id && $0.isUsable }
      reasons[link.id] = reason(
        link, others: others, capacities: capacities, modes: modes, quota: quotaExhausted, tuning: tuning)
    }
    return reasons
  }

  /// The idle-reason rules in order; the first that applies wins.
  private static func reason(
    _ link: LinkState, others: [LinkState], capacities: [LinkID: Rate], modes: FamilyModes,
    quota: Set<LinkID>, tuning: Tuning
  ) -> LinkReason {
    if quota.contains(link.id) { return .quotaExhausted }
    switch link.role {
    case .off: return .off
    case .reserve: return .reserve
    case .active, .overflow: break
    }
    if let duplicate = link.duplicateOf { return .sameRouter(as: duplicate.name) }
    switch link.health {
    case .checking: return .checking
    case .noInternet: return .noInternet
    case .captivePortal: return .captivePortal
    case .noRoute: return .noRoute
    case .working: break
    }
    switch modes[link.hasIPv4 ? .v4 : .v6] {
    case .passThrough: return .pausedVPN
    case .waiting: return .notAggregating
    case .capturing: break
    }
    let capacity = capacities[link.id] ?? link.manualCapacity
    if isBusy(link, capacity: capacity) { return .working }
    if let capacity,
      others.contains(where: { isFasterAndIdle($0, than: capacity, capacities: capacities, tuning: tuning) })
    {
      return .idleFastNotSaturated
    }
    return .working
  }

  private static func isBusy(_ link: LinkState, capacity: Rate?) -> Bool {
    let traffic = link.rate.down + link.rate.up
    guard let capacity else { return traffic >= idleFloor }
    return traffic >= idleShare * (capacity.down + capacity.up)
  }

  /// The scheduler sends flows to a slower link only once the faster ones are loaded: an idle
  /// link behind a faster one that still has room is waiting for exactly that. Capacities are compared by
  /// download, like the scheduler's fill order and load.
  private static func isFasterAndIdle(
    _ other: LinkState, than capacity: Rate, capacities: [LinkID: Rate], tuning: Tuning
  ) -> Bool {
    guard let otherCapacity = capacities[other.id] ?? other.manualCapacity,
      otherCapacity.down > capacity.down
    else { return false }
    return other.rate.down / otherCapacity.down < tuning.loadThreshold
  }

  /// Most important first; every reason that holds is listed. Only usable links can aggregate,
  /// so they are the ones compared.
  public static func gainBlockers(
    links: [LinkState], capacities: [LinkID: Rate], modes: FamilyModes, flows: FlowSummary, tuning: Tuning
  ) -> [GainBlocker] {
    let usable = links.filter(\.isUsable)
    // The user's value wins, as in the scheduler's fill order (FlowPolicy).
    func capacity(_ link: LinkState) -> Rate? { link.manualCapacity ?? capacities[link.id] }
    let carriers = usable.filter { carries($0, capacity: capacity($0)) }
    let known = usable.compactMap(capacity).map(\.down).sorted(by: >)
    var blockers: [GainBlocker] = []
    if links.contains(where: { $0.duplicateOf != nil }) { blockers.append(.sameRouter) }
    if [modes.v4, modes.v6].contains(where: isPassThrough) { blockers.append(.vpn) }
    if flows.activeFlows == 1 { blockers.append(.singleConnection) }
    // With a single usable link nothing is held back: there is no other link to gain from. The flows'
    // link is not in the summary, so "the busy one" is the at most one usable link that carries traffic;
    // a few small flows to one site need not reach that bar either.
    if flows.activeFlows >= 2, flows.largestKeyShare == 1, usable.count >= 2, carriers.count <= 1 {
      blockers.append(.affinityHoldsAll)
    }
    if flows.ipv6Flows > 0, usable.contains(where: { !$0.hasIPv6 }) { blockers.append(.missingIPv6) }
    if known.count >= 2, known[1] < tuning.tooSlowShare * known[0] { blockers.append(.secondLinkTooSlow) }
    return blockers
  }

  private static func isPassThrough(_ mode: FamilyMode) -> Bool {
    if case .passThrough = mode { return true }
    return false
  }

  /// Carries traffic: more than `idleShare` of the download capacity; 100 kbit/s when it is unknown.
  private static func carries(_ link: LinkState, capacity: Rate?) -> Bool {
    guard let capacity else { return link.rate.down >= idleFloor }
    return link.rate.down > idleShare * capacity.down
  }
}
