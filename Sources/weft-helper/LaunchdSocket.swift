import Darwin
import WeftShared

/// launchd mode: the socket launchd made, one client at a time, and a `poll` loop
/// that serves the session and ticks the watchdog. Single-threaded: nothing here can race.
enum LaunchdSocket {
  /// Set by the stop signal handlers: `launchctl bootout` or `kill` must
  /// leave no routes and no state file behind. One store is async-signal-safe; the loop reads it after
  /// every `poll` return, so a stop lands within one tick. The helper's one global: a C handler has no
  /// context to pass anything through.
  nonisolated(unsafe) static var stopRequested = false

  /// The handler for `SIGTERM` (what launchd sends), `SIGINT` and `SIGHUP`: it only notes the signal; the
  /// loop answers it with the session's `stop`.
  static let noteStop: @convention(c) (Int32) -> Void = { _ in LaunchdSocket.stopRequested = true }

  /// The exit status; a healthy helper leaves through `exit(0)` on `.exit`.
  static func serve() -> Int32 {
    for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, noteStop) }
    let routes = Darwin.socket(PF_ROUTE, SOCK_RAW, AF_UNSPEC)
    guard let listener = activate(), routes >= 0 else { return 1 }
    StateFile.recover(routes: routes)
    var session = Session(now: now())
    var clientFD: Int32?
    var buffer = [UInt8]()
    var adapterIndex: UInt32?
    var captured = (v4: false, v6: false)

    /// Only the recorded client, and one session at a time. Every client is checked first,
    /// busy or not, so an unknown process learns nothing.
    func admit(_ fd: Int32) {
      // Read per connection, so a record rewritten by `install` (new code hash) applies without a restart.
      let check = ClientCheck(record: Files.read(Install.Record.path).flatMap(Install.Record.parse))
      let refusal: HelperStatus? = check.accepts(fd) ? (session.isActive ? .busy : nil) : .clientRejected
      if let refusal {
        reply(fd, HelperResponse(status: refusal))
        close(fd)
      } else {
        clientFD = fd
        buffer = []
        session.begin(now: now())
      }
    }

    /// One response; the adapter's descriptor travels as `SCM_RIGHTS` with the answer to `open`.
    func reply(_ fd: Int32, _ response: HelperResponse, descriptor: Int32? = nil) {
      var bytes = response.encoded()
      guard let descriptor else {
        _ = send(fd, bytes, bytes.count, MSG_NOSIGNAL)
        return
      }
      let header = cmsghdr(
        cmsg_len: socklen_t(MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size), cmsg_level: SOL_SOCKET,
        cmsg_type: SCM_RIGHTS)
      var rights: [UInt8] = withUnsafeBytes(of: header) { Array($0) }
      rights += withUnsafeBytes(of: descriptor) { Array($0) }
      bytes.withUnsafeMutableBytes { payload in
        rights.withUnsafeMutableBytes { control in
          var vector = iovec(iov_base: payload.baseAddress, iov_len: payload.count)
          withUnsafeMutablePointer(to: &vector) { vectorPointer in
            var message = msghdr()
            message.msg_iov = vectorPointer
            message.msg_iovlen = 1
            message.msg_control = control.baseAddress
            message.msg_controllen = socklen_t(control.count)
            _ = sendmsg(fd, &message, MSG_NOSIGNAL)
          }
        }
      }
    }

    /// Requests are exactly `requestSize` bytes; EOF or an error ends the session.
    func receive() {
      guard let fd = clientFD else { return }
      var chunk = [UInt8](repeating: 0, count: HelperProtocol.requestSize)
      let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if count <= 0 { return perform(session.disconnect(now: now())) }
      buffer += chunk.prefix(count)
      while buffer.count >= HelperProtocol.requestSize {
        let request = HelperRequest(decoding: Array(buffer.prefix(HelperProtocol.requestSize)))
        buffer.removeFirst(HelperProtocol.requestSize)
        perform(session.request(request, now: now()))
      }
    }

    /// The session's actions in order; the system calls live here. Routes the kernel still holds when
    /// the adapter goes away leave with it, so `.end` only forgets the adapter.
    func perform(_ actions: [Session.Action]) {
      for action in actions {
        switch action {
        case .respond(let response, let descriptor):
          if let fd = clientFD { reply(fd, response, descriptor: descriptor) }
        case .openTun:
          guard let opened = Tun.open(routes: routes) else {
            perform(session.opened(-1, nil, hasV6: false))
            continue
          }
          // A new adapter carries nothing but its own network routes.
          adapterIndex = opened.index
          captured = (v4: false, v6: false)
          _ = Files.write(Array(opened.info.name.utf8), to: StateFile.path, mode: 0o600)
          perform(session.opened(opened.descriptor, opened.info, hasV6: opened.hasV6))
          close(opened.descriptor)  // From here on only the app holds the adapter open
        case .setRoutes(let v4, let v6):
          // Only what differs goes to the kernel; the flags end up as what the kernel holds.
          if let index = adapterIndex {
            if v4 != captured.v4, Routes.set(routes, CaptureRoutes.routes(.v4), add: v4, interface: index) {
              captured.v4 = v4
            }
            if v6 != captured.v6, Routes.set(routes, CaptureRoutes.routes(.v6), add: v6, interface: index) {
              captured.v6 = v6
            }
          }
          perform(session.routesSet(v4: captured.v4, v6: captured.v6))
        case .end:
          unlink(StateFile.path)
          adapterIndex = nil
          if let fd = clientFD { close(fd) }
          clientFD = nil
        case .exit:
          exit(0)
        }
      }
    }

    let input = Int16(POLLIN)
    let timeout = Int32(Session.tickInterval)
    while true {
      var descriptors = [pollfd(fd: listener, events: input, revents: 0)]
      if let fd = clientFD { descriptors.append(pollfd(fd: fd, events: input, revents: 0)) }
      _ = descriptors.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), timeout) }
      if stopRequested { perform(session.stop()) }
      // The current client first: its EOF or `close` ends the session before a new connection is admitted,
      // so an off->on toggle faster than one round trip is not refused as busy (bug 5).
      if descriptors.count > 1, descriptors[1].revents != 0 { receive() }
      if descriptors[0].revents & input != 0 {
        let fd = accept(listener, nil, nil)
        if fd >= 0 { admit(fd) }
      }
      // After every poll return, so at least once per idle second: watchdog and idle exit are time-based.
      perform(session.tick(now: now()))
    }
  }

  /// The listening socket launchd made for the job's `Sockets.control` entry, owned by the installing
  /// user with mode 0600.
  private static func activate() -> Int32? {
    var descriptors: UnsafeMutablePointer<Int32>?
    var count = 0
    guard launchActivateSocket("control", &descriptors, &count) == 0, let descriptors, count > 0 else { return nil }
    defer { free(descriptors) }
    return descriptors.pointee
  }
}

/// `launch.h` is not part of Swift's `Darwin` module, so the one function the helper needs is declared
/// for the linker: `int launch_activate_socket(const char *name, int **fds, size_t *cnt)`.
@_silgen_name("launch_activate_socket")
private func launchActivateSocket(
  _ name: UnsafePointer<CChar>, _ descriptors: UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>,
  _ count: UnsafeMutablePointer<Int>
) -> Int32

/// Milliseconds of the monotonic clock.
func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000 }

/// The adapter of the current session, so a restarted helper can remove the routes that a
/// crashed instance left behind.
enum StateFile {
  static let path = "/var/run/org.weft.helper.state"

  /// At start: the capture routes of the remembered adapter go, if the adapter still exists; then the file.
  static func recover(routes fd: Int32) {
    let index = Files.read(path).flatMap { String(validating: $0, as: UTF8.self) }.map { if_nametoindex($0) } ?? 0
    for family in index == 0 ? [] : AddressFamily.allCases {
      _ = Routes.set(fd, CaptureRoutes.routes(family), add: false, interface: index)
    }
    unlink(path)
  }
}
