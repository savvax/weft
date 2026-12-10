import Testing
import WeftShared

/// The reference list of capture routes, verbatim: the computed set must equal it.
let appendixA = """
  1.0.0.0/8      2.0.0.0/7      4.0.0.0/6      8.0.0.0/7      11.0.0.0/8
  12.0.0.0/6     16.0.0.0/4     32.0.0.0/3     64.0.0.0/3     96.0.0.0/6
  100.0.0.0/10   100.128.0.0/9  101.0.0.0/8    102.0.0.0/7    104.0.0.0/5
  112.0.0.0/5    120.0.0.0/6    124.0.0.0/7    126.0.0.0/8    128.0.0.0/3
  160.0.0.0/5    168.0.0.0/8    169.0.0.0/9    169.128.0.0/10 169.192.0.0/11
  169.224.0.0/12 169.240.0.0/13 169.248.0.0/14 169.252.0.0/15 169.255.0.0/16
  170.0.0.0/7    172.0.0.0/12   172.32.0.0/11  172.64.0.0/10  172.128.0.0/9
  173.0.0.0/8    174.0.0.0/7    176.0.0.0/4    192.0.0.0/9    192.128.0.0/11
  192.160.0.0/13 192.169.0.0/16 192.170.0.0/15 192.172.0.0/14 192.176.0.0/12
  192.192.0.0/10 193.0.0.0/8    194.0.0.0/7    196.0.0.0/7    198.0.0.0/12
  198.16.0.0/15  198.20.0.0/14  198.24.0.0/13  198.32.0.0/11  198.64.0.0/10
  198.128.0.0/9  199.0.0.0/8    200.0.0.0/5    208.0.0.0/4
  """

@Suite struct CaptureRoutesTests {
  @Test func blocksMatchAppendixA() {
    let expected = appendixA.split(whereSeparator: \.isWhitespace).compactMap { CIDR(String($0)) }
    #expect(expected.count == 59)
    #expect(CaptureRoutes.blocks(.v4) == expected)
  }

  @Test func routesAreHalves() {
    let routes = CaptureRoutes.routes(.v4)
    #expect(routes.count == 118)
    #expect(routes.prefix(2) == [CIDR("1.0.0.0/9")!, CIDR("1.128.0.0/9")!])
    #expect(CaptureRoutes.routes(.v6) == [CIDR("2000::/4")!, CIDR("3000::/4")!])
    #expect(CaptureRoutes.blocks(.v6) == [CIDR("2000::/3")!])
  }

  /// Every IPv4 address is captured exactly when no exclusion contains it; 200 000 addresses.
  @Test func coverageIsTheComplementOfExclusions() {
    var x: UInt32 = 2_463_534_242
    for i in 0..<200_000 {
      x ^= x << 13
      x ^= x >> 17
      x ^= x << 5
      let a = IPAddress.v4(i < 256 ? UInt32(i) << 24 : x)
      let excluded = CaptureRoutes.excludedV4.contains { $0.contains(a) }
      let inRoutes = CaptureRoutes.routes(.v4).contains { $0.contains(a) }
      #expect(CaptureRoutes.covers(a) == !excluded)
      #expect(inRoutes == !excluded)
      if CaptureRoutes.covers(a) == excluded { return }  // one failure is enough
    }
  }

  @Test func neverCapturesSpecialAddresses() {
    for text in [
      "0.0.0.0", "10.1.2.3", "100.100.100.100", "127.0.0.1", "169.254.1.1", "172.16.0.1", "192.168.1.1",
      "198.18.0.1", "224.0.0.251", "255.255.255.255", "fd7a:115c:a1e0::1", "fe80::1", "::1",
    ] {
      #expect(!CaptureRoutes.covers(IPAddress(text)!), "\(text)")
    }
    for text in ["8.8.8.8", "1.1.1.1", "93.184.216.34", "2606:4700::1111", "3fff::1"] {
      #expect(CaptureRoutes.covers(IPAddress(text)!), "\(text)")
    }
  }
}
