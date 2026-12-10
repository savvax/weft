import Dispatch
import Foundation
import WeftCore
import WeftEngine

/// The engine's one-second tick. The timer fires on `EngineActor.queue`, so the closure enters
/// the actor with `assumeIsolated` and no hop. Not Sendable: create, start and stop it from one place.
final class Ticker {
  private let tick: @EngineActor () -> Void
  private var timer: DispatchSourceTimer?

  init(_ tick: @escaping @EngineActor () -> Void) {
    self.tick = tick
  }

  func start() {
    stop()
    let tick = self.tick
    let timer = DispatchSource.makeTimerSource(queue: EngineActor.queue)
    timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(50))
    timer.setEventHandler { EngineActor.assumeIsolated(tick) }
    timer.resume()
    self.timer = timer
  }

  func stop() {
    timer?.cancel()
    timer = nil
  }
}

/// The engine's `now`: `ContinuousClock` relative to the moment of the call, i.e. process start when the
/// composition root calls it first. The engine itself never reads a clock.
func processClock() -> @EngineActor () -> Instant {
  let start = ContinuousClock.now
  return { Instant(ContinuousClock.now - start) }
}
