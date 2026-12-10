import Testing
import WeftEngine

@testable import WeftSystem

/// `StreamSocket` over a real loopback pair.
@Suite @EngineActor struct StreamSocketTests {
  @Test func dataFlowsBothWays() async throws {
    let pair = try await RecordingTcp().connect()
    var dialingEvents: [StreamEvent] = []
    var acceptedEvents: [StreamEvent] = []
    pair.dialing.onEvent = { dialingEvents.append($0) }
    pair.accepted.onEvent = { acceptedEvents.append($0) }
    pair.dialing.watch(readable: true, writable: false)
    pair.accepted.watch(readable: true, writable: false)
    var buffer = [UInt8](repeating: 0, count: 8)
    #expect(pair.accepted.read(into: &buffer) == .wouldBlock)

    #expect(pair.dialing.write(ArraySlice("hello".utf8)) == .wrote(5))
    try await waitUntil("readable") { acceptedEvents.contains(.readable) }
    let first = pair.accepted.read(into: &buffer)
    #expect(first == .data(5) && buffer[0..<5].elementsEqual("hello".utf8))
    let drained = pair.accepted.read(into: &buffer)
    #expect(drained == .wouldBlock)

    #expect(pair.accepted.write(ArraySlice("ok!".utf8)) == .wrote(3))
    try await waitUntil("readable back") { dialingEvents.contains(.readable) }
    let reply = pair.dialing.read(into: &buffer)
    #expect(reply == .data(3) && buffer[0..<3].elementsEqual("ok!".utf8))
    pair.dialing.close()
    pair.accepted.close()
  }

  @Test func shutdownWriteEndsTheReadDirectionOnly() async throws {
    let pair = try await RecordingTcp().connect()
    var dialingEvents: [StreamEvent] = []
    pair.dialing.onEvent = { dialingEvents.append($0) }
    pair.dialing.watch(readable: true, writable: false)
    pair.accepted.watch(readable: true, writable: false)
    #expect(pair.dialing.write(ArraySlice("abc".utf8)) == .wrote(3))
    pair.dialing.shutdownWrite()
    var buffer = [UInt8](repeating: 0, count: 8)
    try await waitUntil("the data") {
      if case .data(3) = pair.accepted.read(into: &buffer) { return true }
      return false
    }
    try await waitUntil("the end") { pair.accepted.read(into: &buffer) == .end }
    // The accepted side can still answer.
    #expect(pair.accepted.write(ArraySlice("yes".utf8)) == .wrote(3))
    try await waitUntil("the reply") { pair.dialing.read(into: &buffer) == .data(3) }
    pair.dialing.close()
    pair.accepted.close()
  }

  @Test func abortResetsThePeer() async throws {
    let pair = try await RecordingTcp().connect()
    pair.accepted.watch(readable: true, writable: false)
    pair.dialing.abort()
    var buffer = [UInt8](repeating: 0, count: 8)
    try await waitUntil("the reset") { pair.accepted.read(into: &buffer) == .reset }
    pair.accepted.close()
  }

  @Test func backPressureThenWritable() async throws {
    let pair = try await RecordingTcp().connect()
    var dialingEvents: [StreamEvent] = []
    pair.dialing.onEvent = { dialingEvents.append($0) }
    let chunk = ArraySlice<UInt8>(repeating: 7, count: 65_536)
    var blocked = false
    for _ in 0..<64 {
      switch pair.dialing.write(chunk) {
      case .wrote(let n): blocked = n < chunk.count
      case .wouldBlock: blocked = true
      case .reset:
        Issue.record("the loopback reset under load")
        blocked = true
      }
      if blocked { break }
    }
    try #require(blocked, "4 MiB never filled the loopback buffers")
    pair.dialing.watch(readable: false, writable: true)
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var received = 0
    // Read while waiting: under load the loopback may hand the data over a moment after the writes.
    try await waitUntil("writable again") {
      while case .data(let n) = pair.accepted.read(into: &buffer) { received += n }
      return dialingEvents.contains(.writable)
    }
    #expect(received > 0)
    pair.dialing.watch(readable: false, writable: false)
    pair.dialing.close()
    pair.accepted.close()
  }

  @Test func closedSocketIsInert() async throws {
    let pair = try await RecordingTcp().connect()
    var dialingEvents: [StreamEvent] = []
    pair.dialing.onEvent = { dialingEvents.append($0) }
    pair.dialing.watch(readable: true, writable: true)
    pair.dialing.close()
    pair.dialing.watch(readable: true, writable: false)
    pair.dialing.shutdownWrite()
    pair.dialing.abort()
    pair.dialing.close()
    var buffer = [UInt8](repeating: 0, count: 8)
    let read = pair.dialing.read(into: &buffer)
    #expect(read == .wouldBlock)
    let written = pair.dialing.write(ArraySlice("x".utf8))
    #expect(written == .wouldBlock)
    #expect(pair.accepted.write(ArraySlice("y".utf8)) == .wrote(1))
    try await Task.sleep(for: .milliseconds(200))
    #expect(dialingEvents.isEmpty)
    pair.accepted.close()
  }
}
