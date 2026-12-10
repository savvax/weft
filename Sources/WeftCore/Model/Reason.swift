/// Reason code of a per-flow decision. Text lives in WeftUI.
public enum Reason: Sendable, Hashable, Codable, CaseIterable {
  // pass-through
  /// The most specific natural route is not a default route (VPN subnet, split tunnel, LAN).
  case naturalRouteNotDefault
  /// The natural default route does not belong to a managed physical link.
  case naturalRouteNotManaged
  /// The family is not capturing (waiting or pass-through mode) - flow arrived during a transition.
  case notCapturing
  /// No usable link carries this address family.
  case noLinkForFamily
  /// Not enough data to decide safely.
  case insufficientData
  /// A rule says "always the primary link".
  case rulePrimary
  // managed
  case rulePinned
  case ruleDownloader
  /// Ordinary flow following the destination key's affinity.
  case affinity
  /// Ordinary flow, first link below the load threshold.
  case fillInOrder
  /// Bulk flow or all links saturated: smooth weighted round-robin.
  case proportional
  /// Exploration share for a link with unknown capacity.
  case explore
  /// Bulk flow sent where the measured speed per connection is higher.
  case equalize
  // reject
  case flowLimit
  case strictRuleUnavailable
  case noRoute
}
