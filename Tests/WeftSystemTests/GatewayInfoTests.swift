import Darwin
import Testing
import WeftCore
import WeftShared

@testable import WeftSystem

/// `GatewayInfo`: the ARP message walk and the MAC format, on synthetic bytes (the kernel may show no
/// ARP entries to an unprivileged process, so the real table cannot be asserted).
@Suite struct GatewayInfoTests {
  static let mac: [UInt8] = [0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x0f]
  static let gateway = IPAddress.v4(0xC0A8_0101)

  /// `sockaddr_dl` for `en0`: len, AF_LINK, index, type, name length 3, address length 6, selector 0.
  static func linkLayer(index: UInt16, name: [UInt8] = Array("en0".utf8), mac: [UInt8]) -> [UInt8] {
    [20, 18, UInt8(index & 0xff), UInt8(index >> 8), 6, UInt8(name.count), UInt8(mac.count), 0] + name + mac
      + [UInt8](repeating: 0, count: 12 - name.count - mac.count)
  }

  /// One `NET_RT_FLAGS` message: header, IPv4 destination, link-layer gateway.
  static func arpMessage(index: UInt16, address: IPAddress, mac: [UInt8]) -> [UInt8] {
    var header = rt_msghdr()
    header.rtm_version = UInt8(RTM_VERSION)
    header.rtm_type = UInt8(RTM_ADD)
    header.rtm_index = index
    header.rtm_flags = RTF_LLINFO
    header.rtm_addrs = RTA_DST | RTA_GATEWAY
    let destination = [16, 2, 0, 0] + address.bytes + [UInt8](repeating: 0, count: 8)
    let gateway = linkLayer(index: index, mac: mac)
    header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + destination.count + gateway.count)
    return withUnsafeBytes(of: header) { Array($0) } + destination + gateway
  }

  @Test func macIsLowercaseHexWithColons() {
    let sdl = Self.linkLayer(index: 14, mac: Self.mac)
    #expect(GatewayInfo.macAddress(sdl[...]) == "aa:bb:cc:dd:ee:0f")
    // The same sockaddr_dl as a slice that starts elsewhere, as inside a routing message.
    #expect(GatewayInfo.macAddress(([0, 0, 0, 0] + sdl)[4...]) == "aa:bb:cc:dd:ee:0f")
    // Without an address, with the address cut by `sdl_len`, or with an empty buffer: nil.
    #expect(GatewayInfo.macAddress(Self.linkLayer(index: 14, mac: [])[...]) == nil)
    var short = Self.linkLayer(index: 14, mac: Self.mac)
    short[0] = 13
    #expect(GatewayInfo.macAddress(short[...]) == nil)
    #expect(GatewayInfo.macAddress([UInt8]()[...]) == nil)
  }

  @Test func parseKeepsTheEntriesByInterface() {
    let message = Self.arpMessage(index: 14, address: Self.gateway, mac: Self.mac)
    let other = Self.arpMessage(index: 15, address: Self.gateway, mac: [1, 2, 3, 4, 5, 6])
    #expect(
      GatewayInfo.parse(message + other)
        == [14: [Self.gateway: "aa:bb:cc:dd:ee:0f"], 15: [Self.gateway: "01:02:03:04:05:06"]])
    // Truncated or lying messages stop the walk without a trap.
    #expect(GatewayInfo.parse(Array(message.prefix(30))).isEmpty)
    var lying = message
    lying[1] = 200
    #expect(GatewayInfo.parse(lying).isEmpty)
    #expect(GatewayInfo.parse([]).isEmpty)
  }

  @Test func kernelTableIsWellFormedOrEmpty() {
    // Whatever the kernel shows an unprivileged process, every MAC is lowercase hex with colons.
    for entries in GatewayInfo.arpTable().values {
      for mac in entries.values { #expect(mac == mac.lowercased() && mac.count == 17) }
    }
  }
}
