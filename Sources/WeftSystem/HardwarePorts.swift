import SystemConfiguration
import WeftCore

/// What SystemConfiguration knows about the interfaces: the interface type and the
/// user-visible hardware port name. One `SCNetworkInterfaceCopyAll` round trip costs milliseconds
/// (it talks to configd), so `LinkMonitor` keeps the result until the set of interfaces changes.
enum HardwarePorts {
  struct Port {
    /// `SCNetworkInterfaceGetInterfaceType`: "Ethernet", "IEEE80211", "Bridge", ...
    var type: String
    /// `SCNetworkInterfaceGetLocalizedDisplayName`: "Wi-Fi", "iPhone USB", "Thunderbolt 1", ...
    var name: String
  }

  private static let ethernet = kSCNetworkInterfaceTypeEthernet as String
  private static let wifi = kSCNetworkInterfaceTypeIEEE80211 as String

  /// By BSD name; empty when SystemConfiguration has nothing.
  static func read() -> [String: Port] {
    var ports: [String: Port] = [:]
    for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
      guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
      ports[bsd] = Port(
        type: SCNetworkInterfaceGetInterfaceType(interface) as String? ?? "",
        name: SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? ?? bsd)
    }
    return ports
  }

  /// iPhone USB, Bluetooth PAN and the `feth*` interfaces of Android tethering are
  /// tethering - they come as type Ethernet, so the names come first; then Ethernet and Wi-Fi by
  /// interface type; everything else is `.other`.
  static func kind(type: String?, hardwarePort: String, name: String) -> LinkKind {
    if name.hasPrefix("feth") || hardwarePort.contains("iPhone") || hardwarePort.contains("Bluetooth") {
      return .tether
    }
    if type == ethernet { return .ethernet }
    if type == wifi { return .wifi }
    return .other
  }
}
