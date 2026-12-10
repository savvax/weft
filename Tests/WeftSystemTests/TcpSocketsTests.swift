import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

/// `TcpSockets`: listeners and dials over real sockets, loopback only, no root.
@Suite @EngineActor struct TcpSocketsTests {
  @Test func listenDialAccept() async throws {
    let tcp = RecordingTcp()
    let port = try tcp.port.listen(on: loopback4)
    #expect(port != 0)
    tcp.port.dial(7, to: Endpoint(loopback4, port), via: try lo0(), options: dialOptions())
    try await waitUntil("connect and accept") { tcp.events.count >= 2 }
    let (id, _) = try #require(tcp.events.connected)
    let (_, peer) = try #require(tcp.events.accepted)
    #expect(id == 7)
    // The accepted peer is the dialing socket's local endpoint: a loopback address, a kernel-picked port.
    #expect(peer.address == loopback4 && peer.port != 0)
    #expect(tcp.events.failures.isEmpty && tcp.events.count == 2)
    tcp.port.stopListening()
    tcp.port.stopListening()
  }

  @Test func refusedIsReportedOnce() async throws {
    let tcp = RecordingTcp()
    let closed = try await tcp.closedPort()
    tcp.port.dial(1, to: Endpoint(loopback4, closed), via: try lo0(), options: dialOptions())
    try await waitUntil("the refusal") { !tcp.events.failures.isEmpty }
    try await Task.sleep(for: .milliseconds(300))
    #expect(tcp.events.failures.count == 1 && tcp.events.failures[0].id == 1)
    #expect(tcp.events.failures[0].failure == .refused && tcp.events.count == 1)
  }

  /// TEST-NET-1 has no route through lo0: the kernel refuses at once (`.linkDown`) or nobody answers.
  @Test func unreachableEndsInOneFailure() async throws {
    let tcp = RecordingTcp()
    let clock = ContinuousClock()
    let start = clock.now
    tcp.port.dial(2, to: Endpoint(testNet1, 9), via: try lo0(), options: dialOptions(timeout: .milliseconds(200)))
    try await waitUntil("the failure") { !tcp.events.failures.isEmpty }
    #expect(clock.now - start < .seconds(1))
    try await Task.sleep(for: .milliseconds(300))
    #expect(tcp.events.failures.count == 1 && tcp.events.count == 1)
    #expect([DialFailure.timeout, .linkDown].contains(tcp.events.failures[0].failure))
  }

  @Test func cancelSilencesTheDial() async throws {
    let tcp = RecordingTcp()
    let closed = try await tcp.closedPort()
    tcp.port.dial(3, to: Endpoint(testNet1, 9), via: try lo0(), options: dialOptions(timeout: .milliseconds(150)))
    tcp.port.cancel(3)
    tcp.port.dial(4, to: Endpoint(loopback4, closed), via: try lo0(), options: dialOptions())
    tcp.port.cancel(4)
    tcp.port.cancel(4)
    try await Task.sleep(for: .milliseconds(400))
    #expect(tcp.events.isEmpty)
  }

  @Test func ipv6RoundTrip() async throws {
    let tcp = RecordingTcp()
    let port = try tcp.port.listen(on: loopback6)
    #expect(port != 0)
    tcp.port.dial(5, to: Endpoint(loopback6, port), via: try lo0(), options: dialOptions())
    try await waitUntil("a v6 pair") { tcp.events.count >= 2 }
    let (id, dialing) = try #require(tcp.events.connected)
    let (accepted, peer) = try #require(tcp.events.accepted)
    #expect(id == 5 && peer.address == loopback6)
    tcp.port.stopListening()
    var events: [StreamEvent] = []
    accepted.onEvent = { events.append($0) }
    accepted.watch(readable: true, writable: false)
    #expect(dialing.write(ArraySlice("6".utf8)) == .wrote(1))
    try await waitUntil("readable") { events.contains(.readable) }
    var buffer = [UInt8](repeating: 0, count: 8)
    let read = accepted.read(into: &buffer)
    #expect(read == .data(1) && buffer[0] == UInt8(ascii: "6"))
    dialing.close()
    accepted.close()
  }
}
