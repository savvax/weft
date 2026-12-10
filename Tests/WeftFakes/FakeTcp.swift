import WeftCore
import WeftEngine
import WeftShared

@EngineActor public final class FakeTcp: TcpPort {
  public struct Dial: Equatable {
    public var id: FlowID
    public var destination: Endpoint
    public var interface: InterfaceID
    public var options: DialOptions
  }

  public var onEvent: (@EngineActor (TcpEvent) -> Void)?
  public var listening: [IPAddress: UInt16] = [:]
  public var dials: [Dial] = []
  public var cancelled: [FlowID] = []
  public var nextPort: UInt16 = 40_000
  /// When set, `listen` throws it.
  public var listenError: SocketError?
  /// When set, `listen` throws it for that family only.
  public var listenErrorFor: (family: AddressFamily, error: SocketError)?

  public init() {}

  public func listen(on address: IPAddress) throws(SocketError) -> UInt16 {
    if let e = listenError { throw e }
    if let failing = listenErrorFor, failing.family == address.family { throw failing.error }
    nextPort += 1
    listening[address] = nextPort
    return nextPort
  }

  public func dial(_ id: FlowID, to destination: Endpoint, via interface: InterfaceID, options: DialOptions) {
    dials.append(Dial(id: id, destination: destination, interface: interface, options: options))
  }

  public func cancel(_ id: FlowID) { cancelled.append(id) }
  public func stopListening() { listening = [:] }

  public func connect(_ id: FlowID, _ stream: FakeStream) { onEvent?(.connected(id, stream)) }
  public func fail(_ id: FlowID, _ failure: DialFailure) { onEvent?(.failed(id, failure)) }
  public func accept(_ stream: FakeStream, from peer: Endpoint) { onEvent?(.accepted(stream, peer: peer)) }
}

/// One fake TCP connection. Reads come from `incoming`; writes go to `received`, limited by `writeBudget`.
@EngineActor public final class FakeStream: StreamPort {
  public enum Incoming: Equatable {
    case data([UInt8])
    case end
    case reset
  }

  public var onEvent: (@EngineActor (StreamEvent) -> Void)?
  public var incoming: [Incoming] = []
  /// Everything the engine wrote, concatenated.
  public var received: [UInt8] = []
  /// Bytes the next writes may accept; nil = unlimited. 0 makes writes return `.wouldBlock`.
  public var writeBudget: Int?
  /// When true, writes return `.reset` (the peer reset).
  public var writeResets = false
  public private(set) var watchingReadable = false
  public private(set) var watchingWritable = false
  public private(set) var shutDown = false
  public private(set) var aborted = false
  public private(set) var closed = false
  public private(set) var reads = 0

  public init() {}

  public func read(into buffer: inout [UInt8]) -> StreamRead {
    reads += 1
    guard !incoming.isEmpty else { return .wouldBlock }
    switch incoming[0] {
    case .end: return .end
    case .reset: return .reset
    case .data(let d):
      let n = min(d.count, buffer.count)
      buffer.replaceSubrange(0..<n, with: d[0..<n])
      if n == d.count { incoming.removeFirst() } else { incoming[0] = .data(Array(d[n...])) }
      return .data(n)
    }
  }

  public func write(_ bytes: ArraySlice<UInt8>) -> StreamWrite {
    if writeResets { return .reset }
    let n = min(bytes.count, writeBudget ?? bytes.count)
    if n == 0 && !bytes.isEmpty { return .wouldBlock }
    received += bytes.prefix(n)
    if let b = writeBudget { writeBudget = b - n }
    return .wrote(n)
  }

  public func shutdownWrite() { shutDown = true }
  public func abort() { aborted = true }
  public func close() { closed = true }

  public func watch(readable: Bool, writable: Bool) {
    watchingReadable = readable
    watchingWritable = writable
  }

  /// Delivers data and fires `.readable` if the engine watches reads.
  public func feed(_ items: Incoming...) {
    incoming += items
    if watchingReadable { onEvent?(.readable) }
  }

  /// Opens the write budget and fires `.writable` if the engine watches writes.
  public func drain(budget: Int? = nil) {
    writeBudget = budget
    if watchingWritable { onEvent?(.writable) }
  }

  /// Finished: closed, aborted, or both directions shut.
  public var isGone: Bool { aborted || closed }
}
