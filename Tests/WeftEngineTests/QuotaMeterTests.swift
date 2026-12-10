import Testing
import WeftCore

@testable import WeftEngine

/// The pure counting of `QuotaMeter`, one link (Wi-Fi) with a 1 000-byte daily quota.
@Suite @EngineActor struct QuotaMeterTests {
  private static let day: @EngineActor (QuotaPeriod) -> Int64 = { _ in 100 }

  private func profile(used: UInt64) -> LinkProfile {
    var profile = LinkProfile(key: wifi.profileKey)
    profile.quota = Quota(bytes: 1_000, period: .day)
    profile.quotaUsed = used
    profile.quotaPeriodStart = 100
    return profile
  }

  /// Counts one tick of Wi-Fi's rx counter; returns whether the profiles are to be saved at once.
  @discardableResult private func count(
    _ meter: inout QuotaMeter, rx: UInt64, tx: UInt64 = 0, at second: Int,
    periodStart: (@EngineActor (QuotaPeriod) -> Int64)? = Self.day, profiles: inout [LinkProfile]
  ) -> Bool {
    meter.count(
      ["en1": ByteCounts(rx: rx, tx: tx)], of: [wifi], in: &profiles, periodStart: periodStart,
      at: Instant(.seconds(second)))
  }

  @Test func newPeriodResetsTheCount() {
    var meter = QuotaMeter()
    var profiles = [profile(used: 900)]
    count(&meter, rx: 0, at: 0, profiles: &profiles)
    let save = count(&meter, rx: 200, at: 1, periodStart: { _ in 200 }, profiles: &profiles)
    #expect(profiles[0].quotaUsed == 200 && profiles[0].quotaPeriodStart == 200 && save)
  }

  @Test func counterGoingBackwardsAddsNothing() {
    var meter = QuotaMeter()
    var profiles = [profile(used: 0)]
    count(&meter, rx: 5_000, tx: 5_000, at: 0, profiles: &profiles)
    count(&meter, rx: 10, tx: 6_000, at: 1, profiles: &profiles)
    #expect(profiles[0].quotaUsed == 1_000)  // rx was re-created and adds 0; tx grew by 1 000
    count(&meter, rx: 100, tx: 6_000, at: 2, profiles: &profiles)
    #expect(profiles[0].quotaUsed == 1_090)  // the new counter counts on from its new baseline
  }

  @Test func reachingTheLimitSavesAtOnce() {
    var meter = QuotaMeter()
    var profiles = [profile(used: 900)]
    count(&meter, rx: 0, at: 0, profiles: &profiles)
    #expect(!count(&meter, rx: 50, at: 1, profiles: &profiles))  // 950: plain progress, throttled
    #expect(count(&meter, rx: 100, at: 2, profiles: &profiles))  // exactly the limit: at once
    #expect(profiles[0].quotaUsed == 1_000)
  }

  @Test func progressIsSavedAtMostOnceAMinute() {
    var meter = QuotaMeter()
    var profiles = [profile(used: 0)]
    var saves: [Int] = []
    // One byte per tick, far from the limit: only the throttle decides when to save.
    for second in 0...125 where count(&meter, rx: UInt64(second), at: second, profiles: &profiles) {
      saves.append(second)
    }
    #expect(saves == [60, 120])
    #expect(profiles[0].quotaUsed == 125)
  }

  @Test func nothingIsCountedWithoutAPeriodStart() {
    var meter = QuotaMeter()
    var profiles = [profile(used: 0)]
    count(&meter, rx: 0, at: 0, periodStart: nil, profiles: &profiles)
    #expect(!count(&meter, rx: 100, tx: 100, at: 1, periodStart: nil, profiles: &profiles))
    #expect(profiles[0].quotaUsed == 0 && profiles[0].quotaPeriodStart == 100)
  }
}
