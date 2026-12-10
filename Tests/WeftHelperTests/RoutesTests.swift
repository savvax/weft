import Darwin
import Testing
import WeftShared

@testable import weft_helper

private let headerSize = MemoryLayout<rt_msghdr>.size
private let gatewaySize = MemoryLayout<sockaddr_dl>.size

private func header(_ bytes: [UInt8]) -> rt_msghdr {
  bytes.withUnsafeBytes { $0.loadUnaligned(as: rt_msghdr.self) }
}

private func uint16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
  UInt16(bytes.first ?? 0) | UInt16(bytes.last ?? 0) << 8
}

@Test func ipv4MessageLayout() {
  let bytes = Routes.message(add: true, destination: CIDR(.v4(0x0800_0000), prefix: 8), interface: 7)
  #expect(headerSize == 92 && gatewaySize == 20)
  #expect(bytes.count == headerSize + 16 + 16 + gatewaySize)
  let parsed = header(bytes)
  #expect(parsed.rtm_msglen == UInt16(bytes.count))
  #expect(parsed.rtm_version == UInt8(RTM_VERSION))
  #expect(parsed.rtm_type == UInt8(RTM_ADD))
  #expect(parsed.rtm_flags == RTF_UP | RTF_STATIC)  // no RTF_GATEWAY, as `route add -interface`
  #expect(parsed.rtm_addrs == RTA_DST | RTA_NETMASK | RTA_GATEWAY)
  // sockaddr_in: len, family, port, address.
  let destination = headerSize
  #expect(bytes[destination] == 16)
  #expect(Int32(bytes[destination + 1]) == AF_INET)
  #expect(Array(bytes[(destination + 4)..<(destination + 8)]) == [8, 0, 0, 0])
  // Kernel order (RTA bits): destination, gateway, netmask - found on a real Mac with `route -n monitor`.
  let gateway = destination + 16
  let netmask = gateway + 20
  #expect(bytes[netmask] == 16)
  #expect(Int32(bytes[netmask + 1]) == AF_INET)
  #expect(Array(bytes[(netmask + 4)..<(netmask + 8)]) == [255, 0, 0, 0])
  // sockaddr_dl: len, family, index (host order), then zeros.
  #expect(bytes[gateway] == 20)
  #expect(Int32(bytes[gateway + 1]) == AF_LINK)
  #expect(uint16(bytes[(gateway + 2)...(gateway + 4)]) == 7)
  #expect(bytes[(gateway + 4)..<netmask].allSatisfy { $0 == 0 })
  #expect([destination, netmask, gateway].allSatisfy { $0 % 4 == 0 })
}

@Test func deleteDiffersFromAddOnlyInType() {
  let route = CIDR(.v4(0x0800_0000), prefix: 8)
  let add = Routes.message(add: true, destination: route, interface: 7)
  let delete = Routes.message(add: false, destination: route, interface: 7)
  #expect(delete.count == add.count)
  #expect(delete[3] == UInt8(RTM_DELETE))
  #expect(Array(delete[4...]) == Array(add[4...]))
}

private func destination(_ message: [UInt8]) throws -> IPAddress {
  let family = Int32(message[headerSize + 1])
  let start = headerSize + (family == AF_INET ? 4 : 8)
  return try #require(IPAddress(bytes: message[start..<(start + (family == AF_INET ? 4 : 16))]))
}

@Test func aFailedAddTakesBackWhatWentIn() throws {
  let routes = CaptureRoutes.routes(.v6)
  var messages: [[UInt8]] = []
  func write(_ fd: Int32, _ message: [UInt8]) -> Int32 {
    messages.append(message)
    return message[3] == UInt8(RTM_ADD) && messages.count == 2 ? EINVAL : 0
  }
  #expect(!Routes.set(0, routes, add: true, interface: 3, through: write))
  #expect(messages.map { $0[3] } == [UInt8(RTM_ADD), UInt8(RTM_ADD), UInt8(RTM_DELETE)])
  #expect(try messages.map(destination) == [routes[0].address, routes[1].address, routes[0].address])
  // Bug 9: `EEXIST` on a capture route means a foreign route keeps that prefix, so the add fails; nothing
  // was installed, so nothing is taken back. Any other failure of a delete is a failure.
  var foreign: [[UInt8]] = []
  #expect(
    !Routes.set(
      0, routes, add: true, interface: 3,
      through: { _, message in
        foreign.append(message)
        return EEXIST
      }))
  #expect(foreign.map { $0[3] } == [UInt8(RTM_ADD)])
  // The adapter's own two network routes are the exception: the kernel adds them with the address.
  var networks: [[UInt8]] = []
  #expect(
    Routes.set(
      0, routes, add: true, interface: 3, toleratesExisting: true,
      through: { _, message in
        networks.append(message)
        return EEXIST
      }))
  #expect(networks.map { $0[3] } == [UInt8(RTM_ADD), UInt8(RTM_ADD)])
  #expect(messages.count == 3)
  #expect(!Routes.set(0, routes, add: false, interface: 3, through: { _, _ in EPERM }))
}

