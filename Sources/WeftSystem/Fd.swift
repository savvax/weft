import Darwin
import WeftCore
import WeftEngine
import WeftShared

/// The one place that touches descriptors: socket creation and options, interface binding,
/// address conversion and the `errno` -> `DialFailure` table. Each function is one syscall whose failure
/// becomes `SocketError.system`; nothing here retries, logs or decides, and nothing closes a descriptor
/// except `close` - callers call it only after every DispatchSource on that descriptor has been cancelled.
enum Fd {
  /// One `accept` on a non-blocking listener. Errors read as `.none`: the listener's source fires again.
  enum Accept {
    case none
    case socket(fd: Int32, peer: Endpoint?)
    /// Out of descriptors (EMFILE, ENFILE): the connection stays in the backlog and the listener stays
    /// readable, so accepting again at once would spin.
    case exhausted
  }

  // MARK: Creation and options

  static func streamSocket(family: AddressFamily) throws(SocketError) -> Int32 {
    let fd = socket(family == .v4 ? AF_INET : AF_INET6, SOCK_STREAM, IPPROTO_TCP)
    if fd == -1 { throw failure() }
    return fd
  }

  /// UDP, or the unprivileged echo socket of macOS: `SOCK_DGRAM` with `IPPROTO_ICMP` / `IPPROTO_ICMPV6`.
  static func datagramSocket(_ kind: DatagramKind, family: AddressFamily) throws(SocketError) -> Int32 {
    let proto: Int32 =
      switch kind {
      case .udp: IPPROTO_UDP
      case .icmpEcho: family == .v4 ? IPPROTO_ICMP : IPPROTO_ICMPV6
      }
    let fd = socket(family == .v4 ? AF_INET : AF_INET6, SOCK_DGRAM, proto)
    if fd == -1 { throw failure() }
    return fd
  }

  /// The routing socket, which reports every change of the table to all listeners, root or not.
  static func routeSocket() throws(SocketError) -> Int32 {
    let fd = socket(PF_ROUTE, SOCK_RAW, AF_UNSPEC)
    if fd == -1 { throw failure() }
    do {
      try setNonBlocking(fd)
      return fd
    } catch {
      close(fd)
      throw error
    }
  }

