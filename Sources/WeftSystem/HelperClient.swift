import Darwin
import Dispatch
import Foundation
import OSLog
import ServiceManagement
import WeftCore
import WeftEngine
import WeftShared

/// `HelperPort` over the launchd socket of the root helper. Requests are whole
/// 8-byte writes; responses are read on `EngineActor.queue`, exactly `HelperProtocol.responseSize` bytes
/// each, and matched with the oldest command not yet answered (the helper answers in order). Contract:
/// `onEvent` is set before the first command and is called only on the engine queue, never from inside a
/// command; `.lost` comes at most once per connection and never after a deliberate `close()`; a refusal
/// ends the connection, so the next `open()` starts clean.
@EngineActor public final class HelperClient: HelperPort {
  public var onEvent: (@EngineActor (HelperEvent) -> Void)?

  private enum Phase {
    /// No socket.
    case idle
    /// Connected, waiting for the answer to `open`.
    case opening
    /// The helper answered `open`; commands go out.
    case open
    /// `close` was sent: whatever the helper answers, nothing more is reported.
    case closing
  }

  private let socketPath: String
  private let plistPath: String
  /// -1 without a socket.
  private var fd: Int32 = -1
  private var source: DispatchSourceRead?
  private var phase = Phase.idle
  /// Sent and not yet answered, oldest first.
  private var sent: [HelperCommand] = []
  /// The capture flags last reported to the engine in `.captureSet`. A connection starts with none installed,
  /// so a heartbeat that confirms them is no news.
  private var reportedCapture = (v4: false, v6: false)
  /// The bytes of the response being read.
  private var partial: [UInt8] = []
  /// The descriptor that came with `partial`, if any.
  private var partialDescriptor: Int32?

  public init(
    socketPath: String = HelperProtocol.socketPath,
    plistPath: String = HelperProtocol.launchDaemonPlistPath
  ) {
    self.socketPath = socketPath
    self.plistPath = plistPath
  }

  // MARK: Commands

