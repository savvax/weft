import Testing
import WeftCore

@Suite struct ModeMachineTests {
  let cap = FamilyModes(v4: .capturing, v6: .waiting(.noFamily))
  let pass = FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily))
  func at(_ s: Double) -> Instant { Instant(.milliseconds(Int64(s * 1000))) }

  @Test func captureStartsAtOnceWithoutPassThroughHistory() {
    var m = ModeMachine(tuning: .standard)
    #expect(m.update(desired: cap, now: at(0)).v4 == .capturing)
  }

  /// Entry immediately, exit after 5 s of stable state; a flap restarts the wait.
  @Test func passThroughEntryAndExit() {
    var m = ModeMachine(tuning: .standard)
    _ = m.update(desired: cap, now: at(0))
    #expect(m.update(desired: pass, now: at(10)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: cap, now: at(11)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: cap, now: at(14.9)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: pass, now: at(15)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: cap, now: at(16)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: cap, now: at(19.9)).v4 == .passThrough(.vpnOwnsDefault))
    #expect(m.update(desired: cap, now: at(20)).v4 == .capturing)
  }

  /// Leaving pass-through through "waiting" must not skip the stability delay.
  @Test func waitingDoesNotShortcutTheDelay() {
    var m = ModeMachine(tuning: .standard)
    _ = m.update(desired: pass, now: at(0))
    let wait = FamilyModes(v4: .waiting(.oneLink), v6: .waiting(.noFamily))
    #expect(m.update(desired: wait, now: at(1)).v4 == .waiting(.oneLink))
    #expect(m.update(desired: cap, now: at(2)).v4 == .waiting(.oneLink))
    #expect(m.update(desired: cap, now: at(5)).v4 == .capturing)
  }

  @Test func familiesAreIndependent() {
    var m = ModeMachine(tuning: .standard)
    let mixed = FamilyModes(v4: .passThrough(.routeCoversCapture), v6: .capturing)
    #expect(m.update(desired: mixed, now: at(0)) == mixed)
  }
}