  static func setNonBlocking(_ fd: Int32) throws(SocketError) {
    let flags = fcntl(fd, F_GETFL)
    if flags == -1 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) == -1 { throw failure() }
  }

  static func setReuseAddress(_ fd: Int32) throws(SocketError) {
    try setOption(fd, SOL_SOCKET, SO_REUSEADDR, 1)
  }

  static func setNoSigPipe(_ fd: Int32) throws(SocketError) {
    try setOption(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
  }

  static func setNoDelay(_ fd: Int32) throws(SocketError) {
    try setOption(fd, IPPROTO_TCP, TCP_NODELAY, 1)
  }

  /// Everything an accepted socket needs before its first use: non-blocking, no SIGPIPE, no Nagle.
  static func setAcceptedOptions(_ fd: Int32) throws(SocketError) {
    try setNonBlocking(fd)
    try setNoSigPipe(fd)
    try setNoDelay(fd)
  }

  /// TCP keep-alive probes start after `idle` without traffic, rounded up to whole seconds.
  static func setKeepAlive(_ fd: Int32, idle: Duration) throws(SocketError) {
    let parts = idle.components
    try setOption(fd, SOL_SOCKET, SO_KEEPALIVE, 1)
    try setOption(fd, IPPROTO_TCP, TCP_KEEPALIVE, Int32(clamping: parts.seconds + (parts.attoseconds > 0 ? 1 : 0)))
  }

  /// Makes the coming `close` send RST instead of FIN.
  static func setAbortOnClose(_ fd: Int32) throws(SocketError) {
    var value = linger(l_onoff: 1, l_linger: 0)
    if setsockopt(fd, SOL_SOCKET, SO_LINGER, &value, socklen_t(MemoryLayout<linger>.size)) == -1 { throw failure() }
  }

  /// Outgoing packets leave through interface `index`; must be set before `connect`.
  static func bindInterface(_ fd: Int32, family: AddressFamily, index: UInt32) throws(SocketError) {
    switch family {
    case .v4: try setOption(fd, IPPROTO_IP, IP_BOUND_IF, Int32(bitPattern: index))
    case .v6: try setOption(fd, IPPROTO_IPV6, IPV6_BOUND_IF, Int32(bitPattern: index))
    }
  }

  private static func setOption(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32) throws(SocketError) {
    var value = value
    if setsockopt(fd, level, name, &value, socklen_t(MemoryLayout<Int32>.size)) == -1 { throw failure() }
  }

  // MARK: Names and connections

  /// Binds to `endpoint`; port 0 picks a free port.
  static func bind(_ fd: Int32, to endpoint: Endpoint) throws(SocketError) {
    if withAddress(endpoint, { Darwin.bind(fd, $0, $1) }) == -1 { throw failure() }
  }

  static func listen(_ fd: Int32) throws(SocketError) {
    if Darwin.listen(fd, SOMAXCONN) == -1 { throw failure() }
  }

  /// Non-blocking `connect`: true while the handshake runs (EINPROGRESS), false when it is already complete.
  static func connect(_ fd: Int32, to endpoint: Endpoint) throws(SocketError) -> Bool {
    let result = withAddress(endpoint, { Darwin.connect(fd, $0, $1) })
    if result == 0 { return false }
    if errno == EINPROGRESS { return true }
    throw failure()
  }

  /// The pending socket error (SO_ERROR); reading it clears it. Non-zero when the read itself fails.
  static func pendingError(_ fd: Int32) -> Int32 {
    var value: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    return getsockopt(fd, SOL_SOCKET, SO_ERROR, &value, &length) == 0 ? value : errno
  }

  static func accept(from listener: Int32) -> Accept {
    var storage = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let fd = withUnsafeMutablePointer(to: &storage) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(listener, $0, &length) }
    }
    if fd == -1 { return errno == EMFILE || errno == ENFILE ? .exhausted : .none }
    return .socket(fd: fd, peer: endpoint(storage))
  }

  /// Local address and port of a bound socket (getsockname).
  static func localEndpoint(_ fd: Int32) throws(SocketError) -> Endpoint {
    var storage = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let result = withUnsafeMutablePointer(to: &storage) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    if result == -1 { throw failure() }
    guard let endpoint = endpoint(storage) else { throw SocketError.system(errno: EAFNOSUPPORT) }
    return endpoint
  }

  static func close(_ fd: Int32) { _ = Darwin.close(fd) }

  // MARK: Datagrams

  /// One `sendto`: the count, or -1 with `errno` as the syscall left it.
  static func sendto(_ fd: Int32, _ bytes: ArraySlice<UInt8>, to endpoint: Endpoint) -> Int {
    withAddress(endpoint) { address, length in
      bytes.withUnsafeBufferPointer { buffer -> Int in
        Darwin.sendto(fd, buffer.baseAddress, buffer.count, 0, address, length)
      }
    }
  }

  /// A routing `sysctl` list (`NET_RT_*`): the size, then the data into a buffer an eighth larger, since the
  /// table can grow in between under traffic (cloned host routes); up to four tries on `ENOMEM`. Nil when it
  /// cannot be read, so a caller keeps what it had instead of taking an empty table for the truth.
  static func routingList(_ mib: [Int32]) -> [UInt8]? {
    var mib = mib
    for _ in 0..<4 {
      var size = 0
      guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return nil }
      size += size / 8 + 1024
      var bytes = [UInt8](repeating: 0, count: size)
      if sysctl(&mib, u_int(mib.count), &bytes, &size, nil, 0) == 0 { return Array(bytes[0..<size]) }
      if errno != ENOMEM { return nil }
    }
    return nil
  }

  /// `send` on a connected socket.
  static func send(_ fd: Int32, _ bytes: ArraySlice<UInt8>) -> Int {
    bytes.withUnsafeBufferPointer { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
  }

  /// Dissolves a datagram socket's association. The kernel answers EAFNOSUPPORT or EINVAL, as it cannot
  /// connect to AF_UNSPEC, but disconnects first; the result is ignored.
  static func disconnect(_ fd: Int32) {
    var address = sockaddr()
    address.sa_len = UInt8(MemoryLayout<sockaddr>.size)
    address.sa_family = sa_family_t(AF_UNSPEC)
    _ = Darwin.connect(fd, &address, socklen_t(MemoryLayout<sockaddr>.size))
  }

  /// One `recvfrom`: the count (-1 with `errno` as the syscall left it) and the sender, for our families.
  static func recvfrom(_ fd: Int32, into buffer: inout [UInt8]) -> (count: Int, from: Endpoint?) {
    var storage = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let count = buffer.withUnsafeMutableBytes { bytes in
      withUnsafeMutablePointer(to: &storage) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &length)
        }
      }
    }
    return (count, count < 0 ? nil : endpoint(storage))
  }

  // MARK: Addresses

  /// `endpoint` in the layout of its family; the rest of the storage stays zero.
  static func storage(for endpoint: Endpoint) -> sockaddr_storage {
    var storage = sockaddr_storage()
    switch endpoint.address {
    case .v4(let ip):
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = endpoint.port.bigEndian
      address.sin_addr = in_addr(s_addr: ip.bigEndian)
      memcpy(&storage, &address, MemoryLayout<sockaddr_in>.size)
    case .v6(let ip):
      var address = sockaddr_in6()
      address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      address.sin6_family = sa_family_t(AF_INET6)
      address.sin6_port = endpoint.port.bigEndian
      var bytes = ip.bigEndian
      memcpy(&address.sin6_addr, &bytes, MemoryLayout<UInt128>.size)
      memcpy(&storage, &address, MemoryLayout<sockaddr_in6>.size)
    }
    return storage
  }

  /// The endpoint stored in `storage`; nil for any other family.
  static func endpoint(_ storage: sockaddr_storage) -> Endpoint? {
    switch Int32(storage.ss_family) {
    case AF_INET:
      let address = withUnsafeBytes(of: storage) { $0.loadUnaligned(as: sockaddr_in.self) }
      return Endpoint(.v4(UInt32(bigEndian: address.sin_addr.s_addr)), UInt16(bigEndian: address.sin_port))
    case AF_INET6:
      let address = withUnsafeBytes(of: storage) { $0.loadUnaligned(as: sockaddr_in6.self) }
      let bytes = withUnsafeBytes(of: address.sin6_addr) { $0.loadUnaligned(as: UInt128.self) }
      return Endpoint(.v6(UInt128(bigEndian: bytes)), UInt16(bigEndian: address.sin6_port))
    default:
      return nil
    }
  }

  private static func withAddress<Result>(
    _ endpoint: Endpoint, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
  ) -> Result {
    var storage = storage(for: endpoint)
    let length = socklen_t(
      endpoint.address.family == .v4 ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
    return withUnsafePointer(to: &storage) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
    }
  }

  // MARK: Errors

  /// errno of a failed dial -> what the engine does next. Anything unknown counts as a link
  /// failure, which is retried elsewhere once: the safe guess.
  static func dialFailure(_ error: SocketError) -> DialFailure {
    switch error {
    case .system(let errno): dialFailure(errno)
    }
  }

  static func dialFailure(_ errno: Int32) -> DialFailure {
    switch errno {
    case ECONNREFUSED: .refused
    case EHOSTUNREACH: .unreachable(.host)
    case ETIMEDOUT: .timeout
    // ENETDOWN, ENETUNREACH, EADDRNOTAVAIL, EHOSTDOWN, ENXIO and everything else.
    default: .linkDown
    }
  }

  private static func failure() -> SocketError { .system(errno: errno) }
}
