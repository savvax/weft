import WeftCore
import WeftShared

/// The system routing table without Weft's own routes: a lookup here answers "what would
/// happen without Weft". Reread on every `RoutesPort` change and whenever the adapter comes or goes.
@EngineActor final class RouteOracle {
  private let routes: any RoutesPort
  /// Nil while no session is open: there is nothing to strip.
  private(set) var adapterName: String?
  /// The kernel's table as read, the adapter's routes included: what tells whether the capture routes are
  /// still installed.
  private(set) var snapshot = RoutingTable([])
  private(set) var table = RoutingTable([])

  init(routes: any RoutesPort) {
    self.routes = routes
  }

  func adapterChanged(to name: String?) {
    adapterName = name
    refresh()
  }

  func refresh() {
    snapshot = routes.snapshot()
    table = adapterName.map { snapshot.removing(interface: $0) } ?? snapshot
  }

  /// Every capture route of `family` is installed on the adapter, by the kernel's table
  /// rather than the helper's word. False without a session.
  func hasCaptureRoutes(_ family: AddressFamily) -> Bool {
    guard let adapterName else { return false }
    let installed = Set(snapshot.routes.filter { $0.interface.name == adapterName }.map(\.destination))
    return CaptureRoutes.routes(family).allSatisfy { installed.contains($0) }
  }
}
