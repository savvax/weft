import WeftShared

/// Chooses the link of a managed flow. Every fact arrives as a `Candidate`; nothing is read,
/// nothing is random, ties keep the fill order - the same facts give the same link.
struct Scheduler: Sendable {
  /// One usable link of the flow's family as seen at the moment of a decision.
  struct Candidate: Sendable {
    var link: LinkID
    var role: LinkRole
    /// Manual capacity, else the estimate, else the unknown share.
    var capacity: Rate
    /// Measured rate of the last second plus anticipated load, over the capacity: the larger of the two
    /// directions; a direction without a capacity counts as 0.
    var load: Double
    /// Capacity confirmed by measurement; a manual capacity counts as confirmed.
    var verified: Bool
    /// Live managed flows of the flow's group already on the link.
    var groupFlows: Int
    /// Measured download rate per managed flow on the link in the last second; 0 = unknown.
    var perFlow: Double

    /// Sainte-Lague quota: the next flow goes to the largest quota.
    var quota: Double { capacity.down / (2 * Double(groupFlows) + 1) }
  }

  let tuning: Tuning

  /// Fill order: active links before overflow links, capacity descending; ties go to the
  /// interface of the ordinary default route of the family, then to the interface name.
  static func fillOrder(_ candidates: [Candidate], defaultInterface: InterfaceID?) -> [Candidate] {
    candidates.sorted { a, b in
      if a.role != b.role { return a.role == .active }
      if a.capacity.down != b.capacity.down { return a.capacity.down > b.capacity.down }
      let (aPrimary, bPrimary) = (a.link == defaultInterface, b.link == defaultInterface)
      return aPrimary != bPrimary ? aPrimary : a.link < b.link
    }
  }

  /// `order` is the fill order of the usable links of the family and never empty;
  /// `groupSize` counts the group's live managed flows before this one.
  func choose(groupSize: Int, affinity: LinkID?, downloader: Bool, order: [Candidate]) -> (
    link: LinkID, reason: Reason
  ) {
    precondition(!order.isEmpty, "step 5 leaves at least one usable link")
    func loaded(_ c: Candidate) -> Bool { c.load >= tuning.loadThreshold }
    let bound = order.first { $0.link == affinity }
    // Bulk by rule, or by group size once the affinity link is loaded. A link of unknown capacity
    // is never "loaded" (its measured rate is not compared with a guess), so a big group on it counts as bulk
    // at once: otherwise it would never be split, and so never measured.
    let bulk =
      downloader
      || (groupSize + 1 >= tuning.bulkGroupSize && bound.map { loaded($0) || !$0.verified } == true)
    if !bulk {
      if let bound { return (bound.link, .affinity) }
      if let c = order.first(where: { !loaded($0) }) { return (c.link, .fillInOrder) }
    }
    return proportional(downloader: downloader, order: order, loaded: loaded)
  }

  /// Overflow links join only when every active link is loaded; an unverified link without a flow of this
  /// group gets one to be measured - that is how some bulk flows explore an unknown link,
  /// one per group per unverified link; otherwise the largest Sainte-Lague
  /// quota wins.
  private func proportional(
    downloader: Bool, order: [Candidate], loaded: (Candidate) -> Bool
  ) -> (link: LinkID, reason: Reason) {
    let active = order.filter { $0.role == .active }
    let candidates = active.allSatisfy(loaded) ? order : active
    if let c = candidates.first(where: { $0.groupFlows == 0 && !$0.verified }) {
      return (c.link, downloader ? .ruleDownloader : .explore)
    }
    let reason: Reason = downloader ? .ruleDownloader : .proportional
    var best = candidates.first
    for c in candidates.dropFirst() where best.map({ c.quota > $0.quota }) == true { best = c }
    guard let chosen = best else { return (order[0].link, reason) }
    // The choice goes where the measured speed per connection is higher when its own is known
    // and below `equalizeShare` of the best. `max` keeps the first of equal speeds, so ties keep fill order.
    if let fastest = candidates.max(by: { $0.perFlow < $1.perFlow }), chosen.perFlow > 0,
      chosen.perFlow < tuning.equalizeShare * fastest.perFlow
    {
      return (fastest.link, downloader ? reason : .equalize)
    }
    return (chosen.link, reason)
  }
}
