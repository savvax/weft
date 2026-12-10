import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// Links come from addressed interfaces, roles and capacities from profiles, rates
/// from the interface counters, and a link without a default route stays listed as `.noRoute`.
@Suite @EngineActor struct LinkRegistryTests {
  let registry = LinkRegistry(tuning: .standard)

  /// Regression: an interface that is up with an address but has no default route stays in the
  /// list as `.noRoute`: no flow goes to it, but the user sees why. A scoped default route counts as a route.
  @Test func linkWithoutADefaultRouteIsNoRoute() {
    registry.refresh(
      facts: [ethernet, wifi], routes: RoutingTable([route("192.168.1.0/24", en0)]), profiles: [], rates: [:])
    #expect(registry.links.map(\.id) == [en0, en1])
    #expect(registry.links.map(\.health) == [.noRoute, .noRoute])
    #expect(registry.links.allSatisfy { !$0.isUsable && !$0.hasIPv4 && !$0.hasIPv6 })
    #expect(registry.hardwarePort(named: "en1") == "Wi-Fi" && registry.hardwarePort(named: "en7") == nil)
    registry.refresh(
      facts: [ethernet, wifi], routes: RoutingTable([route("0.0.0.0/0", en1, scoped: true)]), profiles: [], rates: [:])
    #expect(registry.links.map(\.health) == [.noRoute, .checking])
    #expect(registry.links[1].hasIPv4 && !registry.links[1].hasIPv6)
  }

  /// Regression: the link whose default route disappears shows `.noRoute` and comes back to checking, then
  /// working, when the route returns.
  @Test func lostRouteIsNoRouteAndItsReturnChecksAgain() {
    func at(_ second: Int) -> Instant { Instant(.seconds(second)) }
    registry.refresh(facts: [ethernet, wifi], routes: RoutingTable(physicalRoutes), profiles: [], rates: [:])
    #expect(registry.links.map(\.health) == [.checking, .checking])
    #expect(registry.takeDueProbes(at: at(0), activeProbe: true) == [en0, en1])
    registry.probeFinished(en1, .success(rtt: .milliseconds(20)), at: at(1))
    #expect(registry.links[1].health == .working)
    let en0Only = RoutingTable([route("0.0.0.0/0", en0, gateway: "192.168.1.1")])
    registry.refresh(facts: [ethernet, wifi], routes: en0Only, profiles: [], rates: [:])
    #expect(registry.links.map(\.id) == [en0, en1] && registry.links[1].health == .noRoute)
    #expect(!registry.links[1].isUsable && !registry.links[1].hasIPv4)
    // Traffic on the interface itself (a LAN printer) and the answer of a probe sent before the route went
    // prove nothing about the internet through a link without a route.
    registry.dataReceived(named: "en1", at: at(2))
    registry.probeFinished(en1, .success(rtt: .milliseconds(5)), at: at(2))
    registry.refresh(facts: [ethernet, wifi], routes: en0Only, profiles: [], rates: [:])
    #expect(registry.links[1].health == .noRoute && registry.links[1].rtt == .milliseconds(20))
    #expect(registry.takeDueProbes(at: at(3), activeProbe: true) == [])
    registry.refresh(facts: [ethernet, wifi], routes: RoutingTable(physicalRoutes), profiles: [], rates: [:])
    #expect(registry.links[1].health == .checking && registry.links[1].hasIPv4)
    #expect(registry.takeDueProbes(at: at(3), activeProbe: true) == [en1])  // probed at once, like a new link
    registry.probeFinished(en1, .success(rtt: .milliseconds(20)), at: at(3))
    #expect(registry.links[1].health == .working && registry.links[1].isUsable)
  }

  @Test func familiesComeFromDefaultRoutesOnly() {
    let routes = RoutingTable([
      route("0.0.0.0/0", en0, gateway: "192.168.1.1"),
      route("2001:db8::/32", en0),  // not a default route
      route("0.0.0.0/0", en1, scoped: true),
      route("::/0", en1, gateway: "fe80::1", scoped: true),
    ])
    registry.refresh(facts: [ethernet, wifi], routes: routes, profiles: [], rates: [:])
    #expect(registry.links.map(\.id) == [en0, en1])  // the order of the facts
    #expect(registry.links[0].hasIPv4 && !registry.links[0].hasIPv6)
    #expect(registry.links[1].hasIPv4 && registry.links[1].hasIPv6)
  }

  @Test func roleAndCapacityComeFromTheProfileElseTheDefault() {
    var profile = LinkProfile(key: wifi.profileKey)
    profile.role = .reserve
    profile.manualCapacity = .mbps(10, 2)
    var cached = LinkProfile(key: ethernet.profileKey)
    cached.cachedCapacity = .mbps(100, 20)
    registry.refresh(
      facts: [ethernet, wifi], routes: RoutingTable(physicalRoutes), profiles: [profile, cached], rates: [:])
    #expect(registry.links.map(\.role) == [.active, .reserve])
    #expect(registry.links.map(\.manualCapacity) == [nil, .mbps(10, 2)])
    #expect(registry.capacities == [en0: .mbps(100, 20), en1: .mbps(10, 2)])
    // A profile is tied to the network: another gateway means the default role again.
    var otherNetwork = wifi
    otherNetwork.gatewayMAC = "bb:bb:bb:bb:bb:02"
    registry.refresh(facts: [otherNetwork], routes: RoutingTable(physicalRoutes), profiles: [profile], rates: [:])
    #expect(registry.links.map(\.role) == [.active] && registry.capacities.isEmpty)
  }

  @Test func ratesAreCounterDeltasOverTheLastTick() {
    let h = Harness()
    h.links.bytes = ["en0": ByteCounts(rx: 1_500, tx: 500), "en1": ByteCounts(rx: 0, tx: 0)]
    h.tick()  // first sample of these interfaces: a baseline only
    #expect(h.engine.snapshot.links.map(\.rate) == [.zero, .zero])
    h.links.bytes = ["en0": ByteCounts(rx: 2_500, tx: 1_000), "en1": ByteCounts(rx: 1_000, tx: 0)]
    h.tick()
    let s = h.engine.snapshot
    #expect(s.links.map(\.rate) == [Rate(down: 8_000, up: 4_000), Rate(down: 8_000, up: 0)])
    #expect(s.total == Rate(down: 16_000, up: 4_000) && s.links.map(\.share) == [0.5, 0.5])
    #expect(s.history.last == 16_000)
  }
}
