import WeftCore

/// Counters sampled once per tick: link rates over the last tick, all traffic
/// including what bypasses Weft, the interfaces that received data, and the same bytes per link
/// together with the flows' bytes as the `TrafficSample` of `FlowPolicy.observe`.
@EngineActor struct Meters {
  /// Bits per second per interface name over the last tick.
  private(set) var rates: [String: Rate] = [:]
  /// Bytes per interface name over the last tick; empty when nothing was measured.
  private(set) var bytes: [String: ByteCounts] = [:]
  /// Length of the last measured tick; zero when nothing was measured.
  private(set) var interval: Duration = .zero
  private var last: [String: ByteCounts] = [:]
  private var lastAt: Instant?

  /// Takes the counters read at `now`; the first call only stores the baseline. Returns, sorted, the names
  /// whose rx counter grew.
  @discardableResult mutating func sample(_ counters: [String: ByteCounts], at now: Instant) -> [String] {
    defer {
      last = counters
      lastAt = now
    }
    bytes = [:]
    interval = .zero
    guard let lastAt, now > lastAt else { return [] }
    let (seconds, attoseconds) = (now - lastAt).components
    let elapsed = Double(seconds) + Double(attoseconds) * 1e-18
    var rates: [String: Rate] = [:]
    var received: [String] = []
    for (name, counts) in counters {
      guard let previous = last[name] else { continue }  // a new interface: nothing to compare yet
      // A counter that went backwards belongs to a re-created interface and starts from zero again.
      let rx = counts.rx >= previous.rx ? counts.rx - previous.rx : counts.rx
      let tx = counts.tx >= previous.tx ? counts.tx - previous.tx : counts.tx
      bytes[name] = ByteCounts(rx: rx, tx: tx)
      rates[name] = Rate(down: Double(rx) * 8 / elapsed, up: Double(tx) * 8 / elapsed)
      if rx > 0 { received.append(name) }
    }
    self.rates = rates
    interval = now - lastAt
    return received.sorted()
  }

  /// What moved during the last tick: the links' bytes (all traffic) and the managed flows' bytes.
  func trafficSample(flows: [FlowID: ByteCounts], links: [LinkState], now: Instant) -> TrafficSample {
    var perLink: [LinkID: ByteCounts] = [:]
    for link in links {
      if let moved = bytes[link.id.name] { perLink[link.id] = moved }
    }
    return TrafficSample(now: now, interval: interval, links: perLink, flows: flows)
  }

  /// The share of this tick's link bytes (all traffic) that Weft relayed on managed flows, TCP
  /// and UDP. Nil while not capturing or without a measurement. Over one tick only, like every rate and
  /// share in the snapshot: a smoothed value would need state that a mode change must reset, for a number
  /// nobody acts on.
  static func throughWeft(
    links: [LinkID: ByteCounts], managed: [FlowID: ByteCounts], capturing: Bool
  ) -> Double? {
    guard capturing else { return nil }
    let all = links.values.reduce(UInt64(0)) { $0 + $1.rx + $1.tx }
    let relayed = managed.values.reduce(UInt64(0)) { $0 + $1.rx + $1.tx }
    return all > 0 ? Double(relayed) / Double(all) : nil
  }

  /// The snapshot's counters: the loop's packets, the director's flows, the UDP sessions.
  static func counters(loop: EngineCounters, director: EngineCounters, udp: EngineCounters) -> EngineCounters {
    var total = loop
    total.malformedPackets += director.malformedPackets
    total.unsupportedProtocol += director.unsupportedProtocol
    total.flowLimitHits += director.flowLimitHits + udp.flowLimitHits
    total.loopDrops += director.loopDrops
    total.tcpFlows += director.tcpFlows
    total.udpSessions += udp.udpSessions
    return total
  }
}
