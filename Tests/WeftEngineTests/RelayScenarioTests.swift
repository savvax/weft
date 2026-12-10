import Testing
import WeftCore
import WeftEngine
import WeftFakes

/// Back-pressure, half-close and reset in both directions. Every test needs an established
/// flow, so all wait for the core scheduler (its stub rejects every SYN).
@Suite @EngineActor struct RelayScenarioTests {
  @Test func partialWriteStopsReading() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    o.writeBudget = 3
    a.feed(.data(Array(0..<10)), .data([42, 43]))
    #expect(o.received == [0, 1, 2])
    #expect(a.incoming == [.data([42, 43])])  // the source was not read further
    #expect(!a.watchingReadable && o.watchingWritable)
    o.drain()
    #expect(o.received == Array(0..<10) + [42, 43])
    #expect(a.watchingReadable)
  }

  @Test func wouldBlockKeepsEverything() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    o.writeBudget = 0
    a.feed(.data([1, 2, 3]))
    #expect(o.received.isEmpty && !a.watchingReadable)
    o.drain()
    #expect(o.received == [1, 2, 3])
  }

  @Test func halfCloseTravelsAndOtherDirectionContinues() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    a.feed(.end)
    #expect(o.shutDown && !o.isGone)
    o.feed(.data([7, 8]))
    #expect(a.received == [7, 8])
    o.feed(.end)
    #expect(a.shutDown)
    #expect(a.closed && o.closed && !a.aborted && !o.aborted)
  }

  @Test func serverResetReachesAppAsReset() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    o.feed(.reset)
    #expect(a.aborted && !a.shutDown)
    #expect(o.isGone)
  }

  @Test func appResetReachesServerAsReset() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    a.feed(.reset)
    #expect(o.aborted && a.isGone)
  }

  @Test func resetOnWriteAbortsTheOtherSide() throws {
    let h = Harness()
    h.capture()
    let (a, o) = try #require(h.establish())
    o.writeResets = true
    a.feed(.data([1]))
    #expect(a.aborted && o.isGone)
  }
}
