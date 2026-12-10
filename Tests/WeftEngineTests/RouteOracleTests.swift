import Testing
import WeftCore
import WeftFakes
import WeftShared

@testable import WeftEngine

/// The oracle answers "what would happen without Weft" and nothing else.
@Suite @EngineActor struct RouteOracleTests {
  /// Design: the copy drops every route on the adapter (capture routes and its own network), nothing else.
  @Test func stripsEveryRouteOnTheAdapterOnly() {
    let utun7 = InterfaceID("utun7", index: 31)
    let twin = route("8.0.0.0/8", utun7)  // the same route on a foreign interface is not ours
    let connected = route("198.18.0.0/18", utun9)  // the adapter's own network
    let foreign = route("93.184.216.0/24", utun9)
    let fake = FakeRoutes(
      RoutingTable(physicalRoutes + [route("8.0.0.0/8", utun9), route("2000::/4", utun9), twin, connected, foreign]))
    let oracle = RouteOracle(routes: fake)
    oracle.refresh()
    #expect(oracle.table.routes.count == 9)  // no session: nothing to strip
    oracle.adapterChanged(to: "utun9")
    #expect(oracle.table.routes == physicalRoutes + [twin])
    #expect(oracle.table.defaultRoute(.v6) == nil)
  }

  @Test func adapterGoneMeansNothingToStrip() {
    let fake = FakeRoutes(RoutingTable(physicalRoutes + [route("8.0.0.0/8", utun9)]))
    let oracle = RouteOracle(routes: fake)
    oracle.adapterChanged(to: "utun9")
    #expect(oracle.table.routes == physicalRoutes)
    fake.set(RoutingTable(physicalRoutes + [route("9.0.0.0/8", utun9)]))
    oracle.adapterChanged(to: nil)
    #expect(oracle.table.routes.count == 5)
  }

  /// A family's capture routes are installed when the kernel holds every one of them on the
  /// adapter; one missing, or the same prefix on another interface, means not captured.
  @Test func captureRoutesAreReadFromTheAdaptersRoutes() {
    let v6 = CaptureRoutes.routes(.v6).map { Route(destination: $0, gateway: nil, interface: adapter) }
    let foreign = captureRoutes.map { Route(destination: $0.destination, gateway: nil, interface: utun9) }
    let fake = FakeRoutes(RoutingTable(physicalRoutes + captureRoutes + v6))
    let oracle = RouteOracle(routes: fake)
    oracle.refresh()
    #expect(!oracle.hasCaptureRoutes(.v4) && !oracle.hasCaptureRoutes(.v6))  // no session: nothing to check
    oracle.adapterChanged(to: adapter.name)
    #expect(oracle.hasCaptureRoutes(.v4) && oracle.hasCaptureRoutes(.v6))
    #expect(oracle.table.routes == physicalRoutes)  // decisions still see the table without them
    fake.set(RoutingTable(physicalRoutes + captureRoutes.dropLast() + foreign))
    oracle.refresh()
    #expect(!oracle.hasCaptureRoutes(.v4) && !oracle.hasCaptureRoutes(.v6))
  }
}

/// What the menu window shows before the packet path exists.
@Suite @EngineActor struct EngineSnapshotTests {
  @Test func rowsFollowTheLinks() {
    let h = Harness()
    let s = h.engine.snapshot
    #expect(s.state == .off && s.links.map(\.name) == ["en0", "en1"])
    #expect(s.links.map(\.hardwarePort) == ["Ethernet", "Wi-Fi"] && s.links.map(\.kind) == [.ethernet, .wifi])
    #expect(s.links.map(\.reason) == [.checking, .checking])  // no diagnosis yet: the fallback
    #expect(s.helperVersion == nil && s.counters == EngineCounters() && s.throughWeft == nil)
    h.open()
    #expect(h.engine.snapshot.helperVersion == HelperVersion(major: 1, minor: 0))
  }

  @Test func historyKeepsTheChartWindow() {
    var t = Tuning.standard
    t.chartSeconds = 3
    let h = Harness(tuning: t)
    h.tick(5)
    #expect(h.engine.snapshot.history == [0, 0, 0] && h.engine.snapshot.history.count == 3)
  }

  /// Whoever starts listening gets a snapshot at once.
  @Test func listeningPushesAtOnce() {
    let h = Harness()
    h.snapshots = []
    h.engine.setListening(true)
    #expect(h.snapshots.count == 1)
    h.engine.setListening(false)
    #expect(h.snapshots.count == 1)
  }
}
