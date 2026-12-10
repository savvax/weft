import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Each row carries what the user stored for the link's profile, from the command or from
/// the stored state; the effective role still comes from the registry.
@Suite @EngineActor struct LinkStatusTests {
  @Test func storedValuesComeFromTheProfile() {
    let h = Harness()
    h.engine.handle(.setRole(linkName: "en1", .overflow))
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(20, 5)))
    h.engine.handle(.setQuota(linkName: "en1", Quota(bytes: 1 << 30, period: .month)))
    h.engine.handle(.allowDuplicate(linkName: "en1", true))
    let rows = h.engine.snapshot.links
    #expect(rows.map(\.name) == ["en0", "en1"])
    #expect(rows[0].userRole == nil && rows[0].manualCapacity == nil && rows[0].quota == nil)
    #expect(!rows[0].allowDuplicate)
    #expect(rows[1].userRole == .overflow && rows[1].manualCapacity == .mbps(20, 5))
    #expect(rows[1].quota == Quota(bytes: 1 << 30, period: .month) && rows[1].allowDuplicate)
    #expect(rows.map(\.role) == [.active, .overflow])
    h.engine.handle(.setRole(linkName: "en1", nil))
    #expect(h.engine.snapshot.links[1].userRole == nil && h.engine.snapshot.links[1].role == .active)
  }

  /// A profile belongs to one network: values stored for the same hardware port elsewhere do not show.
  @Test func storedStateShowsOnlyForItsNetwork() {
    var stored = PersistentState()
    var home = LinkProfile(key: wifi.profileKey)
    home.role = .reserve
    home.quota = Quota(bytes: 1 << 20, period: .day)
    var elsewhere = LinkProfile(key: LinkProfileKey(hardwarePort: "Wi-Fi", signature: "10.0.0.1|bb:bb:bb:bb:bb:02"))
    elsewhere.role = .off
    elsewhere.allowDuplicate = true
    stored.profiles = [home, elsewhere]
    let (engine, _, _, _) = storedEngine(stored)
    let rows = engine.snapshot.links
    #expect(rows.map(\.userRole) == [nil, .reserve] && rows.map(\.role) == [.active, .reserve])
    #expect(rows.map(\.quota) == [nil, Quota(bytes: 1 << 20, period: .day)])
    #expect(rows.map(\.manualCapacity) == [nil, nil] && !rows[1].allowDuplicate)
  }

  /// Regression: the link whose default route disappeared stays in the window as "no route"
  /// instead of vanishing, gets no flow and no probe; its return shows it checking, then working.
  @Test func linkWithoutARouteStaysListedAsNoRoute() {
    let h = Harness()
    h.capture()
    h.tick()  // both new links are probed once
    h.probe.finish(en1, .success(rtt: .milliseconds(5)))
    h.routes.set(RoutingTable([route("0.0.0.0/0", en0, gateway: "192.168.1.1"), route("192.168.1.0/24", en0)]))
    var rows = h.engine.snapshot.links
    #expect(rows.map(\.name) == ["en0", "en1"] && rows[1].health == .noRoute && rows[1].reason == .noRoute)
    // Not usable: capture ends with one link left, as if the link were gone.
    #expect(h.helper.captureCalls.last == .capture(v4: false, v6: false))
    h.helper.emit(.captureSet(v4: false, v6: false))
    #expect(h.engine.snapshot.state == .on(v4: .waiting(.oneLink), v6: .waiting(.noFamily)))
    h.tick()
    #expect(h.probe.probed.filter { $0 == en1 }.count == 1)  // nothing to probe through, no route
    h.routes.set(RoutingTable(physicalRoutes))
    rows = h.engine.snapshot.links
    #expect(rows[1].health == .checking && rows[1].reason == .checking)
    h.tick()
    #expect(h.probe.probed.filter { $0 == en1 }.count == 2)  // probed again when the route returned
    h.probe.finish(en1, .success(rtt: .milliseconds(5)))
    #expect(h.engine.snapshot.links[1].health == .working)
  }
}
