import Testing
import WeftShared

/// Text forms, prefixes and decoder inputs beyond the fixed-layout tests.
@Suite struct EdgeCaseTests {
  @Test func ipv6TextForms() {
    #expect(IPAddress("::") == .v6(0))
    #expect(IPAddress("1::") == .v6(UInt128(1) << 112))
    #expect(IPAddress("::1") == .v6(1))
    #expect(IPAddress("1:2:3:4:5:6:7:8") == .v6(0x0001_0002_0003_0004_0005_0006_0007_0008))
    #expect(IPAddress("2001:DB8::1") == IPAddress("2001:db8:0:0:0:0:0:1"))
    #expect(IPAddress("1:2:3:4:5:6:7::") == IPAddress("1:2:3:4:5:6:7:0"))
    #expect(IPAddress("::ffff:0102:0304") == IPAddress("::ffff:1.2.3.4"))
    #expect(IPAddress("1:2:3:4:5:6:1.2.3.4") == IPAddress("1:2:3:4:5:6:102:304"))
    #expect(IPAddress("::1.2.3.4") == IPAddress("::102:304"))
    for bad in [
      "1:2:3:4:5:6:7:8::", "1:2:3:4:5:6:7:8:9", "1:2:3:4:5:6:7", ":1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7:8:",
      "1:::2", ":::", "::::", ":", "1.2.3.4:5", "1::2::3", "1:2:3:4:5:6:7:1.2.3.4", "::ffff:1.2.3.256",
      "1:2:3:4:5:6:7:8 ", " 1:2:3:4:5:6:7:8", "0x1::", "g::", "1:2:3:4:5:6:7:8%en0", "1:2:3:4:5:6:7:8/64",
      ":1:", ":ffff:", ":1:2:",  // a review finding: a group between two edge colons was dropped
    ] {
      #expect(IPAddress(bad) == nil, "\(bad)")
    }
  }

  @Test func ipv4TextForms() {
    #expect(IPAddress("0.0.0.0") == .v4(0) && IPAddress("255.255.255.255") == .v4(UInt32.max))
    #expect(IPAddress("01.2.3.4") == .v4(0x0102_0304))
    for bad in [
      "1..2.3", ".1.2.3.4", "1.2.3.4.", "+1.2.3.4", "-1.2.3.4", "1.2.3.4 ", " 1.2.3.4", "1.2.3.300", "1.2.3.0000",
    ] {
      #expect(IPAddress(bad) == nil, "\(bad)")
    }
  }

  @Test func ipv6DescriptionFollowsRFC5952() {
    #expect(IPAddress("1:0:0:2:0:0:0:3")!.description == "1:0:0:2::3")  // the longest run wins
    #expect(IPAddress("0:0:1:0:0:2:0:0")!.description == "::1:0:0:2:0:0")  // the first one on ties
    #expect(IPAddress("1:0:2:0:3:0:4:0")!.description == "1:0:2:0:3:0:4:0")  // single zero groups stay
    #expect(IPAddress("1:0:0:0:0:0:0:0")!.description == "1::")
    #expect(IPAddress("0:0:0:0:0:0:0:1")!.description == "::1")
    let bytes: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    #expect(IPAddress(bytes: bytes)?.description == "2001:db8::1")
  }

  @Test func byteForms() {
    #expect(IPAddress(bytes: []) == nil && IPAddress(bytes: [UInt8](repeating: 1, count: 17)) == nil)
    #expect(IPAddress.v4(UInt32.max).bytes == [255, 255, 255, 255])
    #expect(IPAddress.v6(UInt128.max).bytes == [UInt8](repeating: 0xff, count: 16))
    #expect(IPAddress(bytes: [UInt8](repeating: 0xff, count: 15) + [0xfe]) == .v6(UInt128.max - 1))
  }

  @Test func cidrEdgePrefixes() {
    #expect(CIDR("0.0.0.0/0") == CIDR(.v4(UInt32.max), prefix: 0))
    #expect(CIDR("::/0") == CIDR(.v6(UInt128.max), prefix: 0))
    #expect(CIDR("255.255.255.255/32")?.halves == nil)
    #expect(CIDR("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff/128")?.halves == nil)
    #expect(CIDR(.v6(1), prefix: 200) == CIDR("::1/128"))  // clamped to the family width
    #expect(CIDR("::/128")!.contains(IPAddress("::")!) && CIDR("::/127")!.contains(IPAddress("::1")!))
    #expect(CIDR("0.0.0.0/0")!.contains(CIDR("255.255.255.255/32")!))
    #expect(!CIDR("255.255.255.255/32")!.contains(CIDR("0.0.0.0/0")!))
    #expect(CIDR("::/0")!.contains(CIDR("e000::/3")!) && !CIDR("e000::/3")!.contains(CIDR("::/0")!))
    #expect(CIDR("0.0.0.0/0")!.halves.map { [$0.0, $0.1] } == [CIDR("0.0.0.0/1")!, CIDR("128.0.0.0/1")!])
    #expect(CIDR("8000::/1")!.halves.map { [$0.0, $0.1] } == [CIDR("8000::/2")!, CIDR("c000::/2")!])
    for bad in [
      "1.0.0.0", "1.0.0.0/", "/8", "1.0.0.0/8/8", "1.0.0.0/+8", "1.0.0.0/-8", "1.0.0.0/ 8", "1.0.0.0/8 ",
      " 1.0.0.0/8", "1.0.0.0/256", "1.0.0.0/999", "1.0.0.0/x", "0.0.0.1/0", "1.64.0.0/9", "::1/0", "2000::/2",
    ] {
      #expect(CIDR(bad) == nil, "\(bad)")
    }
  }

  @Test func decoderRejections() {
    let open: [UInt8] = [0x57, 0x46, 1, 1, 0, 0, 0, 0]
    var bad: [[UInt8]] = [[], Array(open.prefix(7)), open + [0], [0x46, 0x57, 1, 1, 0, 0, 0, 0]]
    for (index, value) in [(0, UInt8(0)), (1, 0), (3, 0), (3, 5), (3, 255), (4, 1), (4, 4), (5, 1), (6, 1), (7, 1)] {
      var bytes = open
      bytes[index] = value
      bad.append(bytes)
    }
    for flags in [UInt8(4), 8, 255] { bad.append([0x57, 0x46, 1, 2, flags, 0, 0, 0]) }  // only bits 0 and 1
    for bytes in bad { #expect(HelperRequest(decoding: bytes) == nil, "\(bytes)") }
    // The version is checked elsewhere: any major decodes.
    #expect(
      HelperRequest(decoding: [0x57, 0x46, 200, 2, 2, 0, 0, 0])
        == HelperRequest(.capture(v4: false, v6: true), major: 200))

    let ok = HelperResponse(status: .ok).encoded()
    var badResponses: [[UInt8]] = [
      [], Array(ok.prefix(15)), ok + [0], [0x46, 0x57, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    ]
    for (index, value) in [(4, UInt8(6)), (4, 255), (5, 8), (5, 255), (7, 1)] {
      var bytes = ok
      bytes[index] = value
      badResponses.append(bytes)
    }
    for index in [8, 11, 12, 15] {  // tun fields without the tun flag
      var bytes = ok
      bytes[index] = 1
      badResponses.append(bytes)
    }
    for bytes in badResponses { #expect(HelperResponse(decoding: bytes) == nil, "\(bytes)") }
  }
}
