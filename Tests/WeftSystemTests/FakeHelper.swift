import Darwin
import Dispatch
import Foundation
import Testing
import WeftShared
import os

@testable import WeftSystem

/// What the fake helper does with a request.
enum Reaction: Sendable {
  /// Answers with `response`; `open` gets one end of a fresh socket pair attached unless `descriptor` is
  /// false.
  case answer(HelperResponse, descriptor: Bool = true)
  /// Closes the connection without answering.
  case hangUp
  /// `HelperProtocol.responseSize` bytes that decode to nothing.
  case garbage
}

/// The root helper's stand-in: a listening Unix socket in a temporary directory,
/// served with blocking calls on a global queue, never the engine queue. Requests are decoded and logged
/// in order as `requests`; the script decides each answer. The kernel side of the adapter descriptor sent
/// with `open` is `tunPeer`.
final class FakeHelper: Sendable {
  let path: String
  let plistPath: String
  private let directory: URL
  private let script: @Sendable (HelperCommand) -> Reaction
  private let record: OSAllocatedUnfairLock<Record>
  private let stop = OSAllocatedUnfairLock(initialState: false)

  private struct Record {
    var requests: [HelperCommand] = []
    var tunPeer: Int32?
    /// The fake's own copy of the device end; kept until `releaseAdapter` so the pair stays connected.
    var adapter: Int32?
  }

  var requests: [HelperCommand] { record.withLock { $0.requests } }
  /// The kernel side of the adapter descriptor sent with `open`.
  var tunPeer: Int32? { record.withLock { $0.tunPeer } }

  /// Drops the fake's copy of the adapter descriptor, as the real helper does once it is sent. Only then
  /// does the kernel end report a closed peer if the client closed its copy too.
  func releaseAdapter() {
    let adapter = record.withLock {
      let fd = $0.adapter
      $0.adapter = nil
      return fd
    }
    if let adapter { Fd.close(adapter) }
  }

  init(_ script: @escaping @Sendable (HelperCommand) -> Reaction) throws {
    self.script = script
    record = OSAllocatedUnfairLock(initialState: Record())
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "weft-h-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    path = directory.appendingPathComponent("h.sock").path
    plistPath = directory.appendingPathComponent("org.weft.helper.plist").path
    let listener = try Self.listen(at: path)
    // By value, so the server thread never keeps the fake alive: `deinit` stops it.
    let script = self.script
    let record = self.record
    let stop = self.stop
    DispatchQueue.global(qos: .userInitiated).async {
      Self.serve(listener, script: script, record: record, stop: stop)
    }
  }

  deinit {
    stop.withLock { $0 = true }
    releaseAdapter()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Accepts sessions until `stop`; the listener closes with the thread.
  private static func serve(
    _ listener: Int32, script: @Sendable (HelperCommand) -> Reaction, record: OSAllocatedUnfairLock<Record>,
    stop: OSAllocatedUnfairLock<Bool>
  ) {
    defer { Fd.close(listener) }
    while !stop.withLock({ $0 }) {
      let client = accept(listener, nil, nil)
      if client < 0 {
        usleep(10_000)  // non-blocking listener: poll until a client comes or the test ends
        continue
      }
      // The accepted socket inherits O_NONBLOCK from the listener: a session waits for its requests.
      _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
      try? Fd.setNoSigPipe(client)
      converse(client, script: script, record: record)
      Fd.close(client)
    }
  }

  /// One session: whole requests in, scripted answers out, until either side closes.
  private static func converse(
    _ client: Int32, script: @Sendable (HelperCommand) -> Reaction, record: OSAllocatedUnfairLock<Record>
  ) {
    var request: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: HelperProtocol.requestSize)
    while true {
      while request.count < HelperProtocol.requestSize {
        let count = recv(client, &chunk, HelperProtocol.requestSize - request.count, 0)
        if count <= 0 { return }
        request += chunk[0..<count]
      }
      guard let decoded = HelperRequest(decoding: request) else { return }
      request = []
      record.withLock { $0.requests.append(decoded.command) }
      switch script(decoded.command) {
      case .answer(let response, let descriptor):
        var attached: Int32?
        if descriptor, case .open = decoded.command {
          if let (end, peer) = try? socketPair() {
            attached = end
            record.withLock {
              $0.tunPeer = peer
              $0.adapter = end
            }
          }
        }
        _ = sendDescriptor(response.encoded(), attached, over: client)
      case .hangUp:
        return
      case .garbage:
        var junk = [UInt8](repeating: 0xAB, count: HelperProtocol.responseSize)
        _ = junk.withUnsafeMutableBufferPointer { send(client, $0.baseAddress, $0.count, 0) }
      }
    }
  }

  private static func listen(at path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(fd >= 0)
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8
    try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(result == 0)
    try #require(Darwin.listen(fd, 4) == 0)
    try Fd.setNonBlocking(fd)
    return fd
  }
}

/// `sendmsg` with a descriptor attached, as the real helper hands over the adapter.
private func sendDescriptor(_ bytes: [UInt8], _ descriptor: Int32?, over socket: Int32) -> Int {
  guard let descriptor else {
    return bytes.withUnsafeBufferPointer { send(socket, $0.baseAddress, $0.count, 0) }
  }
  // One `cmsghdr` (12 bytes) followed by one `int`: `CMSG_SPACE(sizeof(int))` on Darwin.
  var control = [UInt8](repeating: 0, count: MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size)
  var vectors = [iovec(iov_base: nil, iov_len: 0)]
  var message = msghdr()
  return bytes.withUnsafeBufferPointer { payload in
    vectors[0] = iovec(iov_base: UnsafeMutableRawPointer(mutating: payload.baseAddress), iov_len: payload.count)
    return control.withUnsafeMutableBytes { control in
      control.storeBytes(
        of: cmsghdr(cmsg_len: socklen_t(control.count), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS),
        toByteOffset: 0, as: cmsghdr.self)
      control.storeBytes(of: descriptor, toByteOffset: MemoryLayout<cmsghdr>.size, as: Int32.self)
      message.msg_control = control.baseAddress
      message.msg_controllen = socklen_t(control.count)
      return vectors.withUnsafeMutableBufferPointer { vectors in
        message.msg_iov = vectors.baseAddress
        message.msg_iovlen = 1
        return sendmsg(socket, &message, 0)
      }
    }
  }
}

// MARK: Socket pairs

/// Both ends of a new non-blocking datagram pair: the first goes to the device (it stands in for the
/// helper's descriptor), the second stays with the test, which plays the kernel and reads without blocking.
func socketPair() throws -> (device: Int32, kernel: Int32) {
  var fds = [Int32](repeating: 0, count: 2)
  try #require(socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0)
  try Fd.setNonBlocking(fds[1])
  return (fds[0], fds[1])
}

/// True once the other end of a pair has closed: a datagram pair answers ECONNRESET, a stream one EOF.
func peerClosed(_ fd: Int32) -> Bool {
  var buffer = [UInt8](repeating: 0, count: 1)
  let count = recv(fd, &buffer, buffer.count, 0)
  return count == 0 || (count < 0 && errno == ECONNRESET)
}
