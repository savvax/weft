import Testing
import WeftCore
import WeftEngine

@testable import Weft

@EngineActor final class TickCounter {
  var ticks = 0
}

struct TickerTests {
  @Test func tickRunsOnTheEngineActor() async throws {
    let counter = TickCounter()
    let ticker = Ticker { counter.ticks += 1 }
    ticker.start()
    defer { ticker.stop() }
    try await Task.sleep(for: .milliseconds(2_300))
    #expect(await counter.ticks >= 1)
  }

  @Test func stopHaltsTheTickAndStartIsIdempotent() async throws {
    let counter = TickCounter()
    let ticker = Ticker { counter.ticks += 1 }
    ticker.start()
    ticker.start()
    ticker.stop()
    try await Task.sleep(for: .milliseconds(1_300))
    #expect(await counter.ticks == 0)
  }

  @Test func clockCountsFromZeroMonotonically() async throws {
    let now = processClock()
    let first = await now()
    #expect(first.sinceStart < .milliseconds(100))
    try await Task.sleep(for: .milliseconds(60))
    let second = await now()
    #expect(second > first)
    #expect(second.sinceStart < .seconds(10))
  }
}
