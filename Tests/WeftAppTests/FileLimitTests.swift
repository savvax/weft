import Darwin
import Testing

@testable import Weft

struct FileLimitTests {
  /// `RLIM_INFINITY` is a C macro Swift cannot import.
  private static let unlimited = rlim_t(0x7fff_ffff_ffff_ffff)

  @Test func clampsToHardLimitAndKernelMaximum() {
    #expect(fileLimit(soft: 256, hard: 1_000_000, maxPerProcess: nil) == 65_536)
    #expect(fileLimit(soft: 256, hard: 1_000_000, maxPerProcess: 10_240) == 10_240)
    #expect(fileLimit(soft: 256, hard: 10_000, maxPerProcess: 1_000_000) == 10_000)
    #expect(fileLimit(soft: 256, hard: Self.unlimited, maxPerProcess: 10_240) == 10_240)
  }

  @Test func neverLowersWhatTheProcessAlreadyHas() {
    #expect(fileLimit(soft: 70_000, hard: 1_000_000, maxPerProcess: nil) == 70_000)
    #expect(fileLimit(soft: 256, hard: 200, maxPerProcess: nil) == 256)
  }
}
