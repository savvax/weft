import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// The snapshot shows the latest calibration report; a finished one seeds the
/// measured links' estimates and their profiles' cache, which the next start begins from.
@Suite @EngineActor struct CalibrationTests {
  let report = CalibrationReport(phase: .finished, alone: ["en1": .mbps(100, 20)], together: .mbps(150, 30))
  /// Another site than `remote`: a flow there has no affinity to the first one's link.
  let other = Endpoint(.v4(0x5DB8_D922), 443)

  @Test func snapshotShowsTheLatestReport() {
    let h = Harness()
    let running = CalibrationReport(phase: .running, alone: ["en1": .mbps(100, 20)])
    h.engine.calibrated(running)
    #expect(h.snapshots.last?.calibration == running && h.store.saves == 0)
    h.capture()
    #expect(h.syn(from: Endpoint(app.address, 1))?.interface == en0)  // a running report changes nothing
    h.engine.calibrated(CalibrationReport(phase: .failed, alone: ["en1": .mbps(1, 1)]))
    #expect(h.syn(from: Endpoint(app.address, 2), to: other)?.interface == en0 && h.store.saves == 0)
    h.engine.calibrated(report)
    #expect(h.snapshots.last?.calibration == report && h.store.saves == 1)
    #expect(h.engine.snapshot.links.map(\.manualCapacity) == [nil, nil])  // the cache is not the user's value
  }

  /// The measured rates are the estimates at once, so the scheduler ranks the links by them.
  @Test func finishedReportSeedsTheEstimatesAndTheProfiles() throws {
    let h = Harness()
    h.capture()
    #expect(h.syn(from: Endpoint(app.address, 1))?.interface == en0)
    h.engine.calibrated(report)
    #expect(h.syn(from: Endpoint(app.address, 2), to: other)?.interface == en1)  // 100 Mbit/s beats unknown
    let profile = try #require(h.store.state.profiles.first { $0.key == wifi.profileKey })
    #expect(profile.cachedCapacity == .mbps(100, 20) && h.store.state.profiles.count == 1)
  }

  /// A link comes up from the capacity cached for its network.
  @Test func cachedCapacitySeedsTheNextStart() throws {
    var stored = PersistentState()
    var profile = LinkProfile(key: wifi.profileKey)
    profile.cachedCapacity = .mbps(100, 20)
    stored.profiles = [profile]
    let (engine, tcp, tun, helper) = storedEngine(stored)
    engine.handle(.setEnabled(true))
    helper.emit(.opened(TunInfo(unit: 7, plan: 0, mtu: 1500), version: HelperVersion(major: 1, minor: 0), tun: tun))
    helper.emit(.captureSet(v4: true, v6: false))
    tun.inject(TP.tcp(from: app, to: other, flags: .syn, seq: 1000))
    #expect(try #require(tcp.dials.first).interface == en1)
  }
}

/// An engine over stored state, as the app starts it; the `Harness` always starts empty.
@EngineActor func storedEngine(_ stored: PersistentState) -> (
  engine: Engine, tcp: FakeTcp, tun: FakeTun, helper: FakeHelper
) {
  let tcp = FakeTcp()
  let tun = FakeTun()
  let helper = FakeHelper()
  let ports = EnginePorts(
    helper: helper, routes: FakeRoutes(RoutingTable(physicalRoutes)), links: FakeLinks([ethernet, wifi]),
    tcp: tcp, datagrams: FakeDatagrams(), probe: FakeProbe(), store: FakeStore(stored))
  let engine = Engine(ports: ports, tuning: .standard, now: { .zero })
  engine.start()
  return (engine, tcp, tun, helper)
}
