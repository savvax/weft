import Foundation
import Testing
import WeftCore

@testable import Weft

struct PeriodStartTests {
  /// 2023-11-14 22:30:00 UTC.
  private static let date = Date(timeIntervalSince1970: 1_700_001_000)

  private func calendar(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  @Test func dayStartsAtLocalMidnight() {
    // 23:30 at +01:00 on 14 November: that day started at 23:00 UTC on the 13th.
    let plusOne = periodStart(.day, at: Self.date, calendar: calendar(TimeZone(secondsFromGMT: 3_600)!))
    #expect(plusOne == 1_699_916_400)
    // 04:15 at +05:45 on 15 November: that day started at 18:15 UTC on the 14th.
    let kathmandu = periodStart(.day, at: Self.date, calendar: calendar(TimeZone(identifier: "Asia/Kathmandu")!))
    #expect(kathmandu == 1_699_985_700)
  }

  @Test func monthStartsAtLocalFirstMidnight() {
    // 1 November 00:00 at +01:00 is 31 October 23:00 UTC.
    let start = periodStart(.month, at: Self.date, calendar: calendar(TimeZone(secondsFromGMT: 3_600)!))
    #expect(start == 1_698_793_200)
  }
}
