/// Anticipated load per link: a newly assigned flow adds the link's average measured rate per
/// managed flow until a sample reports bytes for the flow or `anticipation` passes. Entries stay in
/// decision order, so the expired head drops in O(1) and only the last `anticipation` is ever scanned.
struct AnticipatedLoad: Sendable {
  private struct Entry {
    var flow: FlowID
    var link: LinkID
    var rate: Double
    var expiresAt: Instant
    var pending = true
  }

  private let anticipation: Duration
  private var entries: [Entry] = []
  private var head = 0

  init(anticipation: Duration) { self.anticipation = anticipation }

  /// Sum of the still-anticipated rates per link.
  func pending(now: Instant) -> [LinkID: Double] {
    var out: [LinkID: Double] = [:]
    for i in head..<entries.count {
      let entry = entries[i]
      if entry.pending && entry.expiresAt > now { out[entry.link, default: 0] += entry.rate }
    }
    return out
  }

  mutating func add(_ flow: FlowID, link: LinkID, rate: Double, now: Instant) {
    guard rate > 0 else { return }
    entries.append(Entry(flow: flow, link: link, rate: rate, expiresAt: now + anticipation))
  }

  /// Flows that moved bytes are measured now; their load is in the link counters.
  mutating func measured(_ flows: [FlowID: ByteCounts]) {
    for i in head..<entries.count where entries[i].pending {
      if let bytes = flows[entries[i].flow], bytes.rx > 0 || bytes.tx > 0 { entries[i].pending = false }
    }
  }

  mutating func closed(_ flow: FlowID) {
    for i in head..<entries.count where entries[i].pending && entries[i].flow == flow {
      entries[i].pending = false
    }
  }

  mutating func linkLost(_ link: LinkID) {
    for i in head..<entries.count where entries[i].pending && entries[i].link == link {
      entries[i].pending = false
    }
  }

  /// Drops what has expired; compacts once at least half of the entries are dead.
  mutating func expire(now: Instant) {
    while head < entries.count && entries[head].expiresAt <= now { head += 1 }
    if head > 0 && head * 2 >= entries.count {
      entries.removeFirst(head)
      head = 0
    }
  }
}
