import Darwin
import Testing
import WeftCore
import WeftShared

@testable import WeftSystem

/// A routing message under construction: `rt_msghdr` fields at their real offsets, then sockaddrs in the
/// order of `rtm_addrs`, each padded to 4 bytes, as `NET_RT_DUMP` returns them.
struct RouteMessageBuilder {
  private(set) var bytes: [UInt8]

  init(flags: Int32, addrs: Int32, index: UInt16 = 1) {
    bytes = [UInt8](repeating: 0, count: MemoryLayout<rt_msghdr>.size)
    write(\.rtm_version, UInt8(RTM_VERSION))
    write(\.rtm_type, UInt8(RTM_ADD))
    write(\.rtm_flags, flags)
    write(\.rtm_addrs, addrs)
    write(\.rtm_index, index)
  }

  /// The finished message: `rtm_msglen` set, as the kernel does, to the whole length.
  func finish() -> [UInt8] {
    var finished = bytes
    let offset = MemoryLayout<rt_msghdr>.offset(of: \.rtm_msglen) ?? 0
    withUnsafeBytes(of: UInt16(bytes.count)) { finished.replaceSubrange(offset..<offset + $0.count, with: $0) }
    return finished
  }

  mutating func write<Field>(_ field: KeyPath<rt_msghdr, Field>, _ value: Field) {
    let offset = MemoryLayout<rt_msghdr>.offset(of: field) ?? 0
    withUnsafeBytes(of: value) { bytes.replaceSubrange(offset..<offset + $0.count, with: $0) }
  }

  /// Appends a sockaddr: `sa_len`, `sa_family`, then `payload`, zero-padded to a multiple of 4 bytes.
  /// `sa_len` is `2 + payload.count` unless `length` is given: the kernel shortens netmasks that way.
  mutating func sockaddr(family: UInt8 = 0, _ payload: [UInt8], length: UInt8? = nil) {
    let saLen = Int(length ?? UInt8(2 + payload.count))
    var sa = [UInt8(saLen), family] + payload.prefix(max(saLen - 2, 0))
    sa += [UInt8](repeating: 0, count: max(4, (saLen + 3) & ~3) - sa.count)
    bytes += sa
  }

  /// An IPv4 (`sockaddr_in`, 8 bytes) or IPv6 (`sockaddr_in6`, 28 bytes) address.
  mutating func address(_ address: IPAddress) {
    switch address.family {
    case .v4: sockaddr(family: UInt8(AF_INET), [0, 0] + address.bytes)
    case .v6: sockaddr(family: UInt8(AF_INET6), [0, 0, 0, 0, 0, 0] + address.bytes)
    }
  }

  /// A netmask of `prefix` one bits in the family's layout; the kernel writes `sa_family` 0 for netmasks.
  mutating func netmask(_ prefix: UInt8, _ family: AddressFamily, length: UInt8? = nil) {
    let width = family == .v4 ? 4 : 16
    var mask = [UInt8](repeating: 0, count: width)
    for i in 0..<width {
      let ones = min(max(Int(prefix) - i * 8, 0), 8)
      mask[i] = ones == 0 ? 0 : ~UInt8(0) << (8 - ones)
    }
    sockaddr((family == .v4 ? [0, 0] : [0, 0, 0, 0, 0, 0]) + mask, length: length)
  }

  /// An `AF_LINK` gateway (`sockaddr_dl`, 20 bytes): the interface itself is the next hop.
  mutating func linkGateway() {
    sockaddr(family: UInt8(AF_LINK), [1, 0, 0, 4, 6, 0] + [UInt8](repeating: 0, count: 8))
  }
}

/// `RouteMessages.parse` on synthetic routing messages.
@Suite struct RouteMessagesTests {
  private let lo0 = { (index: UInt32) -> String? in index == 1 ? "lo0" : nil }
  private let onLo0 = InterfaceID("lo0", index: 1)

  private func parse(_ message: RouteMessageBuilder) -> [Route] {
    RouteMessages.parse(message.finish(), interfaceName: lo0)
  }

