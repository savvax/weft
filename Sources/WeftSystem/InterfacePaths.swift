import Dispatch
import Network
import WeftEngine
import WeftShared

/// Whether one interface is expensive or in Low Data Mode, from paths pinned to that
/// interface. This SDK has no `NWPathMonitor(requiredInterface:)`; the path comes from idle UDP
/// `NWConnection`s whose parameters require the interface: each reports the `NWPath` flags of that
/// interface alone, and none sends a byte - a started UDP connection only binds and connects a socket,
/// and the destinations are documentation addresses that nothing routes. Expensive and constrained
/// paths stay allowed, else such an interface would read unsatisfied with its flags hidden. One
/// connection per family, since a path is unsatisfied without a route of that family on the interface.
/// Lives on the engine queue; `onChange` fires when either flag changes.
@EngineActor final class InterfacePaths {
  let interface: NWInterface

  private var byFamily: [AddressFamily: (expensive: Bool, constrained: Bool)] = [:]
  private var connections: [NWConnection] = []
  private var cancelled = false
  var onChange: (@EngineActor () -> Void)?

  init(_ interface: NWInterface) {
    self.interface = interface
    for (family, host) in [(AddressFamily.v4, "192.0.2.1"), (.v6, "2001:db8::1")] {
      let parameters = NWParameters.udp
      parameters.requiredInterface = interface
      parameters.prohibitExpensivePaths = false
      parameters.prohibitConstrainedPaths = false
      let connection = NWConnection(host: NWEndpoint.Host(host), port: 9, using: parameters)
      connection.pathUpdateHandler = { [weak self] path in
        EngineActor.assumeIsolated { self?.pathChanged(family, path) }
      }
      connections.append(connection)
    }
    for connection in connections { connection.start(queue: EngineActor.queue) }
  }

  /// Either family's path says so.
  var isExpensive: Bool { byFamily.values.contains { $0.expensive } }
  var isConstrained: Bool { byFamily.values.contains { $0.constrained } }

  func cancel() {
    cancelled = true
    for connection in connections { connection.cancel() }
    connections = []
  }

  private func pathChanged(_ family: AddressFamily, _ path: NWPath) {
    guard !cancelled else { return }
    let before = (isExpensive, isConstrained)
    byFamily[family] = (expensive: path.isExpensive, constrained: path.isConstrained)
    if (isExpensive, isConstrained) != before { onChange?() }
  }
}
