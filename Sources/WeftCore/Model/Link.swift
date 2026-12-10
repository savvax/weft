import WeftShared

/// A network interface: BSD name (`en0`) and kernel index (for IP_BOUND_IF / IPV6_BOUND_IF).
public struct InterfaceID: Sendable, Hashable, Codable, Comparable {
  public var name: String
  public var index: UInt32

  public init(_ name: String, index: UInt32) {
    self.name = name
    self.index = index
  }

  public static func < (a: InterfaceID, b: InterfaceID) -> Bool { (a.name, a.index) < (b.name, b.index) }
}

/// A link is a physical interface with a default route; it is identified by its interface.
public typealias LinkID = InterfaceID

public enum LinkKind: Sendable, Hashable, Codable {
  case ethernet
  case wifi
  /// iPhone USB / hotspot, Android `feth*` tethering, any cellular path.
  case tether
  case other
}

/// How a link takes part in combining.
public enum LinkRole: Sendable, Hashable, Codable, CaseIterable {
  case active
  /// Used only when active links are saturated.
  case overflow
  /// Weft does not use it.
  case reserve
  case off
}

/// Result of the link health checks.
public enum LinkHealth: Sendable, Hashable, Codable {
  case checking
  case working
  case noInternet
  case captivePortal
  case noRoute
}

/// Bits per second in each direction. Also used for capacities.
public struct Rate: Sendable, Hashable, Codable {
  public var down: Double
  public var up: Double

  public init(down: Double, up: Double) {
    self.down = down
    self.up = up
  }

  public static let zero = Rate(down: 0, up: 0)

  public static func mbps(_ down: Double, _ up: Double) -> Rate { Rate(down: down * 1e6, up: up * 1e6) }
}

/// Identity of a link profile across reconnects: hardware port plus network signature.
/// The signature is `<network>|<MAC>`, built by `LinkFacts.profileKey`; it is stored locally and never
/// shown.
public struct LinkProfileKey: Sendable, Hashable, Codable {
  public var hardwarePort: String
  public var signature: String

  public init(hardwarePort: String, signature: String) {
    self.hardwarePort = hardwarePort
    self.signature = signature
  }
}

/// Facts about one physical interface, as `LinksPort` reports them. No decisions here.
public struct LinkFacts: Sendable, Hashable {
  public var id: InterfaceID
  public var kind: LinkKind
  /// User-visible hardware port name ("Ethernet", "Wi-Fi", "iPhone USB").
  public var hardwarePort: String
  public var isExpensive: Bool
  /// Low Data Mode.
  public var isConstrained: Bool
  /// IPv4 subnet of the interface, e.g. 192.168.1.0/24.
  public var subnet4: CIDR?
  /// IPv6 prefix of the interface; a global one before the link-local `fe80::/64`.
  public var subnet6: CIDR?
  public var gateway4: IPAddress?
  public var gateway6: IPAddress?
  /// MAC of the IPv4 gateway, lowercase hex with colons; nil until ARP resolves, and after the entry
  /// expired.
  public var gatewayMAC: String?

  public init(
    id: InterfaceID, kind: LinkKind, hardwarePort: String, isExpensive: Bool = false, isConstrained: Bool = false,
    subnet4: CIDR? = nil, subnet6: CIDR? = nil, gateway4: IPAddress? = nil, gateway6: IPAddress? = nil,
    gatewayMAC: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.hardwarePort = hardwarePort
    self.isExpensive = isExpensive
    self.isConstrained = isConstrained
    self.subnet4 = subnet4
    self.subnet6 = subnet6
    self.gateway4 = gateway4
    self.gateway6 = gateway6
    self.gatewayMAC = gatewayMAC
  }

  /// The profile key of this link's network: what identifies the network, most specific
  /// first - the IPv4 gateway and its MAC, else the IPv6 gateway, else the subnet prefixes. The MAC is
  /// `-` until ARP resolves; `profileIndex(in:)` finds the profile across that change. Without an IPv4
  /// gateway the old key was `-|-`, one profile for every such network on the port.
  public var profileKey: LinkProfileKey {
    LinkProfileKey(hardwarePort: hardwarePort, signature: "\(network)|\(gatewayMAC ?? "-")")
  }