  private func route(_ destination: CIDR, gateway: IPAddress? = nil, scoped: Bool = false) -> Route {
    Route(destination: destination, gateway: gateway, interface: onLo0, isScoped: scoped)
  }

  @Test func defaultRouteWithGateway() {
    // The zero netmask of a default route comes as a 4-byte nothing, as 8 zero bytes, or not at all.
    for shape in 0...2 {
      var m = RouteMessageBuilder(
        flags: RTF_UP | RTF_GATEWAY, addrs: RTA_DST | RTA_GATEWAY | (shape == 2 ? 0 : RTA_NETMASK))
      m.address(.v4(0))
      m.address(.v4(0xC0A8_0101))
      if shape == 0 { m.netmask(0, .v4, length: 0) }
      if shape == 1 { m.netmask(0, .v4) }
      #expect(parse(m) == [route(CIDR(.v4(0), prefix: 0), gateway: .v4(0xC0A8_0101))])
    }
  }

  @Test func networkRouteThroughTheInterface() {
    var m = RouteMessageBuilder(flags: RTF_UP | RTF_CLONING, addrs: RTA_DST | RTA_GATEWAY | RTA_NETMASK)
    m.address(.v4(0xC0A8_0100))
    m.linkGateway()
    m.netmask(24, .v4)
    #expect(parse(m) == [route(CIDR(.v4(0xC0A8_0100), prefix: 24))])
  }

  @Test func scopedDefaultWithLinkLocalGateway() {
    // The gateway fe80::1%lo0 arrives as fe80:1::1: the kernel embeds the interface index in bytes 2-3.
    var m = RouteMessageBuilder(flags: RTF_UP | RTF_GATEWAY | RTF_IFSCOPE, addrs: RTA_DST | RTA_GATEWAY)
    m.address(.v6(0))
    m.address(.v6(UInt128(0xFE80_0001) << 96 | 1))
    let gateway = IPAddress.v6(UInt128(0xFE80) << 112 | 1)
    #expect(parse(m) == [route(CIDR(.v6(0), prefix: 0), gateway: gateway, scoped: true)])
  }

  @Test func clonedAndNeighbourEntriesAreSkipped() {
    var cloned = RouteMessageBuilder(flags: RTF_UP | RTF_HOST | RTF_WASCLONED, addrs: RTA_DST)
    cloned.address(.v4(0x0808_0808))
    var neighbour = RouteMessageBuilder(flags: RTF_UP | RTF_HOST | RTF_LLINFO, addrs: RTA_DST | RTA_GATEWAY)
    neighbour.address(.v4(0xC0A8_0105))
    neighbour.linkGateway()
    var down = RouteMessageBuilder(flags: RTF_GATEWAY, addrs: RTA_DST)
    down.address(.v4(0))
    #expect(parse(cloned).isEmpty)
    #expect(parse(neighbour).isEmpty)
    #expect(parse(down).isEmpty)
  }

  @Test func truncatedNetmask() {
    // sa_len 5 keeps one address byte (ff): the missing bytes are zero, so the mask is /8.
    var short = RouteMessageBuilder(flags: RTF_UP, addrs: RTA_DST | RTA_NETMASK)
    short.address(.v4(0x0A00_0000))
    short.netmask(8, .v4, length: 5)
    #expect(parse(short) == [route(CIDR(.v4(0x0A00_0000), prefix: 8))])
    // sa_len 16 keeps 8 of the 16 address bytes: /64.
    var v6 = RouteMessageBuilder(flags: RTF_UP, addrs: RTA_DST | RTA_NETMASK)
    v6.address(.v6(UInt128(0x2001_0DB8) << 96))
    v6.netmask(64, .v6, length: 16)
    #expect(parse(v6) == [route(CIDR(.v6(UInt128(0x2001_0DB8) << 96), prefix: 64))])
  }

