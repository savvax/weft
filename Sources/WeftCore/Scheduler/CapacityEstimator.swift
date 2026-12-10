import WeftShared

extension Duration {
  /// Length in seconds.
  var seconds: Double {
    let (s, a) = components
    return Double(s) + Double(a) / 1e18
  }
}

/// Capacity estimate per link, download and upload separately. Raised at once when a sample
/// exceeds it; lowered only after `capacityDecreaseAfter` of consecutive samples under bulk load that stay
/// below the threshold, to the highest rate seen in that window; a link under bulk load at or above the
/// threshold is confirmed. Values from `set` start unverified. Links with a manual capacity are left alone.
struct CapacityEstimator: Sendable {
  /// Consecutive qualifying samples of one direction.
  private struct Window {
    var elapsed: Duration = .zero
    var highest: Double
  }

  private struct Direction: Sendable {
    var value: Double
    var window: Window?

    /// Applies one sample; true when this measurement raised, lowered or confirmed the value.
    mutating func observe(measured: Double, activeFlows: Int, interval: Duration, tuning: Tuning) -> Bool {
      if measured > value {
        // Up at once - but a direction without a value takes one only from a bulk group: a single flow's
        // rate, or the ACKs of a download, is demand, not capacity, and would read as a 100% load.
        guard value > 0 || activeFlows >= tuning.bulkGroupSize else { return false }
        value = measured
        window = nil
        return true
      }
      // Without bulk load a low rate says nothing about capacity; a zero value has nothing to confirm.
      guard activeFlows >= tuning.bulkGroupSize, value > 0 else {
        window = nil
        return false
      }
      if measured < value * tuning.loadThreshold {
        var w = window ?? Window(highest: measured)
        w.elapsed += interval
        w.highest = max(w.highest, measured)
        if w.elapsed >= tuning.capacityDecreaseAfter {
          value = w.highest
          window = nil
          return true
        }
        window = w
        return false
      }
      window = nil
      return true
    }
  }

  private struct Estimate: Sendable {
    var down: Direction
    var up: Direction
    var verified: Bool
    var rate: Rate { Rate(down: down.value, up: up.value) }
  }

  private let tuning: Tuning
  private var estimates: [LinkID: Estimate] = [:]

  init(tuning: Tuning) { self.tuning = tuning }

  func capacity(of link: LinkID) -> Rate? { estimates[link]?.rate }

  /// True once a measurement raised, lowered or confirmed the estimate.
  func isVerified(_ link: LinkID) -> Bool { estimates[link]?.verified ?? false }

  /// Initial value from calibration or the per-network cache: replaces any estimate, unverified.
  mutating func set(_ rate: Rate, for link: LinkID) {
    estimates[link] = Estimate(
      down: Direction(value: rate.down, window: nil), up: Direction(value: rate.up, window: nil),
      verified: false)
  }

  /// The link went away: what was learned belonged to the network it was on, so the next one starts from
  /// the per-network cache or unknown.
  mutating func forget(_ link: LinkID) { estimates[link] = nil }

  /// One sample of one link: `measured` is the interface rate over the sample, `activeDown` / `activeUp`
  /// the flows of bulk groups on the link that moved bytes in that direction. A sample
  /// without bytes is skipped.
  mutating func observe(
    link: LinkState, measured: Rate, activeDown: Int, activeUp: Int, interval: Duration
  ) {
    guard link.manualCapacity == nil else { return }
    guard var estimate = estimates[link.id] else {
      // No estimate: only a bulk group's measurement becomes the estimate ("up at once"). A trickle (LAN,
      // mDNS, a few packets) says nothing about capacity, so the link stays unknown and keeps its
      // exploration flows.
      let group = tuning.bulkGroupSize
      guard activeDown >= group || activeUp >= group else { return }
      estimates[link.id] = Estimate(
        down: Direction(value: activeDown >= group ? measured.down : 0, window: nil),
        up: Direction(value: activeUp >= group ? measured.up : 0, window: nil), verified: true)
      return
    }
    let down = estimate.down.observe(
      measured: measured.down, activeFlows: activeDown, interval: interval, tuning: tuning)
    let up = estimate.up.observe(measured: measured.up, activeFlows: activeUp, interval: interval, tuning: tuning)
    if down || up { estimate.verified = true }
    estimates[link.id] = estimate
  }
}
