/// Affinities and group accounting: per destination key the link its ordinary flows
/// follow, its live managed flows per link, and when the affinity of a childless group is forgotten.
struct AffinityTable: Sendable {
  struct Group: Sendable {
    var link: LinkID?
    var flows: [LinkID: Int] = [:]
    /// Set when the last flow left: the instant the affinity is forgotten. Nil while flows are live.
    var expiresAt: Instant?

    var count: Int { flows.values.reduce(0, +) }

    func expired(now: Instant) -> Bool { expiresAt.map { now >= $0 } ?? false }
  }

  private let linger: Duration
  private var groups: [DestinationKey: Group] = [:]

  init(linger: Duration) { self.linger = linger }

  func group(_ key: DestinationKey) -> Group { groups[key] ?? Group(link: nil) }

  /// Live managed flows of the key, on every link.
  func count(of key: DestinationKey) -> Int { groups[key]?.count ?? 0 }

  /// The affinity link of the key; nil when there is none or it has been forgotten.
  func link(of key: DestinationKey, now: Instant) -> LinkID? {
    guard let group = groups[key], !group.expired(now: now) else { return nil }
    return group.link
  }

  /// A managed flow of the key was put on `link`; an ordinary flow (`affinity`) also binds the key to it.
  mutating func assign(_ key: DestinationKey, to link: LinkID, affinity: Bool, now: Instant) {
    var group = groups[key] ?? Group(link: nil)
    if group.expired(now: now) { group.link = nil }
    group.flows[link, default: 0] += 1
    group.expiresAt = nil
    if affinity { group.link = link }
    groups[key] = group
  }

  /// A managed flow of the key left `link`; a group left without flows keeps its affinity for `linger`.
  mutating func release(_ key: DestinationKey, from link: LinkID, now: Instant) {
    guard var group = groups[key] else { return }
    group.flows[link, default: 0] -= 1
    if group.flows[link] == 0 { group.flows[link] = nil }
    if group.count == 0 { group.expiresAt = now + linger }
    groups[key] = group
  }

  /// The link went away: its flows are gone and no key follows it any more.
  mutating func forget(_ link: LinkID, now: Instant) {
    groups = groups.mapValues { group in
      var group = group
      group.flows[link] = nil
      if group.link == link { group.link = nil }
      if group.link == nil && group.count == 0 { group.expiresAt = now }
      return group
    }
  }

  mutating func purge(now: Instant) { groups = groups.filter { !$0.value.expired(now: now) } }
}
