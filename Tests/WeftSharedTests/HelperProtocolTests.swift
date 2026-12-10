import Testing
import WeftShared

@Suite struct HelperProtocolTests {
  @Test func requestLayout() {
    #expect(HelperRequest(.open).encoded() == [0x57, 0x46, 1, 1, 0, 0, 0, 0])
    #expect(HelperRequest(.capture(v4: true, v6: false)).encoded() == [0x57, 0x46, 1, 2, 1, 0, 0, 0])
    #expect(HelperRequest(.capture(v4: true, v6: true)).encoded() == [0x57, 0x46, 1, 2, 3, 0, 0, 0])
    #expect(HelperRequest(.beat).encoded() == [0x57, 0x46, 1, 3, 0, 0, 0, 0])
    #expect(HelperRequest(.close, major: 9).encoded() == [0x57, 0x46, 9, 4, 0, 0, 0, 0])
  }

  @Test func responseLayout() {
    let r = HelperResponse(status: .ok, capturedV4: true, tun: TunInfo(unit: 7, plan: 2, mtu: 9000))
    #expect(r.encoded() == [0x57, 0x46, 1, 0, 0, 0b101, 2, 0, 0, 0, 0, 7, 0, 0, 0x23, 0x28])
    #expect(HelperResponse(decoding: r.encoded()) == r)
    #expect(HelperResponse(status: .busy).encoded() == [0x57, 0x46, 1, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
  }

  @Test func roundTrips() {
    let commands: [HelperCommand] =
      [.open, .beat, .close]
      + [false, true].flatMap { a in
        [false, true].map { HelperCommand.capture(v4: a, v6: $0) }
      }
    for c in commands { #expect(HelperRequest(decoding: HelperRequest(c).encoded()) == HelperRequest(c)) }
    for s in [HelperStatus.ok, .badRequest, .versionMismatch, .clientRejected, .busy, .failed] {
      let r = HelperResponse(status: s, major: 3, minor: 4, capturedV6: true)
      #expect(HelperResponse(decoding: r.encoded()) == r)
    }
  }

  @Test func rejectsMalformed() {
    let good: [UInt8] = [0x57, 0x46, 1, 2, 1, 0, 0, 0]
    #expect(HelperRequest(decoding: good) != nil)
    var bad: [[UInt8]] = [[], Array(good.prefix(7)), good + [0]]
    for (i, v) in [(0, UInt8(0)), (1, 0), (3, 0), (3, 5), (4, 4), (5, 1), (7, 1)] {
      var b = good
      b[i] = v
      bad.append(b)
    }
    bad.append([0x57, 0x46, 1, 1, 1, 0, 0, 0])  // flags on a command other than capture
    for b in bad { #expect(HelperRequest(decoding: b) == nil, "\(b)") }
    var r = HelperResponse(status: .ok).encoded()
    r[6] = 1  // plan index without tun
    #expect(HelperResponse(decoding: r) == nil)
    r = HelperResponse(status: .ok, tun: TunInfo(unit: 1, plan: 0, mtu: 1500)).encoded()
    r[6] = 200  // plan out of range
    #expect(HelperResponse(decoding: r) == nil)
    r[6] = 0
    r[4] = 99  // unknown status
    #expect(HelperResponse(decoding: r) == nil)
  }

  /// Fuzzing. Whatever decodes must re-encode to the same bytes; nothing traps.
  @Test func fuzz() {
    var x: UInt64 = 88_172_645_463_325_252
    func next() -> UInt64 {
      x ^= x << 13
      x ^= x >> 7
      x ^= x << 17
      return x
    }
    for i in 0..<300_000 {
      let n = i % 3 == 0 ? Int(next() % 24) : (i % 3 == 1 ? 8 : 16)
      var b = (0..<n).map { _ in UInt8(truncatingIfNeeded: next()) }
      if n >= 2 && next() % 2 == 0 {
        b[0] = 0x57
        b[1] = 0x46
      }
      if let r = HelperRequest(decoding: b) { #expect(r.encoded() == b) }
      if let r = HelperResponse(decoding: b) { #expect(r.encoded() == b) }
    }
  }
}
