/// Result of an active probe.
public enum ProbeOutcome: Sendable, Hashable {
  case success(rtt: Duration)
  case captivePortal
  case failure
}

/// Health of one link.
///
/// - Incoming data within `dataMeansHealthy` (5 s) -> `.working` (not out of `.captivePortal`: only a
///   successful probe ends that); a failed probe then means nothing.
/// - `.noInternet` after `failuresForNoInternet` (3) consecutive failures without incoming data; back to
///   `.working` on the first success or on incoming data.
/// - `.noRoute` while the table has no default route on the link (`routeChanged`, called on every refresh);
///   only the route's return ends it, as a link to probe again. Neither data on the interface (a LAN printer)
///   nor a probe that was still in flight says anything about the internet through a link without a route.
/// - Probe due when: the link is new (`.checking`), after a failure, or when the scheduler needs it; never
///   while the link carries data recently; on expensive links not more often than `expensiveProbeInterval`.
public struct HealthPolicy: Sendable {
  public private(set) var health: LinkHealth = .checking
  public private(set) var rtt: Duration?

  private let dataMeansHealthy: Duration
  private let failuresForNoInternet: Int
  private let expensiveProbeInterval: Duration
  /// Time between two probes of a link that does not work; a chosen value, twice `dataMeansHealthy`.
  private let retryInterval: Duration
  private var failures = 0
  private var lastData: Instant?
  private var lastProbeStart: Instant?

  public init(tuning: Tuning) {
    dataMeansHealthy = tuning.dataMeansHealthy
    failuresForNoInternet = tuning.failuresForNoInternet
    expensiveProbeInterval = tuning.expensiveProbeInterval
    retryInterval = tuning.dataMeansHealthy * 2
  }

  public mutating func dataReceived(at now: Instant) {
    guard health != .noRoute else { return }
    lastData = now
    // A portal answers on the link itself (its page, the LAN around it): bytes do not mean the internet is
    // there. Only a probe that gets Apple's own answer ends it.
    guard health != .captivePortal else { return }
    health = .working
    failures = 0
  }

  public mutating func probeFinished(_ outcome: ProbeOutcome, at now: Instant) {
    guard health != .noRoute else { return }
    switch outcome {
    case .success(let measured):
      health = .working
      failures = 0
      rtt = measured
    case .captivePortal:
      health = .captivePortal
    case .failure:
      // A failed probe on a busy link means nothing.
      guard !carriedDataRecently(at: now) else { return }
      failures += 1
      if failures >= failuresForNoInternet { health = .noInternet }
    }
  }

  /// The registry's answer to "is there a default route on the link now?", on every refresh.
  public mutating func routeChanged(hasRoute: Bool) {
    if !hasRoute {
      health = .noRoute
    } else if health == .noRoute {
      health = .checking
      failures = 0
      lastProbeStart = nil  // a link that got its route back is probed at once, like a new one
    }
  }

  /// The engine records every probe it sends; `probeDue` spaces the next one from this moment.
  public mutating func probeStarted(at now: Instant) {
    lastProbeStart = now
  }

  public func probeDue(now: Instant, isExpensive: Bool) -> Bool {
    switch health {
    case .checking, .noInternet, .captivePortal: break
    case .working, .noRoute: return false
    }
    // Data does not end a portal, so it must not hold back the probe that can.
    if health != .captivePortal, carriedDataRecently(at: now) { return false }
    guard let lastProbeStart else { return true }
    let interval = isExpensive ? expensiveProbeInterval : retryInterval
    return now - lastProbeStart >= interval
  }

  private func carriedDataRecently(at now: Instant) -> Bool {
    lastData.map { now - $0 <= dataMeansHealthy } ?? false
  }
}
