/// Bytes moved during one tick (from the meters), fed to `FlowPolicy.observe`.
public struct TrafficSample: Sendable, Hashable {
  public var now: Instant
  public var interval: Duration
  /// Bytes the interface moved during the interval, all traffic (system counters).
  public var links: [LinkID: ByteCounts]
  /// Bytes each live managed flow moved during the interval.
  public var flows: [FlowID: ByteCounts]

  public init(now: Instant, interval: Duration, links: [LinkID: ByteCounts], flows: [FlowID: ByteCounts]) {
    self.now = now
    self.interval = interval
    self.links = links
    self.flows = flows
  }
}

public struct ByteCounts: Sendable, Hashable {
  public var rx: UInt64
  public var tx: UInt64

  public init(rx: UInt64, tx: UInt64) {
    self.rx = rx
    self.tx = tx
  }
}