  public func open() {
    guard phase == .idle || phase == .closing else { return }
    // A closing connection is dropped at once: the helper sees the EOF and cleans up.
    shutdown()
    var socket: Int32 = -1
    switch Self.connect(to: socketPath) {
    case .failure(.system(let error)):
      Self.log.error("connect failed: errno \(error, privacy: .public)")
      switch error {
      case ENOENT, ECONNREFUSED:
        // A file check and `SMAppService` IPC, so off the engine queue; the refusal follows later.
        DispatchQueue.global(qos: .userInitiated).async {
          let refusal = self.unreachableHelper()
          self.reportLater { .refused(refusal) }
        }
      default:
        reportLater { .refused(error == EACCES ? .clientRejected : .failed) }
      }
      return
    case .success(let connected):
      socket = connected
    }
    fd = socket
    phase = .opening
    let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: EngineActor.queue)
    // Strong on purpose: `shutdown()` cancels the source, so the cycle ends with the connection.
    source.setEventHandler { EngineActor.assumeIsolated { self.readResponses() } }
    source.setCancelHandler { Fd.close(socket) }
    self.source = source
    source.resume()
    send(.open)
  }

  public func setCapture(v4: Bool, v6: Bool) {
    guard phase == .open else { return }
    send(.capture(v4: v4, v6: v6))
  }

  public func beat() {
    guard phase == .open else { return }
    send(.beat)
  }

  public func close() {
    guard fd >= 0, phase != .closing else { return }
    phase = .closing
    send(.close)
  }

  // MARK: On the engine queue

  /// One whole request. A short write means the helper is gone, which ends the connection (`.lost`).
  private func send(_ command: HelperCommand) {
    let bytes = HelperRequest(command).encoded()
    var count: Int
    repeat {
      count = bytes.withUnsafeBufferPointer { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    } while count == -1 && errno == EINTR
    if count != bytes.count {
      lost()
      return
    }
    sent.append(command)
  }

  private func readResponses() {
    while fd >= 0 {
      var chunk = [UInt8](repeating: 0, count: HelperProtocol.responseSize - partial.count)
      switch Ancillary.receive(from: fd, into: &chunk) {
      case .end, .failed:
        lost()
        return
      case .wouldBlock:
        return
      case .bytes(let count, let descriptor):
        partial += chunk[0..<count]
        partialDescriptor = descriptor ?? partialDescriptor
        if partial.count == HelperProtocol.responseSize { deliver() }
      }
    }
  }

  /// A complete response, matched with the oldest command sent.
  private func deliver() {
    let bytes = partial
    let descriptor = partialDescriptor
    partial = []
    partialDescriptor = nil
    guard let response = HelperResponse(decoding: bytes), let command = sent.first else {
      Self.log.error("undecodable response (\(bytes.count, privacy: .public) bytes)")
      close(descriptor)
      lost()
      return
    }
    sent.removeFirst()
    Self.log.info(
      "\(String(describing: command), privacy: .public) \u{2192} \(String(describing: response.status), privacy: .public) v\(response.major, privacy: .public).\(response.minor, privacy: .public) tun: \(response.tun != nil, privacy: .public) fd: \(descriptor != nil, privacy: .public)"
    )
    if phase == .closing {
      close(descriptor)
      if command == .close { shutdown() }
      return
    }
    if command == .open, response.status == .ok, response.major == HelperProtocol.major,
      let info = response.tun, let tun = descriptor
    {
      phase = .open
      let version = HelperVersion(major: response.major, minor: response.minor)
      onEvent?(.opened(info, version: version, tun: UtunDevice(fd: tun)))
      return
    }
    // No path below has a use for a descriptor.
    defer { close(descriptor) }
    let status = response.major == HelperProtocol.major ? response.status : HelperStatus.versionMismatch
    let capture = (v4: response.capturedV4, v6: response.capturedV6)
    switch (command, status) {
    case (.capture, .ok):
      reportCapture(capture)
    case (.beat, .ok):
      // The helper echoes its flags. Moved without a `capture` reply - its watchdog took the
      // routes - they are reported, so the engine asks for them again; unchanged flags are no news.
      if reportedCapture != capture { reportCapture(capture) }
    case (.close, .ok):
      shutdown()
    case (_, .versionMismatch):
      refused(.versionMismatch(major: response.major, minor: response.minor))
    case (_, .clientRejected):
      refused(.clientRejected)
    case (_, .busy):
      refused(.busy)
    case (_, .badRequest), (_, .failed), (.open, .ok):
      refused(.failed)
    }
  }

  private func reportCapture(_ capture: (v4: Bool, v6: Bool)) {
    reportedCapture = capture
    onEvent?(.captureSet(v4: capture.v4, v6: capture.v6))
  }

  /// A refusal is final: the connection closes without a `.lost` after it.
  private func refused(_ refusal: HelperRefusal) {
    shutdown()
    onEvent?(.refused(refusal))
  }

  /// The helper is gone: everything closes and `.lost` is reported, except after a deliberate `close()`.
  private func lost() {
    guard fd >= 0 else { return }
    Self.log.error("connection lost in phase \(String(describing: self.phase), privacy: .public)")
    let report = phase != .closing
    shutdown()
    if report { reportLater { .lost } }
  }

  /// Helper protocol events for `log stream --predicate 'subsystem == "org.weft"'`: commands and statuses only.
  private static let log = Logger(subsystem: "org.weft", category: "helper")

  private func shutdown() {
    reportedCapture = (v4: false, v6: false)
    guard fd >= 0 else { return }
    close(partialDescriptor)
    partialDescriptor = nil
    partial = []
    sent = []
    phase = .idle
    fd = -1
    if let source = source {
      self.source = nil
      source.cancel()  // its cancel handler closes the descriptor
    }
  }

  private func close(_ descriptor: Int32?) {
    if let descriptor { Fd.close(descriptor) }
  }

  /// An event caused by a command leaves the command first. Callable from anywhere: the
  /// off-queue check of `open()` reports through it.
  nonisolated private func reportLater(_ event: @escaping @Sendable @EngineActor () -> HelperEvent) {
    EngineActor.queue.async { EngineActor.assumeIsolated { self.onEvent?(event()) } }
  }

  // MARK: Connecting

  /// The socket is missing or nobody listens. An installed job that does not answer is switched off in
  /// System Settings -> Login Items. Blocking file and `SMAppService` calls: never on the
  /// engine queue. Not unit-tested: `SMAppService` needs a real job.
  nonisolated private func unreachableHelper() -> HelperRefusal {
    guard FileManager.default.fileExists(atPath: plistPath) else { return .notInstalled }
    let status = SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: plistPath))
    return status == .requiresApproval || status == .notRegistered ? .disabledInSettings : .failed
  }

  /// A blocking `connect` to a Unix socket: local, so it returns at once; non-blocking from then on.
  /// A socket that fails on the way is closed before its error returns.
  private static func connect(to path: String) -> Result<Int32, SocketError> {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd == -1 { return .failure(.system(errno: errno)) }
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
      Fd.close(fd)
      return .failure(.system(errno: ENAMETOOLONG))
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else {
      let error = errno
      Fd.close(fd)
      return .failure(.system(errno: error))
    }
    do {
      try Fd.setNonBlocking(fd)
      // A write that races the helper's death gets EPIPE, not SIGPIPE: the app must not die with it.
      try Fd.setNoSigPipe(fd)
    } catch {
      Fd.close(fd)
      return .failure(error)
    }
    return .success(fd)
  }
}
