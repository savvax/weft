import WeftShared

/// UDP swarm mode of one session: at least `swarmDestinations` distinct destinations within
/// `swarmWindow` makes the session a swarm, and it stays one.
public struct SwarmDetector: Sendable {
  private let window: Duration
  private let limit: Int
  /// Distinct destinations with the time each was first seen, oldest first: the engine clock never goes
  /// back, so the front is always the oldest and nothing after `limit` is ever kept.
  private var seen: [(destination: Endpoint, at: Instant)] = []
  private var swarm = false

  public init(tuning: Tuning) {
    window = tuning.swarmWindow
    limit = tuning.swarmDestinations
  }

  /// Records a destination contacted by the session; returns true once the session is a swarm.
  public mutating func record(_ destination: Endpoint, now: Instant) -> Bool {
    if swarm { return true }
    while let first = seen.first, now - first.at > window { seen.removeFirst() }
    if !seen.contains(where: { $0.destination == destination }) {
      seen.append((destination, now))
      if seen.count >= limit { swarm = true }
    }
    return swarm
  }
}
