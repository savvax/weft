import Darwin
import Dispatch
import WeftCore
import WeftEngine
import WeftShared

/// `RoutesPort` over `sysctl(NET_RT_DUMP)` and a `PF_ROUTE` socket. The socket
/// only says that the table changed: its messages are drained unread and `onChange` runs once per
/// notification, on the engine queue; the engine then takes a new `snapshot`, which reads the kernel table
/// afresh, in kernel order. The socket lives as long as the port and closes with it. Without one (the kernel
/// refused it) there are no notifications and `snapshot` still works.
@EngineActor public final class RouteSocket: RoutesPort {
  public var onChange: (@EngineActor () -> Void)?

  /// -1 without a notification socket.
  let fd: Int32
  private var source: DispatchSourceRead?
  /// The last table read, for when the next read fails.
  private var last = RoutingTable([])

  public init() {
    if let fd = try? Fd.routeSocket() {
      self.fd = fd
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      // Weak: the source must not keep the port alive; releasing the port cancels it, which closes `fd`.
      source.setEventHandler { [weak self] in EngineActor.assumeIsolated { self?.drain() } }
      source.setCancelHandler { Fd.close(fd) }
      source.resume()
      self.source = source
    } else {
      fd = -1
    }
  }

  deinit { source?.cancel() }  // its cancel handler closes the socket

  public func snapshot() -> RoutingTable {
    // A table that cannot be read is not an empty one: without routes the engine would drop its capture.
    guard let messages = Fd.routingList([CTL_NET, PF_ROUTE, 0, 0, NET_RT_DUMP, 0]) else { return last }
    // One `if_indextoname` (a whole `getifaddrs`) per interface, not per route: under load the table was read
    // many times a second and this was most of the engine's own time on a real Mac.
    var names: [UInt32: String?] = [:]
    last = RoutingTable(
      RouteMessages.parse(messages) { index in
        if let known = names[index] { return known }
        let name = Self.interfaceName(index)
        names[index] = name
        return name
      })
    return last
  }

  /// Every pending message is read; `onChange` runs once if any of them can change the table the engine
  /// sees. Traffic makes a stream of others (cloned host routes, ARP entries, lookups that missed), which
  /// `RouteMessages` drops anyway; re-reading the table for each of them took a third of a core on a real Mac.
  private func drain() {
    var buffer = [UInt8](repeating: 0, count: 2048)
    var changed = false
    while true {
      let count = recv(fd, &buffer, buffer.count, 0)
      guard count > 0 else { break }
      if !changed { changed = Self.matters(buffer, count: count) }
    }
    if changed { onChange?() }
  }

  /// Whether one routing message can change the engine's table. Unknown or short messages count, to be safe.
  nonisolated static func matters(_ message: [UInt8], count: Int) -> Bool {
    guard count >= MemoryLayout<rt_msghdr>.size else { return true }
    let type = Int32(message[3])
    if [RTM_MISS, RTM_GET, RTM_RESOLVE, RTM_LOSING].contains(type) { return false }
    guard [RTM_ADD, RTM_DELETE, RTM_CHANGE].contains(type) else { return true }
    let flags = message.withUnsafeBytes {
      $0.loadUnaligned(fromByteOffset: MemoryLayout<rt_msghdr>.offset(of: \.rtm_flags) ?? 8, as: Int32.self)
    }
    return flags & (RTF_WASCLONED | RTF_LLINFO) == 0
  }

  private static func interfaceName(_ index: UInt32) -> String? {
    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
    guard if_indextoname(index, &name) != nil else { return nil }
    return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }
}
