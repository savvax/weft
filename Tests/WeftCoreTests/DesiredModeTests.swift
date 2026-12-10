import Testing
import WeftCore
import WeftShared

@Suite struct DesiredModeTests {
  @Test func twoLinksCapture() {
    let m = desiredMode(links: twoLinks(), routes: RoutingTable(physicalRoutes()))
    #expect(m == FamilyModes(v4: .capturing, v6: .waiting(.noFamily)))
  }

  @Test func ipv6CapturesWhenAnyUsableLinkHasIt() {
    var links = twoLinks()
    links[0].hasIPv6 = true
    let m = desiredMode(links: links, routes: RoutingTable(physicalRoutes(v6: true)))
    #expect(m == FamilyModes(v4: .capturing, v6: .capturing))
  }

  @Test func vpnOwningDefaultMeansPassThrough() {
    var routes = physicalRoutes()
    routes[0] = Route(destination: cidr("0.0.0.0/0"), gateway: nil, interface: utun9)
    #expect(desiredMode(links: twoLinks(), routes: RoutingTable(routes)).v4 == .passThrough(.vpnOwnsDefault))
  }

  @Test func openVpnHalvesMeanPassThrough() {
    let routes =
      physicalRoutes() + [
        Route(destination: cidr("0.0.0.0/1"), gateway: nil, interface: utun9),
        Route(destination: cidr("128.0.0.0/1"), gateway: nil, interface: utun9),
      ]
    #expect(desiredMode(links: twoLinks(), routes: RoutingTable(routes)).v4 == .passThrough(.routeCoversCapture))
  }

  /// Idle utuns with interface-bound routes do not trigger pass-through.
  @Test func idleScopedUtunIsIgnored() {
    let routes =
      physicalRoutes() + [
        Route(destination: cidr("0.0.0.0/0"), gateway: nil, interface: utun9, isScoped: true),
        Route(destination: cidr("0.0.0.0/1"), gateway: nil, interface: utun9, isScoped: true),
      ]
    #expect(desiredMode(links: twoLinks(), routes: RoutingTable(routes)).v4 == .capturing)
  }

  @Test func waitingReasons() {
    let routes = RoutingTable(physicalRoutes())
    #expect(desiredMode(links: [twoLinks()[0]], routes: routes).v4 == .waiting(.oneLink))
    var dup = twoLinks()
    dup[1].duplicateOf = en0
    #expect(desiredMode(links: dup, routes: routes).v4 == .waiting(.sameRouter))
    var broken = twoLinks()
    broken[1].health = .noInternet
    #expect(desiredMode(links: broken, routes: routes).v4 == .waiting(.oneLink))
    var reserve = twoLinks()
    reserve[1].role = .reserve
    #expect(desiredMode(links: reserve, routes: routes).v4 == .waiting(.oneLink))
    var overflow = twoLinks()
    overflow[1].role = .overflow
    #expect(desiredMode(links: overflow, routes: routes).v4 == .capturing)
    #expect(desiredMode(links: twoLinks(), routes: RoutingTable([])).v4 == .waiting(.noFamily))
  }
}
