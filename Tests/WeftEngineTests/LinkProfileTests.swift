import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Regression, through the engine: a link's profile follows its network while ARP resolves
/// and expires, and profiles saved under the old keys keep their values. The re-keyed key reaches the
/// file with the next save, so each test saves before it looks at the store.
@Suite @EngineActor struct LinkProfileTests {
  /// Wi-Fi before the gateway's ARP entry exists.
  private var pending: LinkFacts {
    var facts = wifi
    facts.gatewayMAC = nil
    return facts
  }

  /// Wi-Fi on an IPv6-only network.
  private func ipv6Only(gateway: String) -> LinkFacts {
    var facts = wifi
    facts.gateway4 = nil
    facts.gatewayMAC = nil
    facts.gateway6 = IPAddress(gateway)
    return facts
  }

  private func roles(_ h: Harness) -> [LinkRole] { h.engine.snapshot.links.map(\.role) }

  private func row(_ h: Harness, _ name: String) -> LinkStatus? { h.engine.snapshot.links.first { $0.name == name } }

  @Test func roleSetBeforeArpResolvedStaysWithTheNetwork() throws {
    let h = Harness()
    h.links.set([ethernet, pending])
    h.engine.handle(.setRole(linkName: "en1", .reserve))
    let saved = h.store.state.profiles
    #expect(roles(h) == [.active, .reserve] && saved.map(\.key.signature) == ["172.20.10.1|-"])
    // The MAC arrives: the same profile under the new key, not a second one.
    h.links.set([ethernet, wifi])
    #expect(roles(h) == [.active, .reserve] && row(h, "en1")?.userRole == .reserve)
    h.engine.handle(.setQuota(linkName: "en1", Quota(bytes: 1_200, period: .day)))
    #expect(h.store.state.profiles.map(\.key) == [wifi.profileKey])
    // The ARP entry is gone again: still that profile, and a command edits it rather than adding one.
    h.links.set([ethernet, pending])
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(20, 5)))
    let stored = try #require(h.store.state.profiles.first)
    #expect(h.store.state.profiles.count == 1 && stored.key == wifi.profileKey)
    #expect(stored.role == .reserve && stored.manualCapacity == .mbps(20, 5) && stored.quota?.bytes == 1_200)
    // Bytes are counted against it on both sides of the change; the quota is used up once the MAC is
    // back, which saves at once.
    h.engine.periodStart = { _ in 1_735_689_600 }
    h.links.bytes = ["en1": ByteCounts(rx: 0, tx: 0)]
    h.tick()
    h.links.bytes = ["en1": ByteCounts(rx: 1_000, tx: 0)]
    h.tick()
    h.links.set([ethernet, wifi])
    h.links.bytes = ["en1": ByteCounts(rx: 1_500, tx: 0)]
    h.tick()
    #expect(row(h, "en1")?.reason == .quotaExhausted)
    #expect(h.store.state.profiles.count == 1 && h.store.state.profiles[0].quotaUsed == 1_500)
  }

  /// Compatibility: a profile the old format saved as `-|-` (every network without an IPv4 gateway on the
  /// port) is used for such a link after the upgrade and re-keyed to its network.
  @Test func legacyNoGatewayProfileKeepsItsValues() {
    var stored = PersistentState()
    var legacy = LinkProfile(key: LinkProfileKey(hardwarePort: "Wi-Fi", signature: "-|-"))
    legacy.role = .reserve
    legacy.cachedCapacity = .mbps(100, 20)
    stored.profiles = [legacy]
    let h = Harness(stored: stored)
    let home = ipv6Only(gateway: "fe80::1")
    h.links.set([ethernet, home])
    #expect(roles(h) == [.active, .reserve])
    h.engine.handle(.setRole(linkName: "en1", .reserve))
    #expect(h.store.state.profiles.map(\.key) == [home.profileKey])
    #expect(h.store.state.profiles[0].cachedCapacity == .mbps(100, 20))
    // Another IPv6-only network on the same port is another profile now.
    h.links.set([ethernet, ipv6Only(gateway: "fe80::2")])
    #expect(roles(h) == [.active, .active])
    h.links.set([ethernet, home])
    #expect(roles(h) == [.active, .reserve])
  }

  /// The key the old format saved while ARP was pending is the provisional key still: the profile is
  /// found and takes the MAC.
  @Test func oldPendingKeySavedWithARoleIsRekeyedWhenTheMacIsKnown() {
    var stored = PersistentState()
    var old = LinkProfile(key: LinkProfileKey(hardwarePort: "Wi-Fi", signature: "172.20.10.1|-"))
    old.role = .off
    stored.profiles = [old]
    let h = Harness(stored: stored)
    #expect(roles(h) == [.active, .off])
    h.engine.handle(.setRole(linkName: "en1", .off))
    #expect(h.store.state.profiles.map(\.key) == [wifi.profileKey] && h.store.state.profiles[0].role == .off)
  }
}
