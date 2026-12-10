import Darwin
import Dispatch
import Foundation
import WeftCore

/// The app's side of the control socket: accepts the console's connections, checks the peer is
/// this user, reads one request, answers with one snapshot. Owns the listening socket only. Everything runs
/// on a queue of its own: never the engine queue, never the main thread.
final class ControlSocket {
  /// Runs on any thread and may hop to the engine actor. Nil command: only the snapshot is wanted.
  typealias Handler = @Sendable (UserCommand?) async -> StatusSnapshot

  enum Failure: Error, Sendable {
    case system(step: String, errno: Int32)
    /// Another Weft answers on the socket: it is not taken from it.
    case taken
  }

  private let path: String
  private let handler: Handler
  private let queue = DispatchSerialQueue(label: "weft.control", qos: .userInitiated)
  private var listener: DispatchSourceRead?

  init(
    path: String = ControlProtocol.socketURL(in: ControlProtocol.defaultDirectory()).path,
    handler: @escaping Handler
  ) {
    self.path = path
    self.handler = handler
  }

  /// Creates the directory (0700), replaces a stale socket file, binds (0600) and starts accepting.
  func start() throws(Failure) {
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
    let created = makePrivateDirectories(directory)
    guard created == 0 else { throw .system(step: "mkdir", errno: created) }
    // Only a stale file is replaced; unlinking a live one took the console from the running instance.
    if Self.isLive(path) { throw .taken }
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw .system(step: "socket", errno: errno) }
    guard let address = controlAddress(path) else {
      close(fd)
      throw .system(step: "path", errno: 0)
    }
    let bound = withUnsafePointer(to: address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
      let code = errno
      close(fd)
      throw .system(step: "bind", errno: code)
    }
    setNonBlocking(fd)
    let handler = self.handler
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler {
      // Non-blocking listener: `accept` fails with EAGAIN once the pending connections are drained.
      while true {
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { Self.serve(client, handler: handler) }
      }
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    listener = source
  }

  func stop() {
    listener?.cancel()
    listener = nil
    unlink(path)
  }

  /// Pure part of one request: size check, decode, handler. Every failure becomes an error response.
  static func respond(to line: Data, handler: Handler) async -> ControlResponse {
    guard line.count <= ControlProtocol.maxRequestSize else { return ControlResponse(error: "request too large") }
    let request: ControlRequest
    do {
      request = try ControlProtocol.decode(ControlRequest.self, from: line)
    } catch {
      return ControlResponse(error: "\(error)")
    }
    return ControlResponse(snapshot: await handler(request.command))
  }

  /// One blocked thread per request, bounded by the 5 s receive timeout: the console sends at once and
  /// half-closes. A per-connection read source would be needed only if a client kept connections open.
  private static func serve(_ fd: Int32, handler: @escaping Handler) {
    setBlocking(fd)
    setControlOptions(fd)
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
      close(fd)
      return
    }
    var line = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while line.count <= ControlProtocol.maxRequestSize {
      let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        close(fd)  // Timed out or reset: nothing to answer.
        return
      }
      if n == 0 { break }
      line.append(contentsOf: buffer[0..<n])
    }
    Task {
      let response = await respond(to: line, handler: handler)
      if let encoded = try? ControlProtocol.encode(response) { _ = writeAll(fd, [UInt8](encoded)) }
      close(fd)
    }
  }
}

/// A Unix-domain socket address for `path`; nil when the path does not fit (104 bytes on macOS).
extension ControlSocket {
  /// Whether something accepts connections on `path`: another Weft is running there.
  static func isLive(_ path: String) -> Bool {
    guard let address = controlAddress(path) else { return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return withUnsafePointer(to: address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
  }
}

func controlAddress(_ path: String) -> sockaddr_un? {
  let bytes = Array(path.utf8)
  let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
  guard bytes.count < capacity else { return nil }
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  withUnsafeMutableBytes(of: &address.sun_path) { target in
    for (index, byte) in bytes.enumerated() { target[index] = byte }
  }
  return address
}

/// `mkdir -p`: every directory that does not exist yet gets mode 0700. Returns errno, or 0 on success.
func makePrivateDirectories(_ path: String) -> Int32 {
  var prefix = path.hasPrefix("/") ? "/" : ""
  for component in path.split(separator: "/") {
    prefix += String(component) + "/"
    if mkdir(prefix, 0o700) != 0 && errno != EEXIST { return errno }
  }
  return 0
}

/// Timeouts and no SIGPIPE, shared by the server and the console client.
func setControlOptions(_ fd: Int32) {
  var timeout = timeval(tv_sec: 5, tv_usec: 0)
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  var one: Int32 = 1
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

func setNonBlocking(_ fd: Int32) {
  _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
}

func setBlocking(_ fd: Int32) {
  _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
}

/// Writes everything; false when the peer went away or the send timed out.
func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
  guard !bytes.isEmpty else { return true }
  return bytes.withUnsafeBufferPointer { buffer in
    guard let base = buffer.baseAddress else { return false }
    var offset = 0
    while offset < buffer.count {
      let n = write(fd, base + offset, buffer.count - offset)
      if n <= 0 {
        if n < 0 && errno == EINTR { continue }
        return false
      }
      offset += n
    }
    return true
  }
}
