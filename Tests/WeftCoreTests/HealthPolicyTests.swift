import Testing

@testable import WeftCore

/// Link health on `HealthPolicy` alone.
@Suite struct HealthPolicyTests {
  private func at(_ seconds: Int) -> Instant { Instant(.seconds(seconds)) }
  private var policy: HealthPolicy { HealthPolicy(tuning: .standard) }

  @Test func startsCheckingWithoutRtt() {
    let p = policy
    #expect(p.health == .checking)
    #expect(p.rtt == nil)
  }

  @Test func dataMeansWorking() {
    var p = policy
    p.probeFinished(.failure, at: at(0))
    p.dataReceived(at: at(1))
    #expect(p.health == .working)
  }

  /// A review finding: the portal's own page and LAN chatter arrive as data, which turned a portal into
  /// "working" within a second and stopped the probes. Data leaves a portal as it is and does not hold back
  /// the next probe; a successful probe ends it.
  @Test func dataDoesNotEndACaptivePortal() {
    var p = policy
    p.probeStarted(at: at(0))
    p.probeFinished(.captivePortal, at: at(0))
    p.dataReceived(at: at(1))
    #expect(p.health == .captivePortal)
    p.dataReceived(at: at(10))
    #expect(p.probeDue(now: at(11), isExpensive: false))
    p.probeFinished(.success(rtt: .milliseconds(20)), at: at(11))
    #expect(p.health == .working)
  }

  @Test func threeFailuresWithoutDataMeanNoInternet() {
    var p = policy
    p.probeFinished(.failure, at: at(0))
    #expect(p.health == .checking)
    p.probeFinished(.failure, at: at(10))
    #expect(p.health == .checking)
    p.probeFinished(.failure, at: at(20))
    #expect(p.health == .noInternet)
    p.probeFinished(.failure, at: at(30))
    #expect(p.health == .noInternet)
  }

  /// A failed probe counts from 5 s after the last data, not before.
  @Test func failureWhileDataFlowsIsIgnored() {
    var p = policy
    p.dataReceived(at: at(0))
    for second in [1, 2, 3, 4, 5] { p.probeFinished(.failure, at: at(second)) }
    #expect(p.health == .working)
    for second in [6, 16] {
      p.probeFinished(.failure, at: at(second))
      #expect(p.health == .working)
    }
    p.probeFinished(.failure, at: at(26))
    #expect(p.health == .noInternet)
  }

  @Test func successRestoresWorkingAndRtt() {
    var p = policy
    for second in [0, 10, 20] { p.probeFinished(.failure, at: at(second)) }
    #expect(p.health == .noInternet)
    p.probeFinished(.success(rtt: .milliseconds(42)), at: at(30))
    #expect(p.health == .working)
    #expect(p.rtt == .milliseconds(42))
    // The failure count started over: three new failures are needed.
    p.probeFinished(.failure, at: at(40))
    p.probeFinished(.failure, at: at(50))
    #expect(p.health == .working)
    p.probeFinished(.failure, at: at(60))
    #expect(p.health == .noInternet)
  }

  @Test func dataRestoresNoInternet() {
    var p = policy
    for second in [0, 10, 20] { p.probeFinished(.failure, at: at(second)) }
    p.dataReceived(at: at(25))
    #expect(p.health == .working)
  }

  @Test func captivePortal() {
    var p = policy
    p.probeFinished(.captivePortal, at: at(0))
    #expect(p.health == .captivePortal)
    #expect(p.rtt == nil)
    p.probeFinished(.success(rtt: .milliseconds(10)), at: at(10))
    #expect(p.health == .working)
    p.probeFinished(.captivePortal, at: at(20))
    #expect(p.health == .captivePortal)
    p.dataReceived(at: at(21))
    #expect(p.health == .captivePortal)  // only a probe ends a portal: see dataDoesNotEndACaptivePortal
  }

