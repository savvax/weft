/// Addresses of the adapter. The helper picks the first candidate whose networks
/// do not overlap any interface address or existing route, and reports only its index to the app.
///
/// - `local4` / `local6` (network + 1) is the adapter's own address: captured traffic leaves apps with this
///   source address, and Weft's local TCP listener is bound to it.
/// - Every other host address of the network is a NAT pool address (`NatTable`): the kernel sees accepted
///   connections as coming from `pool:port`, and routes replies to the pool back into the adapter.
public struct TunAddressPlan: Sendable, Hashable {
  public let network4: CIDR
  public let network6: CIDR

  public init(network4: CIDR, network6: CIDR) {
    self.network4 = network4
    self.network6 = network6
  }

  public var local4: IPAddress {
    guard case .v4(let n) = network4.address else { return network4.address }
    return .v4(n + 1)
  }

  public var local6: IPAddress {
    guard case .v6(let n) = network6.address else { return network6.address }
    return .v6(n + 1)
  }

  public func local(_ family: AddressFamily) -> IPAddress { family == .v4 ? local4 : local6 }
  public func network(_ family: AddressFamily) -> CIDR { family == .v4 ? network4 : network6 }

  /// Fixed list; the index travels in `TunInfo.plan`. All IPv4 candidates lie inside `198.18.0.0/15`,
  /// which `CaptureRoutes.excludedV4` keeps out of capture.
  public static let candidates: [TunAddressPlan] = [
    TunAddressPlan(network4: CIDR(.v4(0xC612_0000), prefix: 18), network6: CIDR(.v6(ula(0)), prefix: 64)),
    TunAddressPlan(network4: CIDR(.v4(0xC612_4000), prefix: 18), network6: CIDR(.v6(ula(1)), prefix: 64)),
    TunAddressPlan(network4: CIDR(.v4(0xC612_8000), prefix: 18), network6: CIDR(.v6(ula(2)), prefix: 64)),
    TunAddressPlan(network4: CIDR(.v4(0xC612_C000), prefix: 18), network6: CIDR(.v6(ula(3)), prefix: 64)),
  ]

  /// `fd77:6566:7400:<subnet>::/64`.
  private static func ula(_ subnet: UInt128) -> UInt128 {
    (0xfd77_6566_7400 << 80) | (subnet << 64)
  }
}
