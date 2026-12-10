import Darwin
import Testing
import WeftShared

@testable import weft_helper

/// The adapter's networks avoid existing routes at least as specific as themselves.
@Suite struct TunRoutesTests {
  let candidates = TunAddressPlan.candidates

  @Test func specificRouteTakesTheCandidateLessSpecificDoesNot() {
    #expect(Tun.plan(avoiding: [], routes: [CIDR("0.0.0.0/0")!, CIDR("128.0.0.0/1")!]) == 0)
    #expect(Tun.plan(avoiding: [], routes: [CIDR("198.18.0.0/15")!]) == 0)
    #expect(Tun.plan(avoiding: [], routes: [CIDR("198.18.0.0/24")!]) == 1)
    #expect(Tun.plan(avoiding: [], routes: [candidates[0].network6]) == 1)
  }

  /// One synthetic message: a 12-byte header (length, then the addrs mask at 4), a destination and a
  /// shortened netmask.
  @Test func prefixesReadDestinationAndShortNetmask() {
    var message: [UInt8] =
      [0, 0, 0, 0] + withUnsafeBytes(of: Int32(RTA_DST | RTA_NETMASK)) { Array($0) } + [0, 0, 0, 0]
    message += [16, UInt8(AF_INET), 0, 0, 198, 18, 1, 0] + [UInt8](repeating: 0, count: 8)  // sockaddr_in
    message += [7, 0, 0, 0, 255, 255, 255, 0]  // netmask, sa_len 7: /24
    withUnsafeBytes(of: UInt16(message.count)) { message.replaceSubrange(0..<2, with: $0) }
    #expect(Tun.prefixes(message, RTAX_DST) { _ in (12, 4) } == [CIDR("198.18.1.0/24")!])
    #expect(Tun.prefixes(Array(message.prefix(20)), RTAX_DST) { _ in (12, 4) }.isEmpty)  // cut off
  }

  /// A review finding: the real interface list was read with one header size for every message, and the
  /// walk stopped at the first address. This Mac's own list must yield at least the loopback network.
  @Test func realInterfaceListYieldsTheLoopbackNetwork() {
    #expect(Tun.interfacePrefixes().contains(CIDR("127.0.0.0/8")!))
  }
}
