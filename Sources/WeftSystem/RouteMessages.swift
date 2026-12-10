import Darwin
import WeftCore
import WeftShared

/// The kernel's routing messages (`rt_msghdr`, as `NET_RT_DUMP` returns them) turned into `Route`s.
/// Pure and bounds-checked: any buffer yields the routes found before the first malformed
/// message and nothing traps. Entries the oracle must not see are dropped: routes that are down, cloned
/// host routes (`RTF_WASCLONED`) and ARP / neighbour entries (`RTF_LLINFO`) - a cloned /32 for 8.8.8.8 on
/// en0 would otherwise be the most specific natural route for it - and whatever cannot be read or named.
enum RouteMessages {
  private static let headerSize = MemoryLayout<rt_msghdr>.size
  private static let sockaddrLength = offset(\.sa_len, of: sockaddr.self)
  private static let sockaddrFamily = offset(\.sa_family, of: sockaddr.self)
  private static let address4 = offset(\.sin_addr, of: sockaddr_in.self)
  private static let address6 = offset(\.sin6_addr, of: sockaddr_in6.self)

  static func parse(_ bytes: [UInt8], interfaceName: (UInt32) -> String?) -> [Route] {
    var routes: [Route] = []
    var offset = 0
    while offset + headerSize <= bytes.count {
      let header = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self) }
      let end = offset + Int(header.rtm_msglen)
      guard header.rtm_msglen >= headerSize, end <= bytes.count else { break }
      if let route = route(bytes[offset..<end], header: header, interfaceName: interfaceName) {
        routes.append(route)
      }
      offset = end
    }
    return routes
  }

  private static func route(
    _ message: ArraySlice<UInt8>, header: rt_msghdr, interfaceName: (UInt32) -> String?
  ) -> Route? {
    let flags = header.rtm_flags
    guard flags & RTF_UP != 0, flags & (RTF_WASCLONED | RTF_LLINFO) == 0,
      let name = interfaceName(UInt32(header.rtm_index))
    else { return nil }

    var destination: IPAddress?
    var gateway: IPAddress?
    var netmask: Sockaddr?
    var cursor = headerSize
    for slot in 0..<RTAX_MAX where header.rtm_addrs & (1 << slot) != 0 {
      guard let sockaddr = Sockaddr(message, at: cursor) else { break }
      cursor += sockaddr.padded
      switch slot {
      case RTAX_DST: destination = sockaddr.address
      case RTAX_GATEWAY: gateway = sockaddr.address
      case RTAX_NETMASK: netmask = sockaddr
      default: break
      }
    }
    guard let destination, let prefix = prefix(destination, netmask: netmask, host: flags & RTF_HOST != 0)
    else { return nil }
    return Route(
      destination: CIDR(destination, prefix: prefix), gateway: gateway,
      interface: InterfaceID(name, index: UInt32(header.rtm_index)), isScoped: flags & RTF_IFSCOPE != 0)
  }

  /// Prefix from the netmask: its leading one bits, bytes past `sa_len` counting as zero. Without a
  /// netmask a host route is fully specific and a network route is the default route only when its
  /// destination is all zeros; anything else cannot be expressed and is skipped.
  private static func prefix(_ destination: IPAddress, netmask: Sockaddr?, host: Bool) -> UInt8? {
    guard let netmask else {
      if host { return destination.bitWidth }
      return destination == .v4(0) || destination == .v6(0) ? 0 : nil
    }
    let (start, width) = destination.family == .v4 ? (address4, 4) : (address6, 16)
    var prefix: UInt8 = 0
    for index in 0..<width {
      let ones = UInt8((~netmask.byte(start + index)).leadingZeroBitCount)
      prefix += ones
      if ones < 8 { break }
    }
    return prefix
  }

  /// Where `field` of `T` starts inside `T`; nil only for computed properties, which C structs lack.
  private static func offset<T, Field>(_ field: KeyPath<T, Field>, of type: T.Type) -> Int {
    MemoryLayout<T>.offset(of: field) ?? 0
  }

  /// One `sockaddr` inside a message. Bytes past `sa_len` read as zero: the kernel leaves them undefined,
  /// and a short or empty netmask means zeros there.
  private struct Sockaddr {
    let bytes: ArraySlice<UInt8>
    /// Index of the first byte in `bytes`.
    let start: Int
    /// `sa_len`.
    let length: Int
    /// `sa_family`; 0 for netmasks.
    let family: Int32

    init?(_ bytes: ArraySlice<UInt8>, at offset: Int) {
      let start = bytes.startIndex + offset
      guard start < bytes.endIndex else { return nil }
      self.bytes = bytes
      self.start = start
      self.length = Int(bytes[start])
      self.family = bytes.indices.contains(start + sockaddrFamily) ? Int32(bytes[start + sockaddrFamily]) : 0
    }

    /// Step to the next sockaddr: `sa_len` rounded up to 4 bytes, 4 at least.
    var padded: Int { max(4, (length + 3) & ~3) }

    func byte(_ index: Int) -> UInt8 {
      let i = start + index
      return index < length && i < bytes.endIndex ? bytes[i] : 0
    }

    /// The IPv4 or IPv6 address; nil for any other family (`AF_LINK` gateways, netmasks). An IPv6
    /// link-local address loses the interface index the kernel embeds in its bytes 2-3 (KAME).
    var address: IPAddress? {
      switch family {
      case AF_INET:
        return IPAddress(bytes: (0..<4).map { byte(address4 + $0) })
      case AF_INET6:
        var bytes = (0..<16).map { byte(address6 + $0) }
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 {
          bytes[2] = 0
          bytes[3] = 0
        }
        return IPAddress(bytes: bytes)
      default:
        return nil
      }
    }
  }
}
