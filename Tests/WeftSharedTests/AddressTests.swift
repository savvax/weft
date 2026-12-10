import Testing
import WeftShared

@Suite struct AddressTests {
  @Test func parseAndFormat() {
    #expect(IPAddress("10.1.2.3") == .v4(0x0A01_0203))
    #expect(IPAddress("2000::1") == .v6((0x2000 << 112) | 1))
    #expect(IPAddress("::ffff:1.2.3.4") == .v6(0xFFFF_0102_0304))
    for bad in ["", "1.2.3", "1.2.3.256", "1.2.3.4.5", "01.2.3.4x", "::1::", "12345::", "fe80::1%en0", "1.2.3.4/8"] {
      #expect(IPAddress(bad) == nil, "\(bad)")
    }
    #expect(IPAddress.v4(0x0A01_0203).description == "10.1.2.3")
    #expect(IPAddress("2001:0db8:0000:0000:0000:0000:0000:0001")!.description == "2001:db8::1")
    #expect(IPAddress("2001:db8:0:1:0:0:0:1")!.description == "2001:db8:0:1::1")
    #expect(IPAddress("::")!.description == "::")
  }

  @Test func bytes() {
    #expect(IPAddress.v4(0x0A01_0203).bytes == [10, 1, 2, 3])
    #expect(IPAddress(bytes: [10, 1, 2, 3]) == .v4(0x0A01_0203))
    #expect(IPAddress(bytes: [UInt8](repeating: 0, count: 15) + [1]) == .v6(1))
    #expect(IPAddress(bytes: [1, 2, 3]) == nil)
  }

  @Test func cidr() {
    let c = CIDR("8.0.0.0/7")!
    #expect(c.halves.map { [$0.0, $0.1] } == [CIDR("8.0.0.0/8")!, CIDR("9.0.0.0/8")!])
    #expect(c.contains(IPAddress("9.255.255.255")!) && !c.contains(IPAddress("10.0.0.0")!))
    #expect(c.contains(CIDR("9.1.0.0/16")!) && !c.contains(CIDR("8.0.0.0/6")!))
    #expect(!c.contains(IPAddress("::1")!))
    #expect(CIDR("1.0.0.1/8") == nil && CIDR("1.0.0.0/33") == nil && CIDR("2000::/129") == nil)
    #expect(CIDR(.v4(0x0102_0304), prefix: 8) == CIDR("1.0.0.0/8"))
    #expect(CIDR("1.2.3.4/32")!.halves == nil)
    #expect(CIDR("0.0.0.0/0")!.contains(IPAddress("255.1.1.1")!))
  }
}
