import Darwin
import Foundation
import WeftCore

/// The console's side of the control socket: blocking connect, write, half-close, read, each
/// bounded by a 5 s timeout. Used only by the `weft` console process, never inside the app.
enum ControlClient {
  enum Failure: Error, Sendable, Equatable {
    /// No socket file or nobody listening: the app is not running.
    case notRunning
    case system(step: String, errno: Int32)
    case badResponse(String)
    /// The app answered with an error instead of a snapshot.
    case server(String)
  }

  /// Sends one command (nil: snapshot only) and returns the snapshot the app answers with.
  static func request(
    _ command: UserCommand?,
    path: String = ControlProtocol.socketURL(in: ControlProtocol.defaultDirectory()).path
  ) throws(Failure) -> StatusSnapshot {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw .system(step: "socket", errno: errno) }
    defer { close(fd) }
    setControlOptions(fd)
    guard let address = controlAddress(path) else { throw .badResponse("socket path too long") }
    let connected = withUnsafePointer(to: address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      if errno == ENOENT || errno == ECONNREFUSED { throw .notRunning }
      throw .system(step: "connect", errno: errno)
    }
    let request: Data
    do {
      request = try ControlProtocol.encode(ControlRequest(command: command))
    } catch {
      throw .badResponse("\(error)")
    }
    guard writeAll(fd, [UInt8](request) + [0x0A]) else { throw .system(step: "write", errno: errno) }
    guard shutdown(fd, SHUT_WR) == 0 else { throw .system(step: "shutdown", errno: errno) }

    var line = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        throw .system(step: "read", errno: errno)
      }
      if n == 0 { break }
      line.append(contentsOf: buffer[0..<n])
    }
    let response: ControlResponse
    do {
      response = try ControlProtocol.decode(ControlResponse.self, from: line)
    } catch {
      throw .badResponse("\(error)")
    }
    if let text = response.error { throw .server(text) }
    guard let snapshot = response.snapshot else { throw .badResponse("no snapshot in the answer") }
    return snapshot
  }
}
