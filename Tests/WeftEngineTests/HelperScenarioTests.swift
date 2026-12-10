import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

@Suite @EngineActor struct HelperScenarioTests {
  @Test func enableOpensAndCaptures() {
    let h = Harness()
    #expect(h.engine.snapshot.state == .off && h.helper.calls.isEmpty)
    h.engine.handle(.setEnabled(true))
    #expect(h.helper.calls == [.open])
    h.helper.emit(.opened(TunInfo(unit: 7, plan: 0, mtu: 1500), version: HelperVersion(major: 1, minor: 0), tun: h.tun))
    #expect(h.tcp.listening[plan.local4] != nil)
    #expect(h.helper.captureCalls == [.capture(v4: true, v6: false)])
    h.helper.emit(.captureSet(v4: true, v6: false))
    #expect(h.engine.snapshot.state == .on(v4: .capturing, v6: .waiting(.noFamily)))
  }

  @Test(arguments: [
    (HelperRefusal.notInstalled, HelperProblem.notInstalled),
    (.disabledInSettings, .disabledInSettings),
    (.versionMismatch(major: 2, minor: 0), .needsUpdate),
    (.clientRejected, .needsApproval),
    (.busy, .unavailable),
    (.failed, .unavailable),
  ])
  func refusalsBecomeStates(refusal: HelperRefusal, problem: HelperProblem) {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.helper.emit(.refused(refusal))
    #expect(h.engine.snapshot.state == .helper(problem))
    #expect(h.snapshots.last?.state == .helper(problem))  // state changes are always pushed
  }

  /// One heartbeat per tick while a session is open, none otherwise.
  @Test func heartbeat() {
    let h = Harness()
    h.tick(3)
    #expect(h.helper.beats == 0)
    h.capture()
    h.tick(3)
    #expect(h.helper.beats == 3)
  }

  @Test func disableReleasesEverything() {
    let h = Harness()
    h.capture()
    h.engine.handle(.setEnabled(false))
    #expect(h.helper.calls.last == .close && h.tcp.listening.isEmpty)
    #expect(h.engine.snapshot.state == .off)
    h.tick(2)
    #expect(h.helper.beats == 0)
  }

  @Test func lostSessionIsShown() {
    let h = Harness()
    h.capture()
    h.helper.emit(.lost)
    #expect(h.engine.snapshot.state == .helper(.unavailable))
  }

  /// Snapshots once per tick only while someone listens.
  @Test func snapshotsOnlyWhileListening() {
    let h = Harness()
    h.capture()
    h.snapshots = []
    h.tick(3)
    #expect(h.snapshots.isEmpty)
    h.engine.setListening(true)
    h.tick(3)
    #expect(h.snapshots.count >= 3)
  }
}
