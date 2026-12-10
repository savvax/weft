import Testing
import WeftCore
import WeftFakes
import WeftShared

/// No packet of any shape crashes the process. Deterministic generator (no randomness
/// in shipped code; this is a test-only LCG).
struct PacketFuzzTests {
  struct LCG {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 11
    }
    mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
  }

  @Test func arbitraryPacketsNeverCrash() {
    var rng = LCG(state: 42)
    var nat = makeNat()
    _ = nat.insert(FlowKey(source: app4, destination: remote4))
    _ = nat.insert(FlowKey(source: app6, destination: remote6))
    let seeds: [[UInt8]] = [
      TP.tcp(from: app4, to: remote4, flags: [.ack], payload: [1, 2, 3]),
      TP.tcp(from: app6, to: remote6, flags: .syn),
      TP.udp(from: app4, to: remote4, payload: [1, 2]),
      TP.echoRequest(from: app6.address, to: remote6.address, identifier: 1, sequence: 1, payload: []),
      TP.raw(from: app4.address, to: remote4.address, proto: 47, payload: [1]),
    ]
    var b = [UInt8](repeating: 0, count: 65_536)
    for i in 0..<200_000 {
      var p: [UInt8]
      if i % 2 == 0 {
        p = seeds[rng.below(seeds.count)]
        for _ in 0..<(1 + rng.below(4)) where !p.isEmpty { p[rng.below(p.count)] = rng.byte() }
        p = Array(p.prefix(rng.below(p.count + 1)))
      } else {
        p = (0..<rng.below(120)).map { _ in rng.byte() }
        if !p.isEmpty { p[0] = rng.below(2) == 0 ? 0x45 : 0x60 }
      }
      b.replaceSubrange(0..<p.count, with: p)
      _ = process(&b, length: p.count, nat: nat)
    }
  }
}
