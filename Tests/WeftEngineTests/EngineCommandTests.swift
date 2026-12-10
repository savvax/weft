import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Commands change the persistent state, which is saved at once.
@Suite @EngineActor struct EngineCommandTests {
  @Test func linkCommandsEditTheProfileOfThatNetwork() throws {
    let h = Harness()
    h.engine.handle(.setRole(linkName: "en1", .overflow))
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(20, 5)))
    h.engine.handle(.setQuota(linkName: "en1", Quota(bytes: 1 << 30, period: .month)))
    h.engine.handle(.allowDuplicate(linkName: "en1", true))
    let profile = try #require(h.store.state.profiles.first { $0.key == wifi.profileKey })
    #expect(profile.role == .overflow && profile.manualCapacity == .mbps(20, 5))
    #expect(profile.quota == Quota(bytes: 1 << 30, period: .month) && profile.allowDuplicate)
    #expect(h.store.state.profiles.count == 1 && h.store.saves == 4)
    #expect(h.engine.snapshot.links.map(\.role) == [.active, .overflow])  // links follow at once
  }

  @Test func clearingALinkSettingKeepsTheProfile() {
    let h = Harness()
    h.engine.handle(.setRole(linkName: "en0", .reserve))
    h.engine.handle(.setRole(linkName: "en0", nil))
    #expect(h.store.state.profiles.count == 1 && h.store.state.profiles[0].role == nil)
    #expect(h.engine.snapshot.links.first?.role == .active)
  }

  @Test func unknownLinkChangesNothing() {
    let h = Harness()
    h.engine.handle(.setRole(linkName: "en7", .off))
    #expect(h.store.state.profiles.isEmpty && h.engine.snapshot.links.map(\.role) == [.active, .active])
  }

  @Test func rulesAreReplacedById() throws {
    let h = Harness()
    let lan = try #require(CIDR("10.0.0.0/8"))
    h.engine.handle(.addRule(Rule(id: 1, match: .domain(suffix: "example.com"), action: .primary)))
    h.engine.handle(.addRule(Rule(id: 2, match: .address(lan, port: nil), action: .distribute)))
    h.engine.handle(.addRule(Rule(id: 1, match: .domain(suffix: "example.org"), action: .downloader)))
    h.engine.handle(.removeRule(id: 2))
    #expect(h.engine.snapshot.rules.map(\.id) == [1])
    #expect(h.engine.snapshot.rules[0].action == .downloader)
    #expect(h.store.state.rules == h.engine.snapshot.rules)
  }

  @Test func settingsAndOnboardingPersist() {
    let h = Harness()
    var settings = Settings()
    settings.activeProbe = false
    h.engine.handle(.updateSettings(settings))
    h.engine.handle(.completeOnboarding)
    #expect(h.engine.snapshot.settings == settings && h.engine.snapshot.onboardingDone)
    #expect(h.store.state.settings.activeProbe == false && h.store.state.onboardingDone)
  }

  @Test func decisionLogComesOnceAndIgnoredCommandsDoNothing() {
    let h = Harness()
    h.snapshots = []
    h.engine.handle(.fetchDecisionLog)
    #expect(h.snapshots.count == 1 && h.snapshots.last?.decisionLog == [])
    h.engine.setListening(true)
    #expect(h.snapshots.last?.decisionLog == nil)
    let saves = h.store.saves
    h.snapshots = []
    h.engine.handle(.calibrate)
    h.engine.handle(.installHelper)
    h.engine.handle(.uninstallHelper)
    #expect(h.snapshots.isEmpty && h.store.saves == saves)
  }

  @Test func everyCommandPushesASnapshot() {
    let h = Harness()
    h.snapshots = []
    h.engine.handle(.setRole(linkName: "en0", .reserve))
    h.engine.handle(.setEnabled(false))  // already off: still pushed
    #expect(h.snapshots.count == 2 && h.snapshots.last?.links.first?.role == .reserve)
  }

  @Test func stateIsLoadedAtStart() {
    var stored = PersistentState()
    stored.onboardingDone = true
    stored.rules = [Rule(id: 7, match: .domain(suffix: "example.com"), action: .primary)]
    let ports = EnginePorts(
      helper: FakeHelper(), routes: FakeRoutes(), links: FakeLinks(), tcp: FakeTcp(), datagrams: FakeDatagrams(),
      probe: FakeProbe(), store: FakeStore(stored))
    let engine = Engine(ports: ports, tuning: .standard, now: { .zero })
    #expect(!engine.snapshot.onboardingDone)
    engine.start()
    #expect(engine.snapshot.onboardingDone && engine.snapshot.rules.count == 1)
  }
}
