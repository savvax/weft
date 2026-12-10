import Testing
import WeftCore
import WeftShared

/// Scheduler invariants on the deterministic simulator.
@Suite struct SchedulerInvariantTests {
  let site = Endpoint(.v4(0xCB00_710A), 443)

  func ethernetAndWifi(_ fast: Double = 332, _ slow: Double = 41) -> [Simulator.Link] {
    [
      Simulator.Link(state: LinkState(id: en0, kind: .ethernet), trueMbps: fast),
      Simulator.Link(state: LinkState(id: en1, kind: .wifi), trueMbps: slow),
    ]
  }

  /// aria2c -x16 without configuration: one connection, then fifteen more a second later.
  func aria2c(_ sim: inout Simulator, at start: Int = 0, until end: Int = 90) {
    sim.add(1, to: site, at: start, until: end, demandMbps: .infinity)
    sim.add(15, to: site, at: start + 1, until: end, demandMbps: .infinity)
  }

  /// Invariant 3: 14 and 2; never slower than Ethernet alone.
  @Test func sixteenConnectionsSplitFourteenTwo() {
    var sim = Simulator(links: ethernetAndWifi(), estimates: [en0: 332, en1: 41])
    aria2c(&sim)
    sim.run(until: 60)
    #expect(sim.count(on: en0) == 14 && sim.count(on: en1) == 2)
    let steady = sim.history[5...].map { $0.values.reduce(0, +) }
    #expect(steady.allSatisfy { $0 >= 0.98 * 332 })
  }

  /// Invariant 1: a link with share X of capacity gets at most X + 5% of bulk bytes.
  @Test func bulkBytesFollowCapacity() {
    for (fast, slow) in [(332.0, 41.0), (100, 100), (500, 20)] {
      var sim = Simulator(links: ethernetAndWifi(fast, slow), estimates: [en0: fast, en1: slow])
      aria2c(&sim)
      sim.run(until: 60)
      let total = sim.bytes(on: en0) + sim.bytes(on: en1)
      #expect(sim.bytes(on: en0) / total <= fast / (fast + slow) + 0.05)
      #expect(sim.bytes(on: en1) / total <= slow / (fast + slow) + 0.05)
    }
  }

  /// Invariant 2: no working active link idles longer than 60 s while the others are saturated.
  @Test func noActiveLinkIdlesWhileOthersSaturated() {
    var sim = Simulator(links: ethernetAndWifi(100, 100), estimates: [en0: 100, en1: 100])
    for s in 0..<120 {
      sim.add(1, to: Endpoint(.v4(0x0100_0000 + UInt32(s) << 8), 443), at: s, until: 200, demandMbps: 30)
    }
    sim.run(until: 150)
    var idleRun = 0
    var longest = 0
    for h in sim.history {
      idleRun = (h[en1] ?? 0) == 0 && (h[en0] ?? 0) >= 95 ? idleRun + 1 : 0
      longest = max(longest, idleRun)
    }
    #expect(longest < 60)
  }

  /// Invariant 4: a 4x error of the initial estimate is corrected within 30 s of bulk load (plus the 3 s
  /// anticipation window). An overestimated idle link cannot be measured, so with factor 4 only the loaded
  /// link is checked; an underestimated link must get exploration flows and be corrected.
  @Test(arguments: [4.0, 0.25]) func estimateErrorIsCorrected(factor: Double) throws {
    var sim = Simulator(links: ethernetAndWifi(), estimates: [en0: 332 * factor, en1: 41 * factor])
    aria2c(&sim, at: 0, until: 120)
    sim.run(until: 34)
    for (link, truth) in factor > 1 ? [(en0, 332.0)] : [(en0, 332.0), (en1, 41.0)] {
      let estimate = try #require(sim.policy.capacity(of: link)).down / 1e6
      #expect(estimate >= truth / 1.25 && estimate <= truth * 1.25, "\(link.name): \(estimate) vs \(truth)")
    }
  }

  /// Invariant 5: ordinary flows stay on the fastest link while it is below the threshold, whatever the list order.
  @Test func ordinaryFlowsStayOnFastestLink() {
    var links = ethernetAndWifi()
    links.reverse()
    var sim = Simulator(links: links, estimates: [en0: 332, en1: 41])
    for s in 0..<50 {
      sim.add(1, to: Endpoint(.v4(0x0100_0000 + UInt32(s) << 8), 443), at: s, until: s + 20, demandMbps: 1)
    }
    sim.run(until: 80)
    #expect(sim.count(on: en0) == 50)
  }

  /// One decision per line as recorded: "flow link reason".
  private func line(_ decision: (FlowID, Decision)) -> String {
    switch decision.1 {
    case .managed(let link, _, let reason), .passThrough(let link, let reason):
      "\(decision.0) \(link.name) \(reason)"
    case .reject: "\(decision.0) reject"
    }
  }

  /// Invariant 6: the same inputs give the same decisions. Compared with the sequence recorded once (in
  /// another process), not with a second run in this one: Swift's per-process hash seed gives the same
  /// `Dictionary` order to both runs here, which would hide any dependence on it. The scenario mixes the
  /// classes: the downloader group (1-16) saturates en0 and explores en1; every second two ordinary flows
  /// (17-76) form a key that fills in order on en1, binds its affinity, and later explores and proportionalizes.
  @Test func deterministic() {
    var sim = Simulator(links: ethernetAndWifi(), estimates: [en0: 332, en1: 41])
    aria2c(&sim)
    for s in 0..<30 {
      sim.add(2, to: Endpoint(.v4(0x0200_0000 + UInt32(s) << 8), 443), at: s, until: s + 10, demandMbps: 20)
    }
    sim.run(until: 60)
    #expect(sim.decisions.map(line) == Self.recorded.split(separator: "\n").map(String.init))
  }

  private static let recorded = """
    1 en0 fillInOrder
    17 en0 fillInOrder
    18 en0 affinity
    2 en0 affinity
    3 en0 affinity
    4 en1 explore
    5 en0 proportional
    6 en0 proportional
    7 en0 proportional
    8 en0 proportional
    9 en0 proportional
    10 en0 proportional
    11 en0 proportional
    12 en0 proportional
    13 en0 proportional
    14 en1 proportional
    15 en0 proportional
    16 en0 proportional
    19 en1 fillInOrder
    20 en1 affinity
    21 en1 explore
    22 en0 proportional
    23 en1 explore
    24 en0 proportional
    25 en1 explore
    26 en0 proportional
    27 en1 explore
    28 en0 proportional
    29 en1 explore
    30 en0 proportional
    31 en1 explore
    32 en0 proportional
    33 en1 explore
    34 en0 proportional
    35 en1 explore
    36 en0 proportional
    37 en1 explore
    38 en0 proportional
    39 en1 explore
    40 en0 proportional
    41 en1 explore
    42 en0 proportional
    43 en1 explore
    44 en0 proportional
    45 en1 explore
    46 en0 proportional
    47 en1 explore
    48 en0 proportional
    49 en1 explore
    50 en0 proportional
    51 en1 explore
    52 en0 proportional
    53 en1 explore
    54 en0 proportional
    55 en1 explore
    56 en0 proportional
    57 en1 explore
    58 en0 proportional
    59 en1 explore
    60 en0 proportional
    61 en1 explore
    62 en0 proportional
    63 en1 explore
    64 en0 proportional
    65 en1 explore
    66 en0 proportional
    67 en1 explore
    68 en0 proportional
    69 en1 explore
    70 en0 proportional
    71 en1 explore
    72 en0 proportional
    73 en1 explore
    74 en0 proportional
    75 en1 explore
    76 en0 proportional
    """
}
