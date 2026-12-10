import WeftShared

/// Applies the enter/leave delays to `desiredMode` per family.
///
/// - Any desired mode other than `.capturing` applies at once (routes removed within a second of the event,
///   because the engine calls `update` on every route or link event).
/// - `.capturing` applies only when no `.passThrough` was desired during the last
///   `tuning.passThroughExitStable` (5 s): leaving pass-through needs five stable seconds. A flap restarts
///   the wait. Without pass-through in that window (e.g. from `.waiting(.oneLink)`) capture starts at once.
/// - While capture is withheld, `current` keeps the last non-capturing desired mode.
public struct ModeMachine: Sendable {
  public private(set) var current: FamilyModes

  private let tuning: Tuning
  /// Per family, the last instant at which pass-through was desired; nil when it never was.
  private var lastPassThrough: [AddressFamily: Instant]

  public init(tuning: Tuning) {
    self.tuning = tuning
    current = FamilyModes(v4: .waiting(.oneLink), v6: .waiting(.oneLink))
    lastPassThrough = [:]
  }

  /// Call on every route / link event and on every tick. Returns the new `current`.
  public mutating func update(desired: FamilyModes, now: Instant) -> FamilyModes {
    for family in AddressFamily.allCases {
      switch desired[family] {
      case .passThrough:
        lastPassThrough[family] = now
        current[family] = desired[family]
      case .waiting:
        current[family] = desired[family]
      case .capturing:
        if let last = lastPassThrough[family], now - last < tuning.passThroughExitStable { continue }
        current[family] = desired[family]
      }
    }
    return current
  }
}
