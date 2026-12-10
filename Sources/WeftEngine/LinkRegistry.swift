import WeftCore

/// Collects `LinkState` from interface facts, the routing table, the user's profiles and one
/// `HealthPolicy` per link. Rebuilt on every links / routes change and on every tick.
@EngineActor final class LinkRegistry {
  private let tuning: Tuning
  /// Links in the order of `LinksPort.current()`; `facts[i]` describes `links[i]`.
  private(set) var links: [LinkState] = []
  private(set) var facts: [LinkFacts] = []
  /// Manual or last estimated capacity per link, for `Diagnosis`.
  private(set) var capacities: [LinkID: Rate] = [:]
  /// Links whose quota is used up, for `Diagnosis`; empty while quotas are not counted.
  private(set) var quotaExhausted: Set<LinkID> = []
  private var policies: [LinkID: HealthPolicy] = [:]
  /// Links with a probe sent and no answer yet.
  private var probing: Set<LinkID> = []
  /// Links a managed dial failed through since their last probe finished.
  private var suspect = Set<LinkID>()
  /// When each link last received data, and when its last probe started: the limits of the suspect rule.
  private var lastData: [LinkID: Instant] = [:]
  private var lastProbe: [LinkID: Instant] = [:]

  init(tuning: Tuning) {
    self.tuning = tuning
  }

  /// Every addressed, up candidate interface is a link; one without a default route stays in
  /// the list as `.noRoute` and is given no flow (`LinkState.isUsable`). `quotasCounted` is false
  /// while the app supplies no period start: a stored quota then demotes nobody.
  func refresh(
    facts: [LinkFacts], routes: RoutingTable, profiles: [LinkProfile], rates: [String: Rate],
    quotasCounted: Bool = false
  ) {
    let allowed = Set(facts.filter { $0.profile(in: profiles)?.allowDuplicate == true }.map(\.id.name))
    let duplicates = findDuplicates(facts, allowed: allowed)
    var capacities: [LinkID: Rate] = [:]
    var exhausted: Set<LinkID> = []
    links = facts.map { fact in
      let defaults = routes.routes.filter { $0.isDefault && $0.interface == fact.id }
      let profile = fact.profile(in: profiles)
      if let capacity = profile?.manualCapacity ?? profile?.cachedCapacity { capacities[fact.id] = capacity }
      let duplicate = duplicates[fact.id.name].flatMap { name in facts.first { $0.id.name == name }?.id }
      var role = profile?.role ?? defaultRole(for: fact)
      if quotasCounted, let profile, let quota = profile.quota, profile.quotaUsed >= quota.bytes {
        exhausted.insert(fact.id)
        // Reserve until the period ends; the user's `off` and `reserve` stay as they are.
        if role == .active || role == .overflow { role = .reserve }
      }
      return LinkState(
        id: fact.id, kind: fact.kind, role: role,
        hasIPv4: defaults.contains { $0.destination.family == .v4 },
        hasIPv6: defaults.contains { $0.destination.family == .v6 }, isExpensive: fact.isExpensive,
        duplicateOf: duplicate, rate: rates[fact.id.name] ?? .zero, manualCapacity: profile?.manualCapacity)
    }
    self.facts = facts
    self.capacities = capacities
    quotaExhausted = exhausted
    let ids = Set(facts.map(\.id))
    policies = policies.filter { ids.contains($0.key) }
    for id in ids where policies[id] == nil { policies[id] = HealthPolicy(tuning: tuning) }
    // No default route -> `.noRoute`; when it returns the link is `.checking` and probed again.
    for link in links { policies[link.id]?.routeChanged(hasRoute: link.hasIPv4 || link.hasIPv6) }
    probing = probing.intersection(ids)
    suspect = suspect.intersection(ids)
    lastData = lastData.filter { ids.contains($0.key) }
    lastProbe = lastProbe.filter { ids.contains($0.key) }
    syncHealth()
  }

  func hardwarePort(named name: String) -> String? {
    facts.first { $0.id.name == name }?.hardwarePort
  }

  /// Data arriving over a link means it works, whatever a probe says.
  func dataReceived(named name: String, at now: Instant) {
    guard let id = links.first(where: { $0.id.name == name })?.id else { return }
    policies[id]?.dataReceived(at: now)
    lastData[id] = now
    syncHealth()
  }

  /// A managed dial through the link failed; the link is probed like one that may not work.
  func dialFailed(_ id: LinkID) {
    guard links.contains(where: { $0.id == id }) else { return }
    suspect.insert(id)
  }

  /// The links whose probe is due now; each gets at most one probe in flight. A `.working` link
  /// that a dial failed through is probed too, unless data arrived within `dataMeansHealthy` (traffic
  /// already proves it) or it is expensive and its last probe is younger than `expensiveProbeInterval`.
  func takeDueProbes(at now: Instant, activeProbe: Bool) -> [LinkID] {
    guard activeProbe else { return [] }
    return links.filter { link in
      guard !probing.contains(link.id) else { return false }
      guard
        policies[link.id]?.probeDue(now: now, isExpensive: link.isExpensive) == true
          || suspectDue(link, at: now)
      else { return false }
      probing.insert(link.id)
      lastProbe[link.id] = now
      policies[link.id]?.probeStarted(at: now)
      return true
    }.map(\.id)
  }

  private func suspectDue(_ link: LinkState, at now: Instant) -> Bool {
    guard suspect.contains(link.id), link.health == .working else { return false }
    if let last = lastData[link.id], now - last <= tuning.dataMeansHealthy { return false }
    if link.isExpensive, let last = lastProbe[link.id], now - last < tuning.expensiveProbeInterval { return false }
    return true
  }

  /// A finished probe clears the suspect mark; the outcome itself is the policy's business.
  func probeFinished(_ id: LinkID, _ outcome: ProbeOutcome, at now: Instant) {
    probing.remove(id)
    suspect.remove(id)
    policies[id]?.probeFinished(outcome, at: now)
    syncHealth()
  }

  private func syncHealth() {
    for i in links.indices {
      links[i].health = policies[links[i].id]?.health ?? .checking
      links[i].rtt = policies[links[i].id]?.rtt
    }
  }
}
