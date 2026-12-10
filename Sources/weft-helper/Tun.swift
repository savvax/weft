import Darwin
import WeftShared

/// The adapter: a `utun` from the kernel control socket with the addresses of one
/// `TunAddressPlan`, its MTU and its two network routes.
enum Tun {
  /// What `open` returns: the kernel's descriptor, the interface index, the `TunInfo` for the app, and
  /// whether the IPv6 address was accepted (no IPv6 routes otherwise).
  typealias Opened = (descriptor: Int32, index: UInt32, info: TunInfo, hasV6: Bool)

  /// Measured: at 1500 the per-packet rewrite took a core at 450 Mbit/s upload; at 9000
  /// upload and download match the direct path (~800 Mbit/s) at under half a core. 16384 is accepted
  /// but TCP through the relay fell to ~50 Mbit/s and QUIC upload dropped too.
  static let mtu: UInt32 = 9000
  private static let control = "com.apple.net.utun_control"
  // `ioctl` request numbers, which the SDK defines only as macros that Swift does not import:
  // CTLIOCGINFO, SIOCAIFADDR, SIOCAIFADDR_IN6, SIOCSIFMTU.
  private static let identifyController: UInt = 0xC064_4E03, addAddress: UInt = 0x8040_691A,
    addAddress6: UInt = 0x8080_691A, setMTU: UInt = 0x8020_6934

  /// The first candidate whose two networks overlap none of the `interfaces` prefixes
  /// and none of the `routes` at least as specific as its network: such a route would take the network's
  /// addresses from the adapter. A less specific one (the default route, a VPN's 0.0.0.0/1) loses to the
  /// adapter's own network routes and takes no candidate. Nil when every candidate is taken.
  static func plan(avoiding interfaces: [CIDR], routes: [CIDR] = []) -> Int? {
    TunAddressPlan.candidates.firstIndex { candidate in
      let networks = [candidate.network4, candidate.network6]
      return !interfaces.contains { prefix in networks.contains { overlaps(prefix, $0) } }
        && !routes.contains { route in networks.contains { route.prefix >= $0.prefix && overlaps(route, $0) } }
    }
  }

  /// Same family, and one prefix contains the other's address.
  static func overlaps(_ a: CIDR, _ b: CIDR) -> Bool {
    a.family == b.family && (a.contains(b.address) || b.contains(a.address))
  }

  /// The candidate for `open`, against what the kernel holds now: the interface prefixes and the routes,
  /// both read with `sysctl` as the app's `RouteMessages` does. A list that cannot be read is empty.
  static func freeCandidate() -> Int? {
    let r = MemoryLayout<rt_msghdr>.self
    let routes = prefixes(dump(NET_RT_DUMP), RTAX_DST) { _ in (r.size, r.offset(of: \.rtm_addrs) ?? 0) }
    return plan(avoiding: interfacePrefixes(), routes: routes)
  }

  /// The addresses come in `RTM_NEWADDR` messages, whose header is an `ifa_msghdr`; the `RTM_IFINFO` ones
  /// between them carry none. Read with `if_msghdr` for all, the walk stopped at the first address.
  static func interfacePrefixes() -> [CIDR] {
    let i = MemoryLayout<ifa_msghdr>.self
    return prefixes(dump(NET_RT_IFLIST), RTAX_IFA) {
      $0 == RTM_NEWADDR ? (i.size, i.offset(of: \.ifam_addrs) ?? 0) : nil
    }
  }

