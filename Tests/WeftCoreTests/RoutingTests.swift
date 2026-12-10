import Testing
import WeftCore
import WeftShared

@Suite struct RoutingTests {
  @Test func naturalRouteIsLongestNonScopedMatch() {
    var routes = physicalRoutes()
    routes.append(Route(destination: cidr("10.8.0.0/16"), gateway: nil, interface: utun9))
    routes.append(Route(destination: cidr("8.8.8.0/24"), gateway: nil, interface: utun9, isScoped: true))
    let t = RoutingTable(routes)
    #expect(t.naturalRoute(to: v4("10.8.1.1"))?.interface == utun9)
    #expect(t.naturalRoute(to: v4("8.8.8.8"))?.interface == en0)  // scoped route ignored
    #expect(t.naturalRoute(to: v4("192.168.1.7"))?.destination == cidr("192.168.1.0/24"))
    #expect(t.defaultRoute(.v4)?.interface == en0 && t.defaultRoute(.v6) == nil)
    #expect(t.naturalRoute(to: IPAddress("2001:db8::1")!) == nil)
  }

  @Test func foreignRouteCoveringCapture() {
    let base = physicalRoutes()
    func covering(_ extra: [Route]) -> Route? { RoutingTable(base + extra).routeCoveringCapture(.v4) }
    let halves = [
      Route(destination: cidr("0.0.0.0/1"), gateway: nil, interface: utun9),
      Route(destination: cidr("128.0.0.0/1"), gateway: nil, interface: utun9),
    ]
    #expect(covering(halves) != nil)
    #expect(covering([Route(destination: cidr("8.0.0.0/7"), gateway: nil, interface: utun9)]) != nil)
    #expect(covering([Route(destination: cidr("1.2.3.0/24"), gateway: nil, interface: utun9)]) == nil)
    #expect(covering([Route(destination: cidr("10.0.0.0/8"), gateway: nil, interface: utun9)]) == nil)
    #expect(
      covering(
        halves.map {
          var r = $0
          r.isScoped = true
          return r
        }) == nil)
    #expect(covering([]) == nil)  // the default route itself never counts
  }

  @Test func removingAdapter() {
    let t = RoutingTable(physicalRoutes() + [Route(destination: cidr("8.0.0.0/8"), gateway: nil, interface: utun9)])
    #expect(t.removing(interface: "utun9") == RoutingTable(physicalRoutes()))
  }
}
