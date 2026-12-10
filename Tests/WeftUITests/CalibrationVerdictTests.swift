import Testing
import WeftCore

@testable import WeftUI

/// The speeds add up from 90% of the alone sum, and only the download decides.
struct CalibrationVerdictTests {
  private static let alone = ["en0": Rate.mbps(100, 10), "en1": Rate.mbps(100, 10)]

  private static func measured(_ together: Rate?) -> CalibrationReport {
    CalibrationReport(phase: together == nil ? .running : .finished, alone: alone, together: together)
  }

  @Test func ninetyPercentOfTheSumStillAddsUp() {
    #expect(speedsAddUp(Self.measured(.mbps(180, 18))) == true)
    #expect(speedsAddUp(Self.measured(.mbps(179, 18))) == false)
    #expect(speedsAddUp(Self.measured(.mbps(200, 20))) == true)
  }

  @Test func onlyTheDownloadDecides() {
    #expect(speedsAddUp(Self.measured(.mbps(190, 5))) == true)
    #expect(speedsAddUp(Self.measured(.mbps(100, 18))) == false)
  }

  @Test func noVerdictBeforeTheTogetherStep() {
    #expect(speedsAddUp(Self.measured(nil)) == nil)
    #expect(speedsAddUp(CalibrationReport(phase: .running, alone: ["en0": .mbps(100, 10)])) == nil)
    #expect(speedsAddUp(CalibrationReport(phase: .failed)) == nil)
  }
}
