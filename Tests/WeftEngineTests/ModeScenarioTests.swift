import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// Mode switching and capture through the engine.
@Suite @EngineActor struct ModeScenarioTests {
  let vpnHalves = [route("0.0.0.0/1", utun9), route("128.0.0.0/1", utun9)]

  @Test func vpnRoutesStopCaptureAtOnceAndCloseManagedFlows() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    h.routes.set(RoutingTable(physicalRoutes + vpnHalves))
    #expect(h.helper.captureCalls.last == .capture(v4: false, v6: false))
    #expect(a.isGone && o.isGone)
    h.helper.emit(.captureSet(v4: false, v6: false))
    #expect(h.engine.snapshot.state == .on(v4: .passThrough(.routeCoversCapture), v6: .waiting(.noFamily)))
  }

  @Test func exitNeedsFiveStableSeconds() {
    let h = Harness()
    h.capture()
    h.routes.set(RoutingTable(physicalRoutes + vpnHalves))
    h.helper.emit(.captureSet(v4: false, v6: false))
    h.routes.set(RoutingTable(physicalRoutes))
    h.tick(4)
    #expect(h.helper.captureCalls.last == .capture(v4: false, v6: false))
    h.tick(1)
    #expect(h.helper.captureCalls.last == .capture(v4: true, v6: false))
  }

  @Test func idleScopedUtunChangesNothing() {
    let h = Harness()
    h.capture()
    let calls = h.helper.captureCalls.count
    h.routes.set(RoutingTable(physicalRoutes + captureRoutes + [route("0.0.0.0/0", utun9, scoped: true)]))
    h.tick(2)
    #expect(h.helper.captureCalls.count == calls)
  }

  /// Capture routes removed by someone else (a VPN client, `route flush`) are noticed on
  /// the next routing-table change while the helper confirmed the family captured: the family counts as
  /// not captured and the next evaluation asks for the routes again, once. Routes that arrive before the
  /// helper's reply (its installation in progress) are not taken for a loss.
  @Test func removedCaptureRoutesAreAskedForAgain() {
    let h = Harness()
    h.open()
    h.routes.set(RoutingTable(physicalRoutes + captureRoutes.prefix(3)))  // the helper is still installing
    h.tick()
    #expect(h.helper.captureCalls == [.capture(v4: true, v6: false)])
    h.helper.emit(.captureSet(v4: true, v6: false))
    h.routes.set(RoutingTable(physicalRoutes))  // `route flush`: the mode is unchanged, the routes are gone
    #expect(h.helper.captureCalls.count == 1)  // not from the event: the next evaluation asks
    h.tick()
    #expect(h.helper.captureCalls.count == 2 && h.helper.captureCalls.last == .capture(v4: true, v6: false))
    h.routes.set(RoutingTable(physicalRoutes + captureRoutes))  // the helper put them back
    h.helper.emit(.captureSet(v4: true, v6: false))
    h.tick(3)
    #expect(h.helper.captureCalls.count == 2)
  }

  @Test func oneLinkMeansWaiting() {
    let h = Harness()
    h.capture()
    h.links.set([ethernet])
    h.routes.set(RoutingTable([route("0.0.0.0/0", en0, gateway: "192.168.1.1")]))
    #expect(h.helper.captureCalls.last == .capture(v4: false, v6: false))
    h.helper.emit(.captureSet(v4: false, v6: false))
    #expect(h.engine.snapshot.state == .on(v4: .waiting(.oneLink), v6: .waiting(.noFamily)))
  }

  /// Two links behind one router never start capture.
  @Test func sameRouterNeverCaptures() {
    let h = Harness()
    var twin = wifi
    twin.subnet4 = ethernet.subnet4
    twin.gateway4 = ethernet.gateway4
    twin.gatewayMAC = ethernet.gatewayMAC
    h.links.set([ethernet, twin])
    h.open()
    #expect(h.helper.captureCalls.allSatisfy { $0 == .capture(v4: false, v6: false) })
    #expect(h.engine.snapshot.state == .on(v4: .waiting(.sameRouter), v6: .waiting(.noFamily)))
  }

  /// A confirmation that differs from the wish is not answered at once; the next
  /// tick asks again, at most one request per tick, and a matching one ends the asking.
  @Test func mismatchedCaptureReplyIsAskedAgainOnTheNextTickOnly() {
    let h = Harness()
    h.open()
    #expect(h.helper.captureCalls == [.capture(v4: true, v6: false)])
    for _ in 0..<3 {
      let before = h.helper.captureCalls.count
      h.helper.emit(.captureSet(v4: false, v6: false))
      #expect(h.helper.captureCalls.count == before)
      h.tick()
      #expect(h.helper.captureCalls.count == before + 1)
    }
    h.helper.emit(.captureSet(v4: true, v6: false))
    h.tick(2)
    #expect(h.helper.captureCalls.count == 4)
    #expect(h.engine.snapshot.state == .on(v4: .capturing, v6: .waiting(.noFamily)))
  }
}
