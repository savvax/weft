/// What the engine knows about live flows at the moment (all managed and pass-through, both transports).
public struct FlowSummary: Sendable, Hashable {
  /// Flows that moved bytes in the last second.
  public var activeFlows: Int
  /// Distinct destination keys among them.
  public var activeKeys: Int
  /// Fraction of active flows belonging to the busiest key.
  public var largestKeyShare: Double
  /// Active flows with IPv6 destinations.
  public var ipv6Flows: Int

  public init(activeFlows: Int, activeKeys: Int, largestKeyShare: Double, ipv6Flows: Int) {
    self.activeFlows = activeFlows
    self.activeKeys = activeKeys
    self.largestKeyShare = largestKeyShare
    self.ipv6Flows = ipv6Flows
  }
}
