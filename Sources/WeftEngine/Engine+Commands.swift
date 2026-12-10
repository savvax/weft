import WeftCore
import WeftShared

extension Engine {
  /// `installHelper`, `uninstallHelper` and `calibrate` are the app module's business and are ignored here.
  public func handle(_ command: UserCommand) {
    switch command {
    case .setEnabled(let on):
      if on { enable() } else { disable() }
      push()
      return
    case .setRole(let name, let role): updateProfile(named: name) { $0.role = role }
    case .setManualCapacity(let name, let rate): updateProfile(named: name) { $0.manualCapacity = rate }
    case .setQuota(let name, let quota): updateProfile(named: name) { $0.quota = quota }
    case .allowDuplicate(let name, let allow): updateProfile(named: name) { $0.allowDuplicate = allow }
    case .addRule(let rule):
      if let i = persistent.rules.firstIndex(where: { $0.id == rule.id }) {
        persistent.rules[i] = rule
      } else {
        persistent.rules.append(rule)
      }
    case .removeRule(let id): persistent.rules.removeAll { $0.id == id }
    case .updateSettings(let settings): persistent.settings = settings
    case .completeOnboarding: persistent.onboardingDone = true
    case .fetchDecisionLog:
      decisionLogPending = true
      push()
      return
    case .calibrate, .installHelper, .uninstallHelper:
      return
    }
    ports.store.save(persistent)
    linksChanged()
    push()
  }

  /// A calibration run of the app (networkQuality) progressed or ended. The snapshot shows it;
  /// a finished report seeds each measured link's capacity estimate and its profile's cached
  /// capacity, so the next start begins from it.
  public func calibrated(_ report: CalibrationReport) {
    calibration = report
    if report.phase == .finished {
      // Sorted: the same work whatever the dictionary order. Only current links are measured links.
      for (name, rate) in report.alone.sorted(by: { $0.key < $1.key }) {
        guard let link = registry.links.first(where: { $0.id.name == name })?.id else { continue }
        policy.setCapacity(rate, for: link)
        updateProfile(named: name) { $0.cachedCapacity = rate }
      }
      ports.store.save(persistent)
      linksChanged()
    }
    push()
  }

  /// The profile of the link with that interface name, found for its current facts, so a link
  /// whose gateway MAC is not known yet edits the profile of its network instead of adding one.
  private func updateProfile(named name: String, _ change: (inout LinkProfile) -> Void) {
    guard let fact = registry.facts.first(where: { $0.id.name == name }) else { return }
    if let i = fact.profileIndex(in: persistent.profiles) {
      change(&persistent.profiles[i])
    } else {
      var profile = LinkProfile(key: fact.profileKey)
      change(&profile)
      persistent.profiles.append(profile)
    }
  }
}