  @Test func unbyteAlignedNetmask() {
    // Bits inside a byte count too: /20 is ff ff f0 00 and a /10 IPv6 mask is ff c0 followed by zeros.
    var v4 = RouteMessageBuilder(flags: RTF_UP, addrs: RTA_DST | RTA_NETMASK)
    v4.address(.v4(0xC0A8_1400))
    v4.netmask(20, .v4)
    #expect(parse(v4) == [route(CIDR(.v4(0xC0A8_1000), prefix: 20))])
    var v6 = RouteMessageBuilder(flags: RTF_UP, addrs: RTA_DST | RTA_NETMASK)
    v6.address(.v6(UInt128(0x2001_0DB8) << 96 | 1 << 70))
    v6.netmask(10, .v6)
    #expect(parse(v6) == [route(CIDR(.v6(UInt128(0x2000) << 112), prefix: 10))])
  }

  @Test func hostRouteWithoutNetmask() {
    var v4 = RouteMessageBuilder(flags: RTF_UP | RTF_HOST, addrs: RTA_DST)
    v4.address(.v4(0x0808_0808))
    var v6 = RouteMessageBuilder(flags: RTF_UP | RTF_HOST, addrs: RTA_DST)
    v6.address(.v6(1))
    #expect(parse(v4) == [route(CIDR(.v4(0x0808_0808), prefix: 32))])
    #expect(parse(v6) == [route(CIDR(.v6(1), prefix: 128))])
  }

  @Test func networkRouteWithoutNetmaskIsSkipped() {
    var m = RouteMessageBuilder(flags: RTF_UP, addrs: RTA_DST)
    m.address(.v4(0x0A01_0203))
    #expect(parse(m).isEmpty)
  }

  @Test func unknownInterfaceIsSkipped() {
    var m = RouteMessageBuilder(flags: RTF_UP | RTF_HOST, addrs: RTA_DST, index: 99)
    m.address(.v4(0x0808_0808))
    #expect(parse(m).isEmpty)
  }

  @Test func kernelOrderIsKept() {
    var first = RouteMessageBuilder(flags: RTF_UP | RTF_GATEWAY, addrs: RTA_DST | RTA_GATEWAY, index: 1)
    first.address(.v4(0))
    first.address(.v4(0xC0A8_0101))
    var second = RouteMessageBuilder(flags: RTF_UP | RTF_GATEWAY, addrs: RTA_DST | RTA_GATEWAY, index: 2)
    second.address(.v6(0))
    second.address(.v6(UInt128(0xFE80) << 112 | 2))
    var both = first.finish()
    both += second.finish()
    let routes = RouteMessages.parse(both) { $0 == 1 ? "lo0" : $0 == 2 ? "en0" : nil }
    #expect(routes.map(\.interface.name) == ["lo0", "en0"])
    #expect(routes.map(\.destination) == [CIDR(.v4(0), prefix: 0), CIDR(.v6(0), prefix: 0)])
  }

  @Test func garbageNeverTraps() {
    let interface = { (_: UInt32) -> String? in "lo0" }
    // An all-zero buffer says rtm_msglen 0: parsing stops.
    #expect(RouteMessages.parse([UInt8](repeating: 0, count: 300), interfaceName: interface).isEmpty)
    #expect(RouteMessages.parse([1, 2, 3], interfaceName: interface).isEmpty)
    // A message that claims less than a header, or more than the buffer holds, ends parsing.
    for length in [UInt16(1), UInt16(60), UInt16(1000)] {
      var m = RouteMessageBuilder(flags: RTF_UP | RTF_HOST, addrs: RTA_DST)
      m.address(.v4(0x0808_0808))
      m.write(\.rtm_msglen, length)
      #expect(RouteMessages.parse(m.bytes, interfaceName: interface).isEmpty)
    }
    // Deterministic noise of every length up to a few headers.
    var seed: UInt64 = 42
    for length in 0...400 {
      var bytes: [UInt8] = []
      for _ in 0..<length {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes.append(UInt8(truncatingIfNeeded: seed >> 33))
      }
      _ = RouteMessages.parse(bytes, interfaceName: interface)
    }
    // A good message followed by a cut-off one: the first survives.
    var m = RouteMessageBuilder(flags: RTF_UP | RTF_HOST, addrs: RTA_DST)
    m.address(.v4(0x0808_0808))
    #expect(RouteMessages.parse(m.finish() + [UInt8](repeating: 0xFF, count: 10), interfaceName: interface).count == 1)
  }
}
