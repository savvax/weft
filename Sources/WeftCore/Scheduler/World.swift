/// Facts at the moment of a decision.
public struct World: Sendable {
  public var links: [LinkState]
  /// Copy of the system table without the adapter's routes.
  public var routes: RoutingTable
  public var rules: RuleSet
  public var modes: FamilyModes
  public var now: Instant

  public init(links: [LinkState], routes: RoutingTable, rules: RuleSet, modes: FamilyModes, now: Instant) {
    self.links = links
    self.routes = routes
    self.rules = rules
    self.modes = modes
    self.now = now
  }
}
