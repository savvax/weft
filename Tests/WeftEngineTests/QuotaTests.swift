import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Quota through the engine facade: a 1 MB daily quota on Wi-Fi (en1).
@Suite @EngineActor struct QuotaTests {
  private let mb: UInt64 = 1_000_000
  private let day: Int64 = 1_735_689_600
  private let en2 = InterfaceID("en2", index: 6)

  /// The quota on en1, with the day start and a zero baseline for its counter (the first tick only stores it).
  private func quota(_ h: Harness) {
    h.engine.periodStart = { _ in self.day }
    h.engine.handle(.setQuota(linkName: "en1", Quota(bytes: mb, period: .day)))
    h.links.bytes = ["en1": ByteCounts(rx: 0, tx: 0)]
  }

  /// A third link, so Weft keeps aggregating while en1 is reserve.
  private func addThirdLink(_ h: Harness) {
    let usb = LinkFacts(
      id: en2, kind: .ethernet, hardwarePort: "USB Ethernet", subnet4: CIDR("10.0.0.0/28"),
      gateway4: IPAddress("10.0.0.1"), gatewayMAC: "aa:aa:aa:aa:aa:03")
    h.links.set([ethernet, wifi, usb])
    h.routes.set(RoutingTable(physicalRoutes + [route("0.0.0.0/0", en2, gateway: "10.0.0.1", scoped: true)]))
  }

  private func row(_ h: Harness, _ name: String) throws -> LinkStatus {
    try #require(h.engine.snapshot.links.first { $0.name == name })
  }

  private func storedProfile(_ h: Harness) throws -> LinkProfile {
    try #require(h.store.state.profiles.first { $0.key == wifi.profileKey })
  }

  @Test func usedUpQuotaMakesTheLinkReserve() throws {
    let h = Harness()
    addThirdLink(h)
    quota(h)
    h.capture()
    // A flow dialled through en1 (the retry after en0 failed), to see that it is not cut.
    let first = try #require(h.syn())
    h.tcp.fail(first.id, .linkDown)
    let second = try #require(h.tcp.dials.last)
    #expect(second.interface == en1)
    let out = FakeStream()
    h.tcp.connect(second.id, out)
    let inbound = FakeStream()
    if let rewritten = h.tun.takeWritten().last { h.tcp.accept(inbound, from: rewritten.sourceEndpoint) }
    h.tick()  // the counters' baseline
    h.links.bytes = ["en1": ByteCounts(rx: mb, tx: 0)]  // exactly the quota
    h.tick()
    let en1 = try row(h, "en1")
    #expect(en1.role == .reserve && en1.reason == .quotaExhausted && en1.userRole == nil)
    #expect(!out.isGone && !inbound.isGone)  // existing flows stay
    #expect(try #require(h.syn(from: Endpoint(app.address, 2))).interface == en0)  // new ones avoid en1
    let stored = try storedProfile(h)
    #expect(stored.quotaUsed == mb && stored.quotaPeriodStart == day)  // exhaustion is saved at once
  }

  @Test func newPeriodMakesTheLinkActiveAgain() throws {
    let h = Harness()
    quota(h)
    h.tick()
    h.links.bytes = ["en1": ByteCounts(rx: mb, tx: 0)]
    h.tick()
    #expect(try row(h, "en1").reason == .quotaExhausted)
    h.engine.periodStart = { _ in self.day + 86_400 }
    h.links.bytes = ["en1": ByteCounts(rx: mb + 1_000, tx: 0)]
    h.tick()
    let en1 = try row(h, "en1")
    #expect(en1.role == .active && en1.reason != .quotaExhausted)
    let stored = try storedProfile(h)
    #expect(stored.quotaUsed == 1_000 && stored.quotaPeriodStart == day + 86_400)
  }

  @Test func removingTheQuotaClearsTheState() throws {
    let h = Harness()
    quota(h)
    h.tick()
    h.links.bytes = ["en1": ByteCounts(rx: mb, tx: 0)]
    h.tick()
    #expect(try row(h, "en1").role == .reserve)
    h.engine.handle(.setQuota(linkName: "en1", nil))
    #expect(try row(h, "en1").role == .active)
  }

  @Test func nothingIsCountedWithoutAPeriodStart() throws {
    let h = Harness()
    h.engine.handle(.setQuota(linkName: "en1", Quota(bytes: mb, period: .day)))
    h.links.bytes = ["en1": ByteCounts(rx: 0, tx: 0)]
    let saves = h.store.saves
    h.tick()
    h.links.bytes = ["en1": ByteCounts(rx: 10 * mb, tx: 0)]
    h.tick()
    let en1 = try row(h, "en1")
    #expect(en1.role == .active && en1.reason != .quotaExhausted)
    let stored = try storedProfile(h)
    #expect(h.store.saves == saves && stored.quotaUsed == 0)
  }

  @Test func progressIsSavedOnceAMinute() throws {
    let h = Harness()
    quota(h)
    h.tick()
    let saves = h.store.saves
    for second in 2...60 {
      h.links.bytes = ["en1": ByteCounts(rx: UInt64(second) * 100, tx: 0)]
      h.tick()
    }
    #expect(h.store.saves == saves)  // the first minute: nothing to write
    h.links.bytes = ["en1": ByteCounts(rx: 6_100, tx: 0)]
    h.tick()
    let stored = try storedProfile(h)
    #expect(h.store.saves == saves + 1 && stored.quotaUsed == 6_100)
  }
}