  /// The kernel's list `level` (`NET_RT_IFLIST`, `NET_RT_DUMP`) as raw messages; empty when it cannot be read.
  private static func dump(_ level: Int32) -> [UInt8] {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, level, 0]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    return sysctl(&mib, u_int(mib.count), &bytes, &size, nil, 0) == 0 ? Array(bytes.prefix(size)) : []
  }

  /// The prefix of the address in slot `slot` of every message of `dump`, with the netmask of slot
  /// `RTAX_NETMASK`. `layout` gives, for a message type, its header size and where its addrs field is (nil:
  /// skip the message); the first field is the message length. After the header come the sockaddrs it names, each padded to 4 bytes; bytes past `sa_len` (the kernel shortens
  /// netmasks) or past the message read as zero. A malformed or cut-off message ends the walk. A zero mask
  /// is a host prefix: an address still being added (0.0.0.0) must never take every candidate.
  static func prefixes(_ dump: [UInt8], _ slot: Int32, layout: (UInt8) -> (header: Int, addrs: Int)?) -> [CIDR] {
    var prefixes: [CIDR] = []
    var cursor = 0
    while cursor + 4 <= dump.count {
      let length = Int(dump.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: UInt16.self) })
      let end = cursor + length
      guard length >= 4, end <= dump.count else { break }
      defer { cursor = end }
      guard let (header, addrs) = layout(dump[cursor + 3]), length >= header else { continue }
      let named = dump.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor + addrs, as: Int32.self) }
      var (address, mask): ([UInt8], [UInt8]) = ([], [])
      var at = cursor + header
      for i in 0..<RTAX_MAX where named & 1 << i != 0 {
        guard at < end else { break }
        let saLen = Int(dump[at])
        let body = (0..<28).map { $0 < saLen && at + $0 < end ? dump[at + $0] : 0 }
        if i == slot { address = body }
        if i == RTAX_NETMASK { mask = body }
        at += max(4, (saLen + 3) & ~3)
      }
      let v4 = address.count > 1 && address[1] == UInt8(AF_INET)
      if address.count > 1, v4 || address[1] == UInt8(AF_INET6),
        let ip = IPAddress(bytes: address[(v4 ? 4 : 8)..<(v4 ? 8 : 24)])
      {
        let ones = mask.dropFirst(v4 ? 4 : 8).reduce(0) { $0 + Int($1.nonzeroBitCount) }
        prefixes.append(CIDR(ip, prefix: ones == 0 ? ip.bitWidth : UInt8(ones)))
      }
    }
    return prefixes
  }

  /// Creates the adapter with its addresses, MTU and network routes; nil leaves nothing behind. The
  /// kernel brings a `utun` up by itself, and `UTUN_OPT_IFNAME` names it.
  static func open(routes: Int32) -> Opened? {
    let kernel = connect()
    var (nameBuffer, length) = ([UInt8](repeating: 0, count: 32), socklen_t(32))
    guard let descriptor = kernel, getsockopt(descriptor, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, &nameBuffer, &length) == 0,
      let name = String(validating: nameBuffer.prefix { $0 != 0 }, as: UTF8.self), let unit = UInt32(name.dropFirst(4)),
      let picked = freeCandidate()
    else {
      _ = kernel.map { close($0) }
      return nil
    }
    let plan = TunAddressPlan.candidates[picked]
    let index = if_nametoindex(name)
    guard let hasV6 = configure(name, plan), index != 0,
      // No IPv6 network route without an IPv6 address on the adapter; the kernel may hold the networks already.
      Routes.set(
        routes, hasV6 ? [plan.network4, plan.network6] : [plan.network4], add: true, interface: index,
        toleratesExisting: true)
    else {
      close(descriptor)
      return nil
    }
    return (descriptor, index, TunInfo(unit: unit, plan: UInt8(picked), mtu: mtu), hasV6)
  }

  /// A connected `utun` control socket; `sc_unit` 0 lets the kernel pick the unit.
  private static func connect() -> Int32? {
    let descriptor = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL)
    var info = ctl_info()
    copy(control.utf8, into: &info.ctl_name)
    guard descriptor >= 0, ioctl(descriptor, identifyController, &info) == 0 else {
      if descriptor >= 0 { close(descriptor) }
      return nil
    }
    var address = sockaddr_ctl(
      sc_len: UInt8(MemoryLayout<sockaddr_ctl>.size), sc_family: sa_family_t(AF_SYSTEM),
      ss_sysaddr: UInt16(AF_SYS_CONTROL), sc_id: info.ctl_id, sc_unit: 0, sc_reserved: (0, 0, 0, 0, 0))
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_ctl>.size))
      }
    }
    if result != 0 { close(descriptor) }
    return result == 0 ? descriptor : nil
  }

  /// Addresses and MTU through datagram sockets (MTU through any socket, an address through its family's). Nil
  /// when the IPv4 part failed; otherwise whether the IPv6 address was accepted too.
  private static func configure(_ name: String, _ plan: TunAddressPlan) -> Bool? {
    let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var alias = ifaliasreq()
    copy(name.utf8, into: &alias.ifra_name)
    copy(Routes.address(plan.local4), into: &alias.ifra_addr)
    copy(Routes.address(plan.local4), into: &alias.ifra_broadaddr)  // point-to-point with the local listener
    copy(Routes.address(Routes.netmask(plan.network4.prefix, family: .v4)), into: &alias.ifra_mask)
    var alias6 = aliasRequest6(name, plan)
    var request = ifreq()
    copy(name.utf8, into: &request.ifr_name)
    request.ifr_ifru.ifru_mtu = Int32(mtu)
    guard ioctl(descriptor, addAddress, &alias) == 0, ioctl(descriptor, setMTU, &request) == 0 else { return nil }
    // Address ioctls go to the socket's own family: on the IPv4 socket the IPv6 address was never added.
    let descriptor6 = socket(AF_INET6, SOCK_DGRAM, 0)
    defer { if descriptor6 >= 0 { close(descriptor6) } }
    return descriptor6 >= 0 && ioctl(descriptor6, addAddress6, &alias6) == 0
  }

  /// The IPv6 address request. `copy` takes the array's elements: `withUnsafeBytes(of:)` here once read the
  /// array's own pointer, and the adapter never had an IPv6 address.
  static func aliasRequest6(_ name: String, _ plan: TunAddressPlan) -> in6_aliasreq {
    var alias6 = in6_aliasreq()  // lifetimes below: ND6_INFINITE_LIFETIME
    copy(name.utf8, into: &alias6.ifra_name)
    copy(Routes.address(plan.local6), into: &alias6.ifra_addr)
    copy(Routes.address(Routes.netmask(plan.network6.prefix, family: .v6)), into: &alias6.ifra_prefixmask)
    alias6.ifra_lifetime = in6_addrlifetime(ia6t_expire: 0, ia6t_preferred: 0, ia6t_vltime: .max, ia6t_pltime: .max)
    alias6.ifra_flags = IN6_IFF_NODAD  // no neighbour solicitations through the adapter
    return alias6
  }

  /// Copies `bytes` into a fixed-size C field; the rest of the field stays zero.
  private static func copy(_ bytes: some Collection<UInt8>, into field: inout some Any) {
    withUnsafeMutableBytes(of: &field) { $0.copyBytes(from: bytes.prefix($0.count)) }
  }
}
