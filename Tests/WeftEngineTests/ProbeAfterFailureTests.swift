import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// A `.working` link a managed dial failed through is probed again, under the limits of the lazy
/// probe. Other failures, other links and a switched-off probe change nothing.
@Suite @EngineActor struct ProbeAfterFailureTests {
  /// Enabled and capturing; both links `.working` after the probe every new link gets; that probe forgotten.
  func working(_ h: Harness) {
    h.capture()
    h.tick()
    #expect(h.probe.probed == [en0, en1])
    h.probe.finish(en0, .success(rtt: .milliseconds(10)))
    h.probe.finish(en1, .success(rtt: .milliseconds(20)))
    h.probe.probed = []
  }

  @Test(arguments: [DialFailure.linkDown, .timeout])
  func failedDialProbesItsLinkOnce(failure: DialFailure) throws {
    let h = Harness()
    working(h)
    let dial = try #require(h.syn())
    #expect(dial.interface == en0)
    h.tcp.fail(dial.id, failure)
    h.tcp.connect(try #require(h.tcp.dials.last).id, FakeStream())  // the retry through Wi-Fi works
    h.tick()
    #expect(h.probe.probed == [en0])
    h.probe.finish(en0, .success(rtt: .milliseconds(10)))
    h.tick(3)
    #expect(h.probe.probed == [en0])  // the finished probe cleared the mark
  }

  @Test func failedRetryMarksTheRetryLinkToo() throws {
    let h = Harness()
    working(h)
    let dial = try #require(h.syn())
    h.tcp.fail(dial.id, .linkDown)
    h.tcp.fail(try #require(h.tcp.dials.last).id, .linkDown)
    h.tick()
    #expect(h.probe.probed == [en0, en1])
  }

  @Test func refusedAndUnreachableDialsChangeNothing() throws {
    let h = Harness()
    working(h)
    let dial = try #require(h.syn())
    h.tcp.fail(dial.id, .refused)
    let other = try #require(h.syn(from: Endpoint(app.address, 2)))
    h.tcp.fail(other.id, .unreachable(.host))
    h.tick()
    #expect(h.probe.probed.isEmpty)
  }

  /// Data received within 5 s already proves the link; the probe waits for that to expire.
  @Test func recentDataPostponesTheProbe() throws {
    let h = Harness()
    h.links.bytes = ["en0": ByteCounts(rx: 0, tx: 0)]
    working(h)  // its tick is the baseline of the counter
    let dial = try #require(h.syn())
    h.tcp.fail(dial.id, .timeout)
    h.links.bytes = ["en0": ByteCounts(rx: 1_000, tx: 0)]
    h.tick()
    #expect(h.probe.probed.isEmpty)
    h.tick(5)  // 5 s after the data: still within `dataMeansHealthy`
    #expect(h.probe.probed.isEmpty)
    h.tick()
    #expect(h.probe.probed == [en0])
  }

  /// "On expensive links at most once per 5 minutes": a suspect expensive link waits for that interval.
  @Test func expensiveLinkWaitsForItsInterval() throws {
    var pricey = wifi
    pricey.isExpensive = true
    let h = Harness()
    h.links.set([ethernet, pricey])
    working(h)
    h.engine.handle(.setRole(linkName: "en1", .active))
    h.engine.handle(.setManualCapacity(linkName: "en1", .mbps(100, 50)))
    let dial = try #require(h.syn())
    #expect(dial.interface == en1)  // the larger capacity comes first in the fill order
    h.tcp.fail(dial.id, .linkDown)
    h.tick()  // suspect, but its probe of the first tick was a second ago
    #expect(h.probe.probed.isEmpty)
    h.tick(298)  // 299 s after that probe
    #expect(h.probe.probed.isEmpty)
    h.tick()
    #expect(h.probe.probed == [en1])
  }

  @Test func switchedOffProbeStaysOff() throws {
    var settings = Settings()
    settings.activeProbe = false
    let h = Harness()
    h.engine.handle(.updateSettings(settings))
    h.capture()
    let dial = try #require(h.syn())
    h.tcp.fail(dial.id, .linkDown)
    h.tick()
    #expect(h.probe.probed.isEmpty)
  }
}
