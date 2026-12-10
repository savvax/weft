import Testing
import WeftShared

@testable import WeftCore

/// `swarmDestinations` distinct destinations within `swarmWindow` make a session a swarm, and it
/// stays one.
@Suite struct SwarmDetectorTests {
  private func peer(_ i: Int) -> Endpoint {
    Endpoint(.v4(UInt32(0x0A00_0000) + UInt32(i)), UInt16(6881 + i % 1000))
  }

  private func at(_ seconds: Double) -> Instant { Instant(.seconds(seconds)) }

  /// Records each destination `step` seconds apart starting at `start`; true if any record made a swarm.
  private func record(
    _ detector: inout SwarmDetector, _ destinations: Range<Int>, from start: Double = 0, every step: Double
  ) -> Bool {
    var swarm = false
    for i in destinations {
      let now = at(start + Double(i) * step)
      swarm = detector.record(peer(i), now: now) || swarm
    }
    return swarm
  }

  @Test func sixteenDistinctDestinationsWithinTenSeconds() {
    var detector = SwarmDetector(tuning: .standard)
    #expect(record(&detector, 0..<15, every: 0.5) == false)
    let last = detector.record(peer(15), now: at(7.5))
    #expect(last)
  }

  @Test func spreadOverTwentySecondsIsNotASwarm() {
    var detector = SwarmDetector(tuning: .standard)
    #expect(record(&detector, 0..<16, every: 1.3) == false)
    #expect(record(&detector, 16..<100, every: 1.3) == false)
  }

  @Test func stickyOnceASwarm() {
    var detector = SwarmDetector(tuning: .standard)
    #expect(record(&detector, 0..<16, every: 0.5))
    let later = detector.record(peer(0), now: at(3600))
    #expect(later)
    let muchLater = detector.record(peer(5000), now: at(7200))
    #expect(muchLater)
  }

  @Test func repeatedDestinationsCountOnce() {
    var detector = SwarmDetector(tuning: .standard)
    for i in 0..<100 {
      let swarm = detector.record(peer(7), now: at(Double(i) * 0.1))
      #expect(swarm == false)
    }
  }

  /// A destination exactly `swarmWindow` old is still inside; an older one is forgotten and counts again.
  @Test func theWindowBoundary() {
    var edge = SwarmDetector(tuning: .standard)
    #expect(record(&edge, 1..<16, every: 0.5) == false)
    let exactlyWindow = edge.record(peer(0), now: at(10))
    #expect(exactlyWindow)
    var late = SwarmDetector(tuning: .standard)
    #expect(record(&late, 0..<15, every: 0.5) == false)
    let allForgotten = late.record(peer(15), now: at(17.5))
    #expect(allForgotten == false)
    #expect(record(&late, 0..<15, from: 18, every: 0.5))
  }

  @Test func tuningDecides() {
    var tuning = Tuning.standard
    tuning.swarmDestinations = 3
    tuning.swarmWindow = .seconds(1)
    var detector = SwarmDetector(tuning: tuning)
    #expect(record(&detector, 0..<2, every: 0.6) == false)
    let forgotten = detector.record(peer(2), now: at(1.3))
    #expect(forgotten == false)
    let third = detector.record(peer(3), now: at(1.4))
    #expect(third)
  }
}