  @Test func routeLossAndReturn() {
    var p = policy
    p.probeFinished(.failure, at: at(0))
    p.probeFinished(.failure, at: at(10))
    p.routeChanged(hasRoute: false)
    #expect(p.health == .noRoute)
    #expect(!p.probeDue(now: at(11), isExpensive: false))
    p.routeChanged(hasRoute: true)
    #expect(p.health == .checking)  // and the two failures are forgotten
    p.probeFinished(.failure, at: at(12))
    p.probeFinished(.failure, at: at(22))
    #expect(p.health == .checking)
    p.probeFinished(.failure, at: at(32))
    #expect(p.health == .noInternet)
    p.routeChanged(hasRoute: true)  // a route that stays is no change
    #expect(p.health == .noInternet)
  }

  /// Regression: nothing but the route's return ends `.noRoute` - not data on the interface (a LAN printer)
  /// and not a probe that was in flight when the route went; the return probes at once.
  @Test func noRouteIsKeptUntilTheRouteReturns() {
    var p = policy
    p.probeStarted(at: at(0))
    p.routeChanged(hasRoute: false)
    p.dataReceived(at: at(1))
    p.probeFinished(.success(rtt: .milliseconds(1)), at: at(2))
    p.probeFinished(.failure, at: at(12))
    #expect(p.health == .noRoute && p.rtt == nil)
    #expect(!p.probeDue(now: at(100), isExpensive: false))
    p.routeChanged(hasRoute: true)
    #expect(p.health == .checking && p.probeDue(now: at(12), isExpensive: false))
  }

  @Test func newLinkIsProbedAtOnceThenEveryTenSeconds() {
    var p = policy
    #expect(p.probeDue(now: at(0), isExpensive: false))
    p.probeStarted(at: at(0))
    p.probeFinished(.failure, at: at(1))
    #expect(!p.probeDue(now: at(9), isExpensive: false))
    #expect(p.probeDue(now: at(10), isExpensive: false))
  }

  @Test func workingLinkIsNotProbed() {
    var p = policy
    p.dataReceived(at: at(0))
    #expect(!p.probeDue(now: at(100), isExpensive: false))
    var q = policy
    q.probeFinished(.success(rtt: .milliseconds(1)), at: at(0))
    #expect(!q.probeDue(now: at(100), isExpensive: false))
  }

  @Test func brokenLinksStayOnTheRetrySchedule() {
    var p = policy
    for second in [0, 10, 20] {
      #expect(p.probeDue(now: at(second), isExpensive: false))
      p.probeStarted(at: at(second))
      p.probeFinished(.failure, at: at(second + 1))
    }
    #expect(p.health == .noInternet)
    #expect(!p.probeDue(now: at(29), isExpensive: false))
    #expect(p.probeDue(now: at(30), isExpensive: false))
    var q = policy
    q.probeStarted(at: at(0))
    q.probeFinished(.captivePortal, at: at(1))
    #expect(!q.probeDue(now: at(5), isExpensive: false))
    #expect(q.probeDue(now: at(10), isExpensive: false))
  }

  /// Data behind a portal or on a LAN keeps the link busy: no probe while it flows, and never during
  /// the transfer on an expensive link.
  @Test func busyLinkIsNeverProbed() {
    var p = policy
    p.probeStarted(at: at(0))
    p.dataReceived(at: at(1))
    p.probeFinished(.captivePortal, at: at(2))
    #expect(p.health == .captivePortal)
    #expect(!p.probeDue(now: at(6), isExpensive: false))  // 5 s after the data
    #expect(!p.probeDue(now: at(7), isExpensive: false))  // retry interval not over
    #expect(p.probeDue(now: at(10), isExpensive: false))
    #expect(!p.probeDue(now: at(10), isExpensive: true))
  }

  @Test func expensiveLinkIsProbedAtMostEveryFiveMinutes() {
    var p = policy
    #expect(p.probeDue(now: at(0), isExpensive: true))
    p.probeStarted(at: at(0))
    p.probeFinished(.failure, at: at(1))
    #expect(!p.probeDue(now: at(10), isExpensive: true))
    #expect(!p.probeDue(now: at(299), isExpensive: true))
    #expect(p.probeDue(now: at(300), isExpensive: true))
    #expect(p.probeDue(now: at(10), isExpensive: false))  // the same policy on a free link
  }
}