@Test func ipv6MessageLayout() {
  let bytes = Routes.message(add: true, destination: CIDR(.v6(0x2000 << 112), prefix: 4), interface: 9)
  #expect(bytes.count == headerSize + 28 + 28 + gatewaySize)
  #expect(header(bytes).rtm_msglen == UInt16(bytes.count))
  // sockaddr_in6: len, family, port, flowinfo, address (16), scope.
  let destination = headerSize
  #expect(bytes[destination] == 28)
  #expect(Int32(bytes[destination + 1]) == AF_INET6)
  #expect(bytes[destination + 8] == 0x20)
  #expect(bytes[(destination + 9)...(destination + 24)].allSatisfy { $0 == 0 })
  let gateway = destination + 28
  let netmask = gateway + 20
  #expect(bytes[netmask] == 28)
  #expect(Int32(bytes[netmask + 1]) == AF_INET6)
  #expect(bytes[netmask + 8] == 0xf0)
  #expect(bytes[(netmask + 9)...(netmask + 24)].allSatisfy { $0 == 0 })
  #expect(bytes[gateway] == 20)
  #expect(Int32(bytes[gateway + 1]) == AF_LINK)
  #expect(uint16(bytes[(gateway + 2)...(gateway + 4)]) == 9)
  #expect([destination, netmask, gateway].allSatisfy { $0 % 4 == 0 })
}

@Test func everyCaptureRouteGetsAWellFormedMessage() {
  #expect(CaptureRoutes.routes(.v4).count == 118)
  #expect(CaptureRoutes.routes(.v6).count == 2)
  for family in AddressFamily.allCases {
    let width = family == .v4 ? 16 : 28
    let address = family == .v4 ? 4 : 8
    for route in CaptureRoutes.routes(family) {
      let bytes = Routes.message(add: true, destination: route, interface: 3)
      #expect(bytes.count == headerSize + 2 * width + gatewaySize)
      let mask = Routes.netmask(route.prefix, family: family).bytes
      let start = headerSize + width + gatewaySize + address  // destination, gateway, netmask
      #expect(Array(bytes[start..<(start + mask.count)]) == mask)
    }
  }
}

@Test func netmaskFromPrefix() {
  #expect(Routes.netmask(18, family: .v4) == .v4(0xFFFF_C000))
  #expect(Routes.netmask(0, family: .v4) == .v4(0))
  #expect(Routes.netmask(8, family: .v4) == .v4(0xFF00_0000))
  #expect(Routes.netmask(32, family: .v4) == .v4(0xFFFF_FFFF))
  #expect(Routes.netmask(64, family: .v6) == .v6(UInt128(UInt64.max) << 64))
  #expect(Routes.netmask(4, family: .v6) == .v6(UInt128(0xf0) << 120))
  #expect(Routes.netmask(0, family: .v6) == .v6(0))
  #expect(Routes.netmask(128, family: .v6) == .v6(UInt128.max))
}

@Test func sockaddrBytesAreNetworkOrder() {
  #expect(Routes.address(.v4(0x0A01_0203)) == [16, 2, 0, 0, 10, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0])
  let v6 = Routes.address(.v6(1))
  #expect(v6.count == 28)
  #expect(Array(v6[0..<8]) == [28, 30, 0, 0, 0, 0, 0, 0])
  #expect(v6[23] == 1 && v6[24...].allSatisfy { $0 == 0 })
}
