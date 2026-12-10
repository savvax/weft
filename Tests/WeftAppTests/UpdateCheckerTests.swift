import Foundation
import Testing

@testable import Weft

/// The pure parts only: the comparison, the JSON and the day rule. Nothing here opens a connection.
struct UpdateCheckerTests {
  @Test func newerByNumericComponents() {
    #expect(UpdateChecker.isNewer(tag: "v1.10.0", than: "1.9.9"))
    #expect(UpdateChecker.isNewer(tag: "1.2", than: "1.1.9"))
    #expect(UpdateChecker.isNewer(tag: "1.2.3", than: "1.2"))
  }

  @Test func equalIsNotNewer() {
    #expect(!UpdateChecker.isNewer(tag: "v1.2.3", than: "1.2.3"))
    #expect(!UpdateChecker.isNewer(tag: "1.2", than: "1.2.0"))
    #expect(!UpdateChecker.isNewer(tag: "1.9.9", than: "1.10.0"))
  }

  @Test func malformedIsNeverNewer() {
    #expect(!UpdateChecker.isNewer(tag: "release", than: "1.0"))
    #expect(!UpdateChecker.isNewer(tag: "v1.2.3-beta1", than: "1.2.3"))
    #expect(!UpdateChecker.isNewer(tag: "v1.2.3", than: ""))  // not running from a bundle
    #expect(!UpdateChecker.isNewer(tag: "v", than: "1.0"))
    #expect(!UpdateChecker.isNewer(tag: "1..2", than: "1.0"))
  }

  @Test func parsesTheLatestRelease() throws {
    let json = """
      {
        "url": "https://api.github.com/repos/weft/weft/releases/7",
        "html_url": "https://github.com/weft/weft/releases/tag/v1.2.3",
        "tag_name": "v1.2.3",
        "name": "Weft 1.2.3",
        "draft": false,
        "prerelease": false
      }
      """
    let release = try #require(UpdateChecker.latestRelease(in: Data(json.utf8)))
    #expect(release.tag == "v1.2.3")
    #expect(release.page == URL(string: "https://github.com/weft/weft/releases/tag/v1.2.3"))
    #expect(UpdateChecker.latestRelease(in: Data(#"{"tag_name": "v1.2.3"}"#.utf8)) == nil)
    #expect(UpdateChecker.latestRelease(in: Data("[]".utf8)) == nil)
    #expect(UpdateChecker.version("v1.2.3") == "1.2.3")
    #expect(UpdateChecker.version("1.2.3") == "1.2.3")
  }

  @Test func atMostOnceADay() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(UpdateChecker.isDue(lastCheck: nil, now: now))
    #expect(!UpdateChecker.isDue(lastCheck: now, now: now))
    #expect(!UpdateChecker.isDue(lastCheck: now.addingTimeInterval(-UpdateChecker.interval + 1), now: now))
    #expect(UpdateChecker.isDue(lastCheck: now.addingTimeInterval(-UpdateChecker.interval), now: now))
  }

  /// With the setting off the check is a no-op, whatever the repository: nothing is stored, nothing asked.
  @Test func withTheSettingOffNothingHappens() throws {
    let suite = "UpdateCheckerTests.withTheSettingOffNothingHappens"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let checker = UpdateChecker(defaults: defaults, currentVersion: "0.1.0")
    checker.check(enabled: false) { _, _ in Issue.record("checked with the setting off") }
    #expect(defaults.object(forKey: UpdateChecker.lastCheckKey) == nil)
  }
}
