import Testing
import WeftCore
import WeftShared

/// IPv6 paths of `desiredMode` and tie-breaking of the oracle, beyond the fixed scenarios.
@Suite struct DesiredModeEdgeTests {
  @Test func ipv6DuplicateIsTheSameRouter() {
    var links = twoLinks(v6: true)
    links[1].duplicateOf = en0
    let m = desiredMode(links: links, routes: RoutingTable(physicalRoutes(v6: true)))
    #expect(m == FamilyModes(v4: .waiting(.sameRouter), v6: .waiting(.sameRouter)))
  }

  /// The only link with IPv6 is not usable: IPv6 has no family; IPv4 has one usable link.
  @Test func ipv6WithoutUsableIPv6LinkHasNoFamily() {
    var links = twoLinks()
    links[0].hasIPv6 = true
    links[0].role = .reserve
    let m = desiredMode(links: links, routes: RoutingTable(physicalRoutes(v6: true)))
    #expect(m == FamilyModes(v4: .waiting(.oneLink), v6: .waiting(.noFamily)))
  }

  @Test func v6DefaultOnAVpnIsPassThroughWhileV4Captures() {
    var routes = physicalRoutes(v6: true)
    routes[routes.count - 1] = Route(destination: cidr("::/0"), gateway: IPAddress("fe80::1"), interface: utun9)
    let m = desiredMode(links: twoLinks(v6: true), routes: RoutingTable(routes))
    #expect(m == FamilyModes(v4: .capturing, v6: .passThrough(.vpnOwnsDefault)))
  }

  @Test func v6ForeignRouteCoveringCaptureIsPassThrough() {
    let routes = physicalRoutes(v6: true) + [Route(destination: cidr("2000::/3"), gateway: nil, interface: utun9)]
    #expect(RoutingTable(routes).routeCoveringCapture(.v6)?.interface == utun9)
    #expect(
      desiredMode(links: twoLinks(v6: true), routes: RoutingTable(routes)).v6 == .passThrough(.routeCoversCapture))
  }

  @Test func longestPrefixTiesKeepTableOrder() {
    let first = Route(destination: cidr("10.0.0.0/8"), gateway: nil, interface: en1)
    let second = Route(destination: cidr("10.0.0.0/8"), gateway: nil, interface: en0)
    let narrower = Route(destination: cidr("10.1.0.0/16"), gateway: nil, interface: utun9)
    #expect(RoutingTable([first, second]).naturalRoute(to: v4("10.1.1.1")) == first)
    #expect(RoutingTable([second, first, narrower]).naturalRoute(to: v4("10.1.1.1")) == narrower)
    #expect(RoutingTable([first, second]).defaultRoute(.v4) == nil)
    let defaultOnEn1 = Route(destination: cidr("0.0.0.0/0"), gateway: nil, interface: en1)
    #expect(RoutingTable([second, defaultOnEn1]).defaultRoute(.v4)?.interface == en1)
  }
}
