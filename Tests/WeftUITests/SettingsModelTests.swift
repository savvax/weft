import Foundation
import Testing
import WeftCore

@testable import WeftUI

/// The intents that came with the settings window: each sends exactly its command, nothing else.
@Suite @MainActor struct SettingsModelTests {
  @Test func eachSettingsIntentSendsExactlyItsCommand() {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    let capacity = Rate.mbps(332, 11)
    m.setManualCapacity(linkName: "en0", capacity)
    #expect(b.sent == [.setManualCapacity(linkName: "en0", capacity)])
    b.sent = []
    m.setManualCapacity(linkName: "en0", nil)
    #expect(b.sent == [.setManualCapacity(linkName: "en0", nil)])
    b.sent = []
    let quota = Quota(bytes: 1_500_000_000, period: .day)
    m.setQuota(linkName: "en1", quota)
    #expect(b.sent == [.setQuota(linkName: "en1", quota)])
    b.sent = []
    m.allowDuplicate(linkName: "en1", true)
    #expect(b.sent == [.allowDuplicate(linkName: "en1", true)])
    b.sent = []
    let rule = Rule(id: 7, match: .domain(suffix: "example.com"), action: .primary, strict: true)
    m.addRule(rule)
    #expect(b.sent == [.addRule(rule)])
    b.sent = []
    m.removeRule(id: 7)
    #expect(b.sent == [.removeRule(id: 7)])
    b.sent = []
    var settings = Settings()
    settings.updateCheck = true
    m.updateSettings(settings)
    #expect(b.sent == [.updateSettings(settings)])
    b.sent = []
    m.calibrate()
    #expect(b.sent == [.calibrate])
    b.sent = []
    m.fetchDecisionLog()
    #expect(b.sent == [.fetchDecisionLog])
    b.sent = []
    m.completeOnboarding()
    #expect(b.sent == [.completeOnboarding])
    #expect(b.listening.isEmpty)
  }

  /// The Links tab needs a draft per link before it renders; later snapshots must not replace a draft the
  /// user is typing in.
  @Test func everyNewLinkGetsOneDraftThatSurvivesLaterSnapshots() {
    let m = AppModel(backend: SpyBackend())
    m.apply(PreviewBackend.working)
    let first = m.linkDrafts["en0"]
    // The user stored no role: the picker shows "default", not the engine's effective `.active`.
    #expect(first?.role == nil)
    m.apply(PreviewBackend.working)
    #expect(m.linkDrafts.count == 2)
    #expect(m.linkDrafts["en0"] === first)
  }

  /// What the backend found is kept for the General tab; nothing is sent.
  @Test func updateFoundByTheBackendIsKeptForTheGeneralTab() throws {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    let page = try #require(URL(string: "https://github.com/weft/weft/releases/tag/v1.2.3"))
    m.updateAvailable(version: "1.2.3", page: page)
    #expect(m.availableUpdate?.version == "1.2.3")
    #expect(m.availableUpdate?.page == page)
    #expect(b.sent.isEmpty)
  }
}
