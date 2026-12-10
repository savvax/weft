import Darwin
import WeftShared

/// The capture routes as routing-socket messages: only `CaptureRoutes.routes` and the
/// adapter's two network routes, each leading into the adapter and nothing else. Messages are built
/// here as bytes (pure, tested) and written to a `PF_ROUTE` socket, one syscall per route.
enum Routes {
  /// Adds or removes `routes` through interface `index`; false when one of them failed. `ESRCH` on a
  /// removal is success: a missing route is removed. `EEXIST` on an add is success only for the adapter's
  /// own two network routes (`toleratesExisting`), which the kernel creates with the address; for a capture
  /// route it means a foreign route keeps that prefix, so the family must fail (bug 9). Nothing stays
  /// half-done: a failed add takes back what this call already added.
  static func set(
    _ fd: Int32, _ routes: [CIDR], add: Bool, interface: UInt32, toleratesExisting: Bool = false,
    through write: (Int32, [UInt8]) -> Int32 = send
  ) -> Bool {
    let tolerated = add ? (toleratesExisting ? EEXIST : 0) : ESRCH
    for (done, route) in routes.enumerated() {
      let failure = write(fd, message(add: add, destination: route, interface: interface))
      if failure != 0, failure != tolerated {
        if add { _ = set(fd, Array(routes.prefix(done)), add: false, interface: interface, through: write) }
        return false
      }
    }
    return true
  }

  /// One message to the routing socket; errno, 0 on success.
  private static func send(_ fd: Int32, _ message: [UInt8]) -> Int32 {
    Darwin.write(fd, message, message.count) < 0 ? errno : 0
  }

  /// One `rt_msghdr` followed by destination, gateway and netmask (`sockaddr_dl` naming the interface),
  /// each a whole number of four bytes long.
  static func message(add: Bool, destination: CIDR, interface: UInt32) -> [UInt8] {
    var header = rt_msghdr()
    header.rtm_version = UInt8(RTM_VERSION)
    header.rtm_type = add ? UInt8(RTM_ADD) : UInt8(RTM_DELETE)
    // As `route add -interface` does: no RTF_GATEWAY with a link-level gateway, which the kernel refuses.
    header.rtm_flags = RTF_UP | RTF_STATIC
    header.rtm_addrs = RTA_DST | RTA_NETMASK | RTA_GATEWAY
    let gateway = sockaddr_dl(
      sdl_len: UInt8(MemoryLayout<sockaddr_dl>.size), sdl_family: sa_family_t(AF_LINK), sdl_index: UInt16(interface),
      sdl_type: 0, sdl_nlen: 0, sdl_alen: 0, sdl_slen: 0, sdl_data: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    // The kernel reads the sockaddrs in RTA bit order: destination, gateway, netmask.
    var bytes = withUnsafeBytes(of: header) { Array($0) } + address(destination.address)
    bytes +=
      withUnsafeBytes(of: gateway) { Array($0) } + address(netmask(destination.prefix, family: destination.family))
    withUnsafeBytes(of: UInt16(bytes.count)) { bytes.replaceSubrange(0..<2, with: $0) }
    return bytes
  }

  /// The first `prefix` bits set: 18 -> `255.255.192.0`.
  static func netmask(_ prefix: UInt8, family: AddressFamily) -> IPAddress {
    switch family {
    case .v4: return .v4(prefix == 0 ? 0 : ~UInt32(0) << (32 - UInt32(prefix)))
    case .v6: return .v6(prefix == 0 ? 0 : ~UInt128(0) << (128 - UInt32(prefix)))
    }
  }

  /// `sockaddr_in` / `sockaddr_in6` carrying `address`, network byte order inside.
  static func address(_ address: IPAddress) -> [UInt8] {
    switch address {
    case .v4(let value):
      var socket = sockaddr_in()
      socket.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      socket.sin_family = sa_family_t(AF_INET)
      socket.sin_addr = in_addr(s_addr: value.bigEndian)
      return withUnsafeBytes(of: socket) { Array($0) }
    case .v6:
      var socket = sockaddr_in6()
      socket.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      socket.sin6_family = sa_family_t(AF_INET6)
      withUnsafeMutableBytes(of: &socket.sin6_addr) { $0.copyBytes(from: address.bytes) }
      return withUnsafeBytes(of: socket) { Array($0) }
    }
  }
}
