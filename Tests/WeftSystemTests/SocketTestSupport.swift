import Darwin
import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

let loopback4 = IPAddress.v4(0x7F00_0001)
let loopback6 = IPAddress.v6(1)
/// 192.0.2.1, TEST-NET-1: nothing answers there.
let testNet1 = IPAddress.v4(0xC000_0201)

/// `lo0`, the only interface these tests use.
@EngineActor func lo0() throws -> InterfaceID {
  let index = if_nametoindex("lo0")
  try #require(index != 0, "lo0 has no index")
  return InterfaceID("lo0", index: index)
}

func dialOptions(timeout: Duration = .seconds(3)) -> DialOptions {
  DialOptions(timeout: timeout, keepAlive: .seconds(60))
}

/// Polls `condition` every 5 ms until it holds; sleeping frees the actor so the queue delivers events.
@EngineActor func waitUntil(
  _ what: String, timeout: Duration = .seconds(3), until condition: @EngineActor () -> Bool
) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: timeout)
  while !condition() {
    try #require(clock.now < deadline, "timed out waiting for \(what)")
    try await Task.sleep(for: .milliseconds(5))
  }
}

/// Gives a socket's descriptor a recognisable `SO_SNDBUF`, so that `isMarked` can tell "closed" from
/// "the number was taken by another socket in the meantime". Returns the value the kernel kept.
@EngineActor func markSocket(_ fd: Int32) throws -> Int32 {
  var value: Int32 = 100_003
  try #require(
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &value, socklen_t(MemoryLayout<Int32>.size)) == 0)
  let kept = sendBuffer(of: fd)
  try #require(kept > 0)
  return kept
}

/// False once the descriptor marked by `markSocket` is closed (0) or belongs to another socket.
@EngineActor func isMarked(_ fd: Int32, _ mark: Int32) -> Bool {
  sendBuffer(of: fd) == mark
}

/// `SO_SNDBUF` of `fd`, 0 when it is closed.
@EngineActor private func sendBuffer(of fd: Int32) -> Int32 {
  var value: Int32 = 0
  var length = socklen_t(MemoryLayout<Int32>.size)
  _ = getsockopt(fd, SOL_SOCKET, SO_SNDBUF, &value, &length)
  return value
}

extension [TcpEvent] {
  var connected: (id: FlowID, stream: any StreamPort)? {
    for case .connected(let id, let stream) in self { return (id, stream) }
    return nil
  }

  var accepted: (stream: any StreamPort, peer: Endpoint)? {
    for case .accepted(let stream, peer: let peer) in self { return (stream, peer) }
    return nil
  }

  var failures: [(id: FlowID, failure: DialFailure)] {
    var result: [(id: FlowID, failure: DialFailure)] = []
    for case .failed(let id, let failure) in self { result.append((id, failure)) }
    return result
  }
}

/// A `TcpSockets` that records every event it reports, plus loopback shortcuts.
@EngineActor final class RecordingTcp {
  let port = TcpSockets()
  var events: [TcpEvent] = []

  init() {
    port.onEvent = { [unowned self] in self.events.append($0) }
  }

  /// Listens, then closes the listener and yields so its descriptor really closes (the cancel handler runs on
  /// the queue): a loopback port with nobody behind it.
  func closedPort(_ address: IPAddress = loopback4) async throws -> UInt16 {
    let number = try port.listen(on: address)
    port.stopListening()
    try await Task.sleep(for: .milliseconds(20))
    return number
  }

  /// Dial, wait for both sides, stop listening.
  func connect(
    _ id: FlowID = 1, to address: IPAddress = loopback4, options: DialOptions = dialOptions()
  ) async throws -> (dialing: any StreamPort, accepted: any StreamPort) {
    let number = try port.listen(on: address)
    port.dial(id, to: Endpoint(address, number), via: try lo0(), options: options)
    try await waitUntil("a connected pair") { events.connected != nil && events.accepted != nil }
    port.stopListening()
    return (try #require(events.connected).stream, try #require(events.accepted).stream)
  }
}
