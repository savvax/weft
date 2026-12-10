import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

@testable import WeftEngine

/// Bits per second from the counter deltas of the last tick. The share through Weft.
@Suite @EngineActor struct MetersTests {
  @Test func rateIsBytesTimesEightPerSecond() {
    var m = Meters()
    m.sample(["en0": ByteCounts(rx: 100, tx: 10)], at: .zero)
    let received = m.sample(
      ["en0": ByteCounts(rx: 400, tx: 50), "en1": ByteCounts(rx: 7, tx: 0)], at: Instant(.seconds(2)))
    #expect(m.rates["en0"] == Rate(down: 1_200, up: 160))
    #expect(m.rates["en1"] == nil)  // a new interface has nothing to compare yet
    #expect(received == ["en0"])
  }

  @Test func sameInstantMeasuresNothing() {
    var m = Meters()
    m.sample(["en0": ByteCounts(rx: 100, tx: 10)], at: Instant(.seconds(5)))
    let again = m.sample(["en0": ByteCounts(rx: 200, tx: 10)], at: Instant(.seconds(5)))
    #expect(again == [] && m.rates.isEmpty)
  }

  @Test func resetCounterCountsFromZero() {
    var m = Meters()
    m.sample(["en0": ByteCounts(rx: 1_000, tx: 2_000)], at: .zero)
    _ = m.sample(["en0": ByteCounts(rx: 10, tx: 2_100)], at: Instant(.seconds(1)))
    #expect(m.rates["en0"] == Rate(down: 80, up: 800))
  }

  /// The managed TCP and UDP bytes of the tick over all link bytes; nil while not capturing or
  /// without a measurement.
  @Test func throughWeftIsManagedBytesOverAllLinkBytes() throws {
    let h = Harness()
    h.links.bytes = ["en0": ByteCounts(rx: 1_000, tx: 500), "en1": ByteCounts(rx: 2_000, tx: 0)]
    h.capture()
    h.tick()  // the counters' baseline: nothing measured yet
    #expect(h.engine.snapshot.throughWeft == nil)
    let (a, o) = try #require(h.establish())
    a.feed(.data([UInt8](repeating: 1, count: 700)))
    o.feed(.data([UInt8](repeating: 2, count: 350)))
    h.links.bytes = ["en0": ByteCounts(rx: 3_000, tx: 1_000), "en1": ByteCounts(rx: 2_000, tx: 1_000)]
    h.tick()  // links 2000 + 500 + 1000 = 3500 bytes, managed 700 + 350
    #expect(h.engine.snapshot.throughWeft == 0.3)
    let socket = Endpoint(plan.local4, 5353)
    let dns = Endpoint(.v4(0x0808_0808), 53)
    h.tun.inject(TP.udp(from: socket, to: dns, payload: [1, 2, 3]))
    let udp = try #require(h.datagrams.sockets.last)
    udp.deliver([4, 5, 6, 7], from: dns)
    h.links.bytes = ["en0": ByteCounts(rx: 3_100, tx: 1_000), "en1": ByteCounts(rx: 2_000, tx: 1_000)]
    h.tick()  // links 100 bytes, managed UDP 3 + 4
    #expect(h.engine.snapshot.throughWeft == 0.07)
    h.engine.handle(.setEnabled(false))
    h.tick()
    #expect(h.engine.snapshot.throughWeft == nil)
  }
}
