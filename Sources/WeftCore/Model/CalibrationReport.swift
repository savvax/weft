/// Result of "Calibrate": each link measured alone, then all together, with `networkQuality`.
/// Shows whether link speeds add up; the per-link values seed capacity estimates.
public struct CalibrationReport: Sendable, Hashable, Codable {
  public enum Phase: Sendable, Hashable, Codable {
    case running
    case finished
    case failed
  }

  public var phase: Phase
  /// Interface name -> measured rate when the link ran alone.
  public var alone: [String: Rate]
  /// Sum of all links measured at the same time; nil until that step ran.
  public var together: Rate?

  public init(phase: Phase, alone: [String: Rate] = [:], together: Rate? = nil) {
    self.phase = phase
    self.alone = alone
    self.together = together
  }
}