  /// The index of the profile for this link's network in `profiles`, nil without one. Several match when
  /// the MAC is unknown here: the smallest signature wins, whatever the array order.
  public func profileIndex(in profiles: [LinkProfile]) -> Int? {
    profiles.indices.filter { matches(profiles[$0].key) }.min {
      profiles[$0].key.signature < profiles[$1].key.signature
    }
  }

  /// The profile for this link's network, nil without one.
  public func profile(in profiles: [LinkProfile]) -> LinkProfile? {
    profileIndex(in: profiles).map { profiles[$0] }
  }

  /// Whether `key` names this link's network: the same hardware port and network with the same MAC, or
  /// with the MAC unknown on one side (ARP not resolved yet, or the entry gone again); or the old
  /// format's `-|-`, which stood for a link without an IPv4 gateway, as this one is now.
  public func matches(_ key: LinkProfileKey) -> Bool {
    guard key.hardwarePort == hardwarePort else { return false }
    if key.signature == "-|-" { return gateway4 == nil }
    guard let separator = key.signature.lastIndex(of: "|"), key.signature[..<separator] == network
    else { return false }
    let mac = key.signature[key.signature.index(after: separator)...]
    return mac == (gatewayMAC ?? "-") || mac == "-" || gatewayMAC == nil
  }

  /// The network part of the signature: the IPv4 gateway, else the IPv6 gateway, else the subnet
  /// prefixes sorted; `-` for a link without any address, which is no link.
  private var network: String {
    if let gateway4 { return gateway4.description }
    if let gateway6 { return gateway6.description }
    let prefixes = [subnet4, subnet6].compactMap { $0?.description }.sorted()
    return prefixes.isEmpty ? "-" : prefixes.joined(separator: ",")
  }
}

/// Everything decisions need to know about one link at one moment. Built by `LinkRegistry`.
public struct LinkState: Sendable, Hashable {
  public var id: LinkID
  public var kind: LinkKind
  /// Effective role: user choice or default, already demoted for quota or duplicate.
  public var role: LinkRole
  public var health: LinkHealth
  public var hasIPv4: Bool
  public var hasIPv6: Bool
  public var isExpensive: Bool
  /// Set when this link shares subnet and gateway (IP and MAC) with another and the user did not allow it.
  public var duplicateOf: LinkID?
  /// Typical round-trip time, if measured.
  public var rtt: Duration?
  /// Interface throughput over the last second, all traffic including traffic that bypasses Weft.
  public var rate: Rate
  /// User-entered capacity; disables estimation for this link.
  public var manualCapacity: Rate?

  public init(
    id: LinkID, kind: LinkKind = .ethernet, role: LinkRole = .active, health: LinkHealth = .working,
    hasIPv4: Bool = true, hasIPv6: Bool = false, isExpensive: Bool = false, duplicateOf: LinkID? = nil,
    rtt: Duration? = nil, rate: Rate = .zero, manualCapacity: Rate? = nil
  ) {
    self.id = id
    self.kind = kind
    self.role = role
    self.health = health
    self.hasIPv4 = hasIPv4
    self.hasIPv6 = hasIPv6
    self.isExpensive = isExpensive
    self.duplicateOf = duplicateOf
    self.rtt = rtt
    self.rate = rate
    self.manualCapacity = manualCapacity
  }

  public func has(_ family: AddressFamily) -> Bool { family == .v4 ? hasIPv4 : hasIPv6 }

  /// Usable for capture and scheduling: active or overflow, not a duplicate, not known to be broken.
  /// `.checking` counts as usable: a new link is innocent until three probes fail.
  public var isUsable: Bool {
    (role == .active || role == .overflow) && duplicateOf == nil && (health == .working || health == .checking)
  }
}
