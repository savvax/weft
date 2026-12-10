import Darwin
import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

/// `RouteSocket` against the real routing table of this machine: read-only, no root.
@Suite @EngineActor struct RouteSocketTests {
  @Test func snapshotReadsTheKernelTable() {
    let socket = RouteSocket()
    #expect(socket.fd >= 0, "the kernel refused the routing socket")
    let routes = socket.snapshot().routes
    #expect(!routes.isEmpty)
    #expect(routes.contains { $0.interface.name == "lo0" })
    // Every prefix fits its family and every gateway has the destination's family.
    #expect(routes.allSatisfy { $0.destination.prefix <= $0.destination.address.bitWidth })
    #expect(routes.allSatisfy { $0.gateway.map(\.family) == $0.destination.family || $0.gateway == nil })
    // Neighbour-cache entries (fe80::x%if/128, RTF_LLINFO) are the link-local host routes of the kernel
    // table; none may survive parsing. IPv4 ARP clones (RTF_WASCLONED, also dropped) cannot be told from
    // the kernel's own static /32s by `Route` alone; the synthetic tests cover their flag.
    let linkLocal = CIDR(.v6(UInt128(0xFE80) << 112), prefix: 10)
    #expect(!routes.contains { $0.destination.prefix == 128 && linkLocal.contains($0.destination.address) })
  }

  /// Routes cannot be changed without root, so this only proves the socket opens, takes a handler and is
  /// dropped without a crash.
  @Test func notificationSocketLivesAndDrops() {
    var changes = 0
    do {
      let socket = RouteSocket()
      #expect(socket.fd >= 0, "the kernel refused the routing socket")
      socket.onChange = { changes += 1 }
    }
    #expect(changes == 0)
  }

  /// Regression: the source must not keep the port alive, and releasing the port must close its descriptor
  /// (`weft doctor` drops one per run).
  @Test func releasingTheSocketClosesTheDescriptor() async throws {
    var socket: RouteSocket? = RouteSocket()
    let fd = try #require(socket).fd
    try #require(fd >= 0, "the kernel refused the routing socket")
    let mark = try markSocket(fd)
    weak let released = socket
    socket = nil
    #expect(released == nil)
    // `deinit` cancelled the source; its cancel handler closes the descriptor a few queue turns later.
    try await waitUntil("the descriptor is closed") { !isMarked(fd, mark) }
  }
}

/// Under traffic the kernel sends a stream of messages that cannot change the engine's table; only the
/// others trigger a new snapshot (seen on a real Mac: re-reading for each took a third of a core).
@Suite struct RouteMessageFilterTests {
  func message(_ type: Int32, flags: Int32 = RTF_UP | RTF_STATIC) -> [UInt8] {
    var header = rt_msghdr()
    header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size)
    header.rtm_version = UInt8(RTM_VERSION)
    header.rtm_type = UInt8(type)
    header.rtm_flags = flags
    return withUnsafeBytes(of: header) { Array($0) }
  }

  @Test func trafficMessagesDoNotMatter() {
    for m in [
      message(RTM_MISS), message(RTM_RESOLVE), message(RTM_ADD, flags: RTF_UP | RTF_WASCLONED | RTF_HOST),
      message(RTM_DELETE, flags: RTF_UP | RTF_LLINFO),
    ] {
      #expect(!RouteSocket.matters(m, count: m.count))
    }
  }

  @Test func tableChangesMatter() {
    for m in [
      message(RTM_ADD), message(RTM_DELETE), message(RTM_CHANGE), message(RTM_IFINFO), [UInt8](repeating: 0, count: 4),
    ] {
      #expect(RouteSocket.matters(m, count: m.count))
    }
  }
}
