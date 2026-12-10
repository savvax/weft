import WeftShared

/// One entry of the system routing table, as `RoutesPort` reports it.
public struct Route: Sendable, Hashable {
  public var destination: CIDR
  /// Nil for an interface (link-layer) route.
  public var gateway: IPAddress?
  public var interface: InterfaceID
  /// RTF_IFSCOPE: bound to its interface; ordinary lookups ignore it (idle `utun`s).
  public var isScoped: Bool

  public init(destination: CIDR, gateway: IPAddress?, interface: InterfaceID, isScoped: Bool = false) {
    self.destination = destination
    self.gateway = gateway
    self.interface = interface
    self.isScoped = isScoped
  }

  public var isDefault: Bool { destination.prefix == 0 }
}

/// A copy of the routing table. The engine keeps it without the adapter's routes, so lookups
/// answer "what would happen without Weft".
public struct RoutingTable: Sendable, Hashable {
  public var routes: [Route]

  public init(_ routes: [Route]) { self.routes = routes }

  /// The table without every route on interface `name` (the adapter).
  public func removing(interface name: String) -> RoutingTable {
    RoutingTable(routes.filter { $0.interface.name != name })
  }

  /// Longest-prefix match among non-scoped routes of the address family. Ties keep table order.
  public func naturalRoute(to address: IPAddress) -> Route? {
    var best: Route? = nil
    for route in routes where !route.isScoped && route.destination.contains(address) {
      if best.map({ route.destination.prefix > $0.destination.prefix }) ?? true { best = route }
    }
    return best
  }

  /// The ordinary (non-scoped) default route of the family, if any.
  public func defaultRoute(_ family: AddressFamily) -> Route? {
    routes.first { !$0.isScoped && $0.isDefault && $0.destination.family == family }
  }

  /// First non-scoped, non-default route that wholly covers at least one capture route of the family
  /// (a foreign route): its prefix contains the capture route. OpenVPN's `0.0.0.0/1` and
  /// `128.0.0.0/1` qualify; a LAN `/24` does not.
  public func routeCoveringCapture(_ family: AddressFamily) -> Route? {
    let capture = CaptureRoutes.routes(family)
    return routes.first { route in
      !route.isScoped && !route.isDefault && capture.contains { route.destination.contains($0) }
    }
  }
}
