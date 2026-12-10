import Testing
import WeftCore
import WeftShared

@testable import WeftEngine

private func at(_ seconds: Int) -> Instant { Instant(.seconds(seconds)) }

/// The helper is told only when the wanted capture flags change.
@Suite @EngineActor struct ModeControllerTests {
  let capturing = FamilyModes(v4: .capturing, v6: .waiting(.noFamily))
  let passThrough = FamilyModes(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily))

  @Test func setCaptureOnlyOnChange() {
    let m = ModeController(tuning: .standard)
    let first = m.update(desired: capturing, now: .zero)
    #expect(first.modes == capturing && first.capture?.v4 == true && first.capture?.v6 == false)
    let same = m.update(desired: capturing, now: at(1))
    #expect(same.capture == nil && same.stopped.isEmpty)
    let out = m.update(desired: passThrough, now: at(2))
    #expect(out.capture?.v4 == false && out.capture?.v6 == false && out.stopped == [.v4])
    let still = m.update(desired: passThrough, now: at(3))
    #expect(still.capture == nil && still.stopped.isEmpty)
  }

  @Test func nothingIsRequestedBeforeAnythingIsWanted() {
    let m = ModeController(tuning: .standard)
    let change = m.update(desired: FamilyModes(v4: .waiting(.oneLink), v6: .waiting(.noFamily)), now: .zero)
    #expect(change.capture == nil)  // the helper starts without routes
  }

  @Test func lostRoutesAreRequestedAgain() {
    let m = ModeController(tuning: .standard)
    _ = m.update(desired: capturing, now: .zero)
    m.confirm(v4: false, v6: false)  // the helper reports the routes gone
    #expect(m.update(desired: capturing, now: at(1)).capture?.v4 == true)
  }

  @Test func newSessionStartsWithoutRoutes() {
    let m = ModeController(tuning: .standard)
    _ = m.update(desired: capturing, now: .zero)
    m.reset()
    #expect(m.applied.v4 == .waiting(.oneLink) && m.capturing.isEmpty)
    #expect(m.update(desired: capturing, now: at(1)).capture?.v4 == true)
  }

  /// Leaving pass-through needs five stable seconds; a flap restarts the wait.
  @Test func exitFromPassThroughNeedsFiveStableSeconds() {
    let m = ModeController(tuning: .standard)
    _ = m.update(desired: passThrough, now: .zero)
    #expect(m.update(desired: capturing, now: at(4)).modes == passThrough)
    #expect(m.update(desired: passThrough, now: at(4)).capture == nil)
    #expect(m.update(desired: capturing, now: at(8)).modes == passThrough)
    #expect(m.update(desired: capturing, now: at(9)).modes == capturing)
  }
}
