import Darwin
import WeftCore
import WeftShared

/// The interfaces `getifaddrs` reports, reduced to what `LinkMonitor` needs: the candidate physical
/// interfaces that are up and carry an IPv4 or IPv6 address, with their subnet prefixes.
enum InterfaceAddresses {
  struct Entry {
    var name: String
    var index: UInt32
    var subnet4: CIDR?
    var subnet6: CIDR?
  }

  /// Addressed candidates by name, sorted. The `if_data` that `getifaddrs` carries is 32-bit and left
  /// alone: counters come from `InterfaceCounters`.
  static func read() -> [Entry] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let head = list else { return [] }
    defer { freeifaddrs(list) }
    var entries: [String: Entry] = [:]
    var cursor: UnsafeMutablePointer<ifaddrs>? = head
    while let item = cursor {
      cursor = item.pointee.ifa_next
      guard let name = item.pointee.ifa_name.map({ String(cString: $0) }), isCandidate(name),
        item.pointee.ifa_flags & UInt32(IFF_UP) != 0, let sockaddr = item.pointee.ifa_addr
      else { continue }
      let index = if_nametoindex(name)
      guard index != 0 else { continue }
      switch Int32(sockaddr.pointee.sa_family) {
      case AF_INET:
        let address = sockaddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        var entry = entries[name] ?? Entry(name: name, index: index, subnet4: nil, subnet6: nil)
        if let mask = item.pointee.ifa_netmask, Int32(mask.pointee.sa_family) == AF_INET {
          let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
          entry.subnet4 = CIDR(
            .v4(UInt32(bigEndian: address.sin_addr.s_addr)),
            prefix: prefixLength(ofNetmask: UInt32(bigEndian: netmask.sin_addr.s_addr)))
        }
        entries[name] = entry
      case AF_INET6:
        var entry = entries[name] ?? Entry(name: name, index: index, subnet4: nil, subnet6: nil)
        if let mask = item.pointee.ifa_netmask, Int32(mask.pointee.sa_family) == AF_INET6 {
          let address = sockaddr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
          let netmask = mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
          withUnsafeBytes(of: address.sin6_addr) { ip in
            withUnsafeBytes(of: netmask.sin6_addr) { mask in
              if let prefix = prefix6(ip, mask) { entry.subnet6 = preferred(entry.subnet6, prefix) }
            }
          }
        }
        entries[name] = entry
      default:
        break
      }
    }
    return entries.values.sorted { $0.name < $1.name }
  }

  /// `en*` and `feth*` only: tunnels and service interfaces (`utun`, `ipsec`, `bridge`, `awdl`, `llw`,
  /// `anpi`, `ap`, `nan`, `gif`, `stf`, `lo`, `vmenet`) never start with those.
  static func isCandidate(_ name: String) -> Bool { name.hasPrefix("en") || name.hasPrefix("feth") }

  /// Prefix length of an IPv4 netmask (host order): its leading one bits.
  static func prefixLength(ofNetmask netmask: UInt32) -> UInt8 { UInt8((~netmask).leadingZeroBitCount) }

  /// The prefix of an IPv6 address and netmask, 16 network-order bytes each.
  static func prefix6(_ address: some Collection<UInt8>, _ netmask: some Collection<UInt8>) -> CIDR? {
    guard let ip = IPAddress(bytes: address), case .v6(let mask) = IPAddress(bytes: netmask) else { return nil }
    return CIDR(ip, prefix: UInt8((~mask).leadingZeroBitCount))
  }

  /// Of the IPv6 prefixes of one interface the one that names its network: a global one before the
  /// link-local `fe80::/64` every interface has; otherwise the smaller, so the choice does not depend
  /// on the order `getifaddrs` lists addresses.
  static func preferred(_ current: CIDR?, _ new: CIDR) -> CIDR {
    guard let current else { return new }
    if isLinkLocal(current) != isLinkLocal(new) { return isLinkLocal(new) ? current : new }
    return current.description < new.description ? current : new
  }

  /// `fe80::/10` (RFC 4291): the top ten bits of `fe80`.
  private static func isLinkLocal(_ prefix: CIDR) -> Bool {
    if case .v6(let value) = prefix.address { return value >> 118 == 0xfe80 >> 6 }
    return false
  }
}
