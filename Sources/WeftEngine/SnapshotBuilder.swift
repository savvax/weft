import WeftCore

/// Assembles the `StatusSnapshot` from the engine's parts: one row per link, the reasons of
/// `Diagnosis` (with `.checking` until WeftCore has them), the totals and the stored settings.
@EngineActor struct SnapshotBuilder {
  private let registry: LinkRegistry
  private let tuning: Tuning

  init(registry: LinkRegistry, tuning: Tuning) {
    self.registry = registry
    self.tuning = tuning
  }

  func build(
    state: AppState, modes: FamilyModes, history: [Double], throughWeft: Double?, version: HelperVersion?,
    stored: PersistentState, counters: EngineCounters, calibration: CalibrationReport?, flows: FlowSummary
  ) -> StatusSnapshot {
    let reasons = Diagnosis.linkReasons(
      links: registry.links, capacities: registry.capacities, modes: modes, quotaExhausted: registry.quotaExhausted,
      tuning: tuning)
    // Every gain blocker that holds now, most important first.
    let blockers = Diagnosis.gainBlockers(
      links: registry.links, capacities: registry.capacities, modes: modes, flows: flows, tuning: tuning)
    let down = registry.links.reduce(0) { $0 + $1.rate.down }
    let up = registry.links.reduce(0) { $0 + $1.rate.up }
    let rows = zip(registry.links, registry.facts).map { link, facts in
      let profile = facts.profile(in: stored.profiles)
      return LinkStatus(
        name: link.id.name, hardwarePort: facts.hardwarePort, kind: link.kind, role: link.role,
        health: link.health, rate: link.rate, share: down > 0 ? link.rate.down / down : 0,
        reason: shown(reasons[link.id] ?? .checking), userRole: profile?.role,
        manualCapacity: profile?.manualCapacity, quota: profile?.quota, allowDuplicate: profile?.allowDuplicate ?? false
      )
    }
    return StatusSnapshot(
      state: state, links: rows, total: Rate(down: down, up: up), history: history, throughWeft: throughWeft,
      helperVersion: version, counters: counters, gainBlockers: blockers, settings: stored.settings,
      rules: stored.rules, onboardingDone: stored.onboardingDone, calibration: calibration)
  }

  /// The UI prints `sameRouter(as:)` as is, so it carries the hardware port rather than the interface name.
  private func shown(_ reason: LinkReason) -> LinkReason {
    switch reason {
    case .sameRouter(let name): .sameRouter(as: registry.hardwarePort(named: name) ?? name)
    default: reason
    }
  }
}
