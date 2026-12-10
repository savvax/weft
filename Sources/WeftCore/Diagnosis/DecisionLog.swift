import WeftShared

/// In-memory ring buffer of decisions.
public struct DecisionLog: Sendable {
  private let capacity: Int
  private var buffer: [DecisionRecord] = []
  /// Index of the oldest record once the buffer is full; the next append overwrites it.
  private var head = 0

  public init(capacity: Int) {
    self.capacity = max(capacity, 0)
    buffer.reserveCapacity(self.capacity)
  }

  public mutating func append(_ record: DecisionRecord) {
    guard capacity > 0 else { return }
    if buffer.count < capacity {
      buffer.append(record)
    } else {
      buffer[head] = record
      head = (head + 1) % capacity
    }
  }

  /// Oldest first, at most `capacity`.
  public var records: [DecisionRecord] {
    head == 0 ? buffer : Array(buffer[head...] + buffer[..<head])
  }

  /// Records matching every given filter: destination address, site suffix, reason.
  public func filtered(address: IPAddress?, site: String?, reason: Reason?) -> [DecisionRecord] {
    records.filter { record in
      guard address == nil || record.flow.destination.address == address else { return false }
      guard reason == nil || record.decision.reason == reason else { return false }
      guard let site else { return true }
      guard let known = record.site else { return false }
      let (name, suffix) = (known.lowercased(), site.lowercased())
      return name == suffix || name.hasSuffix("." + suffix)
    }
  }
}
