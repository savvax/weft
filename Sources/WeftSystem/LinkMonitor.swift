import Darwin
import Dispatch
import Network
import WeftCore
import WeftEngine
import WeftShared

/// `LinksPort` over `getifaddrs`, SystemConfiguration, the routing table and the kernel's interface
/// counters. `current` reads them all at once, for the engine's every-tick call;
/// the one slow source, SystemConfiguration, is kept until the set of interfaces changes. `onChange`
/// comes once per engine-queue turn however many sources fired in it: address and interface messages on
/// the routing socket, and the path watchers when an interface appears, vanishes or changes its
/// expensive / constrained flags. Nothing here decides anything.
@EngineActor public final class LinkMonitor: LinksPort {
  public var onChange: (@EngineActor () -> Void)?

  private let routes: RouteSocket
  private let monitor = NWPathMonitor()
  /// -1 without a routing socket: no notifications, everything else still works.
  let routeFD: Int32
  private var routeSource: DispatchSourceRead?
  private var paths: [String: InterfacePaths] = [:]
  private var flags: [String: (expensive: Bool, constrained: Bool)] = [:]
  private var ports: [String: HardwarePorts.Port]?
  /// Whether the unscoped monitor has reported once: its first report only installs the watchers.
  private var primed = false
  private var notificationPending = false
  private static let typeOffset = MemoryLayout<rt_msghdr>.offset(of: \.rtm_type) ?? 3

  public init() {
    routes = RouteSocket()
    if let fd = try? Fd.routeSocket() {
      routeFD = fd
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      routeSource = source
      // Weak: the source must not keep the monitor alive; releasing the monitor cancels it, which closes `fd`.
      source.setEventHandler { [weak self] in EngineActor.assumeIsolated { self?.routeMessages() } }
      source.setCancelHandler { Fd.close(fd) }
      source.resume()
    } else {
      routeFD = -1
    }
    monitor.pathUpdateHandler = { [weak self] path in
      EngineActor.assumeIsolated { self?.interfacesChanged(path.availableInterfaces) }
    }
    monitor.start(queue: EngineActor.queue)
  }

  deinit {
    routeSource?.cancel()  // its cancel handler closes the socket
    monitor.cancel()
  }

  public func current() -> [LinkFacts] {
    let ports = self.ports ?? HardwarePorts.read()
    self.ports = ports
    let routes = self.routes.snapshot().routes
    let arp = GatewayInfo.arpTable()
    return InterfaceAddresses.read().map { facts($0, ports: ports, routes: routes, arp: arp) }
  }

  public func counters() -> [String: ByteCounts] { InterfaceCounters.read() }

  /// The interfaces with a path watcher now; tests wait for the monitor's first report.
  var monitored: [String] { paths.keys.sorted() }

  // MARK: Facts

  private func facts(
    _ entry: InterfaceAddresses.Entry, ports: [String: HardwarePorts.Port], routes: [Route],
    arp: [UInt32: [WeftShared.IPAddress: String]]
  ) -> LinkFacts {
    let id = InterfaceID(entry.name, index: entry.index)
    let defaults = routes.filter { $0.isDefault && $0.interface == id }
    let gateway4 = gateway(.v4, in: defaults)
    let port = ports[entry.name]
    let hardwarePort = port?.name ?? entry.name
    let flags = self.flags[entry.name] ?? (expensive: false, constrained: false)
    return LinkFacts(
      id: id,
      kind: HardwarePorts.kind(type: port?.type, hardwarePort: hardwarePort, name: entry.name),
      hardwarePort: hardwarePort,
      isExpensive: flags.expensive,
      isConstrained: flags.constrained,
      subnet4: entry.subnet4,
      subnet6: entry.subnet6,
      gateway4: gateway4,
      gateway6: gateway(.v6, in: defaults),
      gatewayMAC: gateway4.flatMap { arp[entry.index]?[$0] })
  }

  /// The gateway of the interface's default route of `family`, scoped or not; the ordinary one first.
  private func gateway(_ family: AddressFamily, in defaults: [Route]) -> WeftShared.IPAddress? {
    let candidates = defaults.filter { $0.destination.family == family && $0.gateway != nil }
    return (candidates.first { !$0.isScoped } ?? candidates.first)?.gateway
  }

  // MARK: Events, on the engine queue

  /// One `onChange` per turn: the first signal of a burst queues the delivery, the rest arrive before it.
  private func notify() {
    guard !notificationPending else { return }
    notificationPending = true
    EngineActor.queue.async {
      EngineActor.assumeIsolated {
        self.notificationPending = false
        self.onChange?()
      }
    }
  }

  /// Address and interface messages on the routing socket are the one reason besides the path watchers
  /// for `onChange`; every other message is drained unread. An interface message invalidates the cached
  /// SystemConfiguration data: the interfaces themselves changed.
  private func routeMessages() {
    var buffer = [UInt8](repeating: 0, count: 2048)
    var relevant = false
    while true {
      let count = recv(routeFD, &buffer, buffer.count, 0)
      guard count >= MemoryLayout<rt_msghdr>.size else { break }  // EAGAIN, EINTR or a short message
      switch buffer[Self.typeOffset] {
      case UInt8(RTM_NEWADDR), UInt8(RTM_DELADDR): relevant = true
      case UInt8(RTM_IFINFO):
        relevant = true
        ports = nil
      default: break
      }
    }
    if relevant { notify() }
  }

  /// The unscoped monitor's view of the usable interfaces: one `InterfacePaths` per candidate, created
  /// when it appears, replaced when its `NWInterface` object changes (an interface re-created), dropped
  /// when it is gone.
  private func interfacesChanged(_ available: [NWInterface]) {
    var wanted: [String: NWInterface] = [:]
    for interface in available where InterfaceAddresses.isCandidate(interface.name) {
      wanted[interface.name] = interface
    }
    var changed = false
    for (name, interface) in wanted.sorted(by: { $0.key < $1.key }) where paths[name]?.interface != interface {
      paths[name]?.cancel()
      let watcher = InterfacePaths(interface)
      watcher.onChange = { [weak self] in self?.flagsChanged(name) }
      paths[name] = watcher
      flags.removeValue(forKey: name)
      changed = true
    }
    for name in paths.keys.sorted() where wanted[name] == nil {
      paths.removeValue(forKey: name)?.cancel()
      flags.removeValue(forKey: name)
      changed = true
    }
    if changed { ports = nil }
    // The first report describes the start, not a change.
    if primed, changed { notify() }
    primed = true
  }

  private func flagsChanged(_ name: String) {
    flags[name] = (expensive: paths[name]?.isExpensive ?? false, constrained: paths[name]?.isConstrained ?? false)
    notify()
  }
}
