import WeftShared

/// A TCP connection as the app sees it in the adapter.
public struct FlowKey: Sendable, Hashable {
  public var source: Endpoint
  public var destination: Endpoint

  public init(source: Endpoint, destination: Endpoint) {
    self.source = source
    self.destination = destination
  }
}

/// Address translation table for TCP. A value type; the engine owns the only copy.
///
/// Each flow gets a unique pool endpoint (an address of the adapter network other than its network
/// address, `local` and the last address, plus a port 1024...65535). The mapping is a bijection: two
/// different flows never share a pool endpoint, whatever their addresses and ports (including foreign
/// source addresses from internet sharing or VMs). Allocation is round-robin over the pool and never reuses
/// an endpoint before the pool wraps around, so a closed connection in TIME_WAIT is not hit by a new one.
public struct NatTable: Sendable {
  public let plan: TunAddressPlan
  public let listenerPort4: UInt16
  public let listenerPort6: UInt16
  public let capacity: Int
  private var flows: [FlowKey: Endpoint] = [:]
  private var pools: [Endpoint: FlowKey] = [:]
  private var cursor4 = PoolCursor()
  private var cursor6 = PoolCursor()

  public init(plan: TunAddressPlan, listenerPort4: UInt16, listenerPort6: UInt16, capacity: Int) {
    self.plan = plan
    self.listenerPort4 = listenerPort4
    self.listenerPort6 = listenerPort6
    self.capacity = capacity
  }

  public var count: Int {
    flows.count
  }

  /// Allocates the pool endpoint for `flow` (same family as the flow). Returns the existing one if the flow
  /// is already present; nil when `capacity` flows are present.
  public mutating func insert(_ flow: FlowKey) -> Endpoint? {
    if let existing = flows[flow] { return existing }
    let network = plan.network(flow.source.address.family)
    let addressCount = Self.addressCount(network)
    guard addressCount > 0, count < capacity, count < addressCount * PoolCursor.portCount else { return nil }
    let family = network.family
    var cursor = family == .v4 ? cursor4 : cursor6
    // Bounded by the guard: at least one endpoint is free, and the cursor visits every position once.
    var endpoint: Endpoint
    repeat {
      endpoint = Endpoint(Self.address(network, index: cursor.address), cursor.port)
      cursor.advance(addressCount: addressCount)
    } while pools[endpoint] != nil
    flows[flow] = endpoint
    pools[endpoint] = flow
    if family == .v4 { cursor4 = cursor } else { cursor6 = cursor }
    return endpoint
  }

  public mutating func remove(_ flow: FlowKey) {
    if let endpoint = flows.removeValue(forKey: flow) { pools[endpoint] = nil }
  }

  public func pool(for flow: FlowKey) -> Endpoint? {
    flows[flow]
  }

  public func flow(forPool endpoint: Endpoint) -> FlowKey? {
    pools[endpoint]
  }

  public func listener(_ family: AddressFamily) -> Endpoint {
    Endpoint(plan.local(family), family == .v4 ? listenerPort4 : listenerPort6)
  }

  /// Pool addresses start two above the network address (`local` is network + 1). IPv4 ends before the
  /// broadcast address; IPv6 stops after 65 536 addresses, far more than any table needs.
  static func addressCount(_ network: CIDR) -> Int {
    switch network.address {
    case .v4: max(0, (1 << (32 - Int(network.prefix))) - 3)
    case .v6: 65_536
    }
  }

  static func address(_ network: CIDR, index: Int) -> IPAddress {
    switch network.address {
    case .v4(let value): .v4(value &+ UInt32(2 + index))
    case .v6(let value): .v6(value &+ UInt128(2 + index))
    }
  }
}
