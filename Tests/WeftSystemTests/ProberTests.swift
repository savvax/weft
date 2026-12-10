import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

/// `Prober` against a loopback HTTP server: real sockets, no root, nothing leaves the machine.
@Suite @EngineActor struct ProberTests {
  static let applePage = Array(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 69\r\nConnection: close\r\n\r\n"
      .appending("<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>").utf8)
  static let redirect = Array(
    "HTTP/1.1 302 Found\r\nLocation: http://portal.example/login\r\nContent-Length: 0\r\n\r\n".utf8)

  @Test func successThroughLoopback() async throws {
    let server = try OneShotServer(answer: Self.applePage)
    let prober = Prober(host: "127.0.0.1", port: server.port, timeout: .seconds(3))
    let results = RecordingResults(prober)
    let link = try lo0()
    prober.probe(link)
    try await waitUntil("the result") { !results.items.isEmpty }
    server.stop()
    let (reported, outcome) = try #require(results.items.first)
    #expect(results.items.count == 1 && reported == link)
    guard case .success(let rtt) = outcome else {
      Issue.record("expected success, got \(outcome)")
      return
    }
    #expect(rtt >= .zero)
    let request = String(decoding: try #require(server.requests.first), as: UTF8.self)
    #expect(request == "GET /hotspot-detect.html HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
  }

  @Test func redirectIsACaptivePortal() async throws {
    let server = try OneShotServer(answer: Self.redirect)
    let results = RecordingResults(Prober(host: "127.0.0.1", port: server.port, timeout: .seconds(3)))
    results.prober.probe(try lo0())
    try await waitUntil("the result") { !results.items.isEmpty }
    server.stop()
    #expect(results.items.map(\.1) == [.captivePortal])
  }

  /// A server that reads and never answers: the whole probe ends with `.failure` at its timeout, once.
  @Test func silenceEndsInOneFailureAfterTheTimeout() async throws {
    let server = try OneShotServer(answer: nil)
    let results = RecordingResults(Prober(host: "127.0.0.1", port: server.port, timeout: .milliseconds(300)))
    let clock = ContinuousClock()
    let start = clock.now
    results.prober.probe(try lo0())
    try await waitUntil("the timeout") { !results.items.isEmpty }
    #expect(clock.now - start >= .milliseconds(250))
    #expect(results.items.map(\.1) == [.failure])
    try await Task.sleep(for: .milliseconds(200))
    #expect(results.items.count == 1)
    server.stop()
  }

  @Test func refusedDialIsAFailure() async throws {
    let tcp = RecordingTcp()
    let closed = try await tcp.closedPort()
    let results = RecordingResults(Prober(host: "127.0.0.1", port: closed, timeout: .seconds(2)))
    results.prober.probe(try lo0())
    try await waitUntil("the result") { !results.items.isEmpty }
    #expect(results.items.map(\.1) == [.failure])
  }

  @Test func concurrentProbesEachReportOnce() async throws {
    let server = try OneShotServer(answer: Self.applePage)
    let results = RecordingResults(Prober(host: "127.0.0.1", port: server.port, timeout: .seconds(3)))
    let link = try lo0()
    results.prober.probe(link)
    results.prober.probe(link)
    try await waitUntil("both results") { results.items.count >= 2 }
    server.stop()
    try await Task.sleep(for: .milliseconds(100))
    #expect(results.items.count == 2 && results.items.allSatisfy { $0.0 == link })
    #expect(results.items.allSatisfy { if case .success = $0.1 { return true } else { return false } })
  }
}

/// Collects what a prober reports.
@EngineActor private final class RecordingResults {
  let prober: Prober
  var items: [(LinkID, ProbeOutcome)] = []

  init(_ prober: Prober) {
    self.prober = prober
    prober.onResult = { [unowned self] in self.items.append(($0, $1)) }
  }
}

/// A loopback HTTP server on `TcpSockets`: every accepted connection is read once, answered with
/// `answer` and closed - or left open forever when `answer` is nil.
@EngineActor private final class OneShotServer {
  let port: UInt16
  private let tcp = TcpSockets()
  private let answer: [UInt8]?
  private var streams: [any StreamPort] = []
  private(set) var requests: [[UInt8]] = []

  init(answer: [UInt8]?) throws {
    self.answer = answer
    port = try tcp.listen(on: loopback4)
    tcp.onEvent = { [weak self] in self?.accepted($0) }
  }

  /// Closes the listener and every accepted stream, so nothing fires after the test drops the server.
  func stop() {
    tcp.stopListening()
    for stream in streams { stream.close() }
    streams = []
  }

  private func accepted(_ event: TcpEvent) {
    guard case .accepted(let stream, _) = event else { return }
    stream.onEvent = { [weak self] _ in self?.readable(stream) }
    stream.watch(readable: true, writable: false)
    streams.append(stream)
  }

  private func readable(_ stream: any StreamPort) {
    var buffer = [UInt8](repeating: 0, count: 1024)
    var request: [UInt8] = []
    while case .data(let count) = stream.read(into: &buffer) { request.append(contentsOf: buffer[..<count]) }
    requests.append(request)
    if let answer { _ = stream.write(answer[...]) }
    if answer != nil { stream.close() } else { stream.watch(readable: false, writable: false) }
  }
}
