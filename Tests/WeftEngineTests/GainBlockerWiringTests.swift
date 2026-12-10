import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Gain blockers through the engine: the snapshot's `gainBlockers` come from `Diagnosis.gainBlockers` over the
/// registry's links and capacities, the applied modes and the flows the policy summarises.
@Suite @EngineActor struct GainBlockerWiringTests {
  let vpnHalves = [route("0.0.0.0/1", utun9), route("128.0.0.0/1", utun9)]

  @Test func nothingBlocksACleanCapture() {
    let h = Harness()
    h.capture()
    #expect(h.snapshots.last?.gainBlockers == [])
  }

  /// Two links behind one router.
  @Test func duplicateLinkIsABlocker() {
    let h = Harness()
    var twin = wifi
    twin.subnet4 = ethernet.subnet4
    twin.gateway4 = ethernet.gateway4
    twin.gatewayMAC = ethernet.gatewayMAC
    h.links.set([ethernet, twin])
    #expect(h.engine.snapshot.gainBlockers == [.sameRouter])
  }

  /// A VPN that covers the capture routes puts IPv4 in pass-through.
  @Test func passThroughIsABlocker() {
    let h = Harness()
    h.capture()
    h.routes.set(RoutingTable(physicalRoutes + vpnHalves))
    let s = h.engine.snapshot
    #expect(s.state == .on(v4: .passThrough(.routeCoversCapture), v6: .waiting(.noFamily)))
    #expect(s.gainBlockers == [.vpn])
  }

  /// The user's capacities count, as the snapshot's link reasons do.
  @Test func manualCapacitiesTellATooSlowSecondLink() {
    let h = Harness()
    h.engine.handle(.setManualCapacity(linkName: "en0", .mbps(100, 50)))
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(9, 5)))
    #expect(h.engine.snapshot.gainBlockers == [.secondLinkTooSlow])
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(10, 5)))
    #expect(h.engine.snapshot.gainBlockers == [])
  }

  /// One connection carries everything: the flows come from `FlowPolicy.summary()`.
  @Test func oneActiveFlowIsABlocker() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    a.feed(.data([1]))
    #expect(o.received == [1])
    h.tick()
    #expect(h.engine.snapshot.gainBlockers == [.singleConnection])
  }
}
