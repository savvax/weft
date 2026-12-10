import WeftCore
import WeftEngine
import WeftShared

/// Adapter fake: tests inject packets, read what the engine wrote.
@EngineActor public final class FakeTun: TunPort {
  public var onReadable: (@EngineActor () -> Void)?
  public var onEnded: (@EngineActor () -> Void)?
  public var inbox: [[UInt8]] = []
  public var written: [[UInt8]] = []
  public private(set) var closed = false

  public init() {}

  /// Queues packets and signals readability, as the real device would.
  public func inject(_ packets: [UInt8]...) {
    inbox += packets
    onReadable?()
  }

  public func read(into buffer: inout [UInt8]) -> Int? {
    guard !inbox.isEmpty else { return nil }
    let p = inbox.removeFirst()
    if buffer.count < p.count { buffer += [UInt8](repeating: 0, count: p.count - buffer.count) }
    buffer.replaceSubrange(0..<p.count, with: p)
    return p.count
  }

  /// The device ends on its own, as a real utun did once (end of stream).
  public func end() { onEnded?() }

  public func write(_ buffer: [UInt8], length: Int) { written.append(Array(buffer[0..<length])) }
  public func close() { closed = true }

  /// Parsed written packets; drops the record.
  public func takeWritten() -> [TestPackets.Parsed] {
    defer { written = [] }
    return written.compactMap(TestPackets.parse)
  }
}

/// Helper fake: records commands; tests emit events.
@EngineActor public final class FakeHelper: HelperPort {
  public enum Call: Equatable {
    case open
    case capture(v4: Bool, v6: Bool)
    case beat, close
  }
  public var onEvent: (@EngineActor (HelperEvent) -> Void)?
  public var calls: [Call] = []

  public init() {}

  public func open() { calls.append(.open) }
  public func setCapture(v4: Bool, v6: Bool) { calls.append(.capture(v4: v4, v6: v6)) }
  public func beat() { calls.append(.beat) }
  public func close() { calls.append(.close) }

  public func emit(_ event: HelperEvent) { onEvent?(event) }

  public var captureCalls: [Call] { calls.filter { if case .capture = $0 { true } else { false } } }
  public var beats: Int { calls.filter { $0 == .beat }.count }
}

@EngineActor public final class FakeRoutes: RoutesPort {
  public var onChange: (@EngineActor () -> Void)?
  public var table: RoutingTable

  public init(_ table: RoutingTable = RoutingTable([])) { self.table = table }

  public func snapshot() -> RoutingTable { table }

  public func set(_ table: RoutingTable) {
    self.table = table
    onChange?()
  }
}

@EngineActor public final class FakeLinks: LinksPort {
  public var onChange: (@EngineActor () -> Void)?
  public var facts: [LinkFacts]
  public var bytes: [String: ByteCounts] = [:]

  public init(_ facts: [LinkFacts] = []) { self.facts = facts }

  public func current() -> [LinkFacts] { facts }
  public func counters() -> [String: ByteCounts] { bytes }

  public func set(_ facts: [LinkFacts]) {
    self.facts = facts
    onChange?()
  }
}

@EngineActor public final class FakeProbe: ProbePort {
  public var onResult: (@EngineActor (LinkID, ProbeOutcome) -> Void)?
  public var probed: [LinkID] = []

  public init() {}

  public func probe(_ link: LinkID) { probed.append(link) }
  public func finish(_ link: LinkID, _ outcome: ProbeOutcome) { onResult?(link, outcome) }
}

@EngineActor public final class FakeStore: StorePort {
  public var state: PersistentState
  public var saves = 0

  public init(_ state: PersistentState = PersistentState()) { self.state = state }

  public func load() -> PersistentState { state }
  public func save(_ state: PersistentState) {
    self.state = state
    saves += 1
  }
}

/// Manual clock for `Engine(now:)`.
@EngineActor public final class FakeClock {
  public var now = Instant.zero

  public init() {}

  public func advance(_ d: Duration) { now = now + d }
}
