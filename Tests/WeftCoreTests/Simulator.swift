import WeftCore
import WeftShared

/// Deterministic scheduler simulator. Time advances in one-second ticks. Each tick:
/// flows that start now are decided, then each link's true capacity is shared max-min fairly among its
/// flows, then `FlowPolicy.observe` gets the bytes. No cross traffic, download direction only.
struct Simulator {
  struct Link {
    var state: LinkState
    var trueMbps: Double
  }

  struct Flow {
    var id: FlowID
    var destination: Endpoint
    var start: Int
    var end: Int
    /// Mbit/s the flow could use alone; `.infinity` for bulk downloads.
    var demandMbps: Double
    var link: LinkID?
    var bytes: Double = 0
  }

  var policy: FlowPolicy
  var links: [Link]
  var flows: [Flow] = []
  var rules: [Rule] = []
  var decisions: [(FlowID, Decision)] = []
  var now = 0
  /// Per tick, per link: Mbit/s carried.
  var history: [[LinkID: Double]] = []

  init(tuning: Tuning = .standard, links: [Link], estimates: [LinkID: Double]) {
    policy = FlowPolicy(tuning: tuning)
    self.links = links
    for (id, mbps) in estimates.sorted(by: { $0.key < $1.key }) { policy.setCapacity(.mbps(mbps, mbps / 4), for: id) }
  }

  mutating func add(_ count: Int, to destination: Endpoint, at start: Int, until end: Int, demandMbps: Double) {
    for _ in 0..<count {
      flows.append(
        Flow(id: FlowID(flows.count + 1), destination: destination, start: start, end: end, demandMbps: demandMbps))
    }
  }

  var world: World {
    var routes = [Route(destination: CIDR(.v4(0), prefix: 0), gateway: .v4(0xC0A8_0101), interface: links[0].state.id)]
    for l in links.dropFirst() {
      routes.append(
        Route(destination: CIDR(.v4(0), prefix: 0), gateway: .v4(0xC0A8_0101), interface: l.state.id, isScoped: true))
    }
    return World(
      links: links.map(\.state), routes: RoutingTable(routes), rules: RuleSet(rules),
      modes: FamilyModes(v4: .capturing, v6: .waiting(.noFamily)), now: Instant(.seconds(now)))
  }

  mutating func run(until end: Int) {
    while now < end { step() }
  }

  mutating func step() {
    let t = Instant(.seconds(now))
    for i in flows.indices where flows[i].start == now {
      let f = flows[i]
      let request = FlowRequest(
        id: f.id, transport: .tcp, source: Endpoint(.v4(0xC612_0001), UInt16(1024 + f.id)), destination: f.destination)
      let d = policy.decide(request, in: world)
      decisions.append((f.id, d))
      switch d {
      case .managed(let link, _, _): flows[i].link = link
      case .passThrough(let iface, _): flows[i].link = iface
      case .reject: flows[i].link = nil
      }
    }
    for i in flows.indices where flows[i].end == now && flows[i].link != nil {
      policy.flowClosed(flows[i].id, now: t)
    }
    var carried: [LinkID: Double] = [:]
    var flowBytes: [FlowID: ByteCounts] = [:]
    for li in links.indices {
      let id = links[li].state.id
      let active = flows.indices.filter { flows[$0].link == id && flows[$0].start <= now && now < flows[$0].end }
      let rates = Self.maxMinShare(capacity: links[li].trueMbps, demands: active.map { flows[$0].demandMbps })
      for (k, fi) in active.enumerated() {
        flows[fi].bytes += rates[k] * 1e6 / 8
        flowBytes[flows[fi].id] = ByteCounts(rx: UInt64(rates[k] * 1e6 / 8), tx: 0)
      }
      let total = rates.reduce(0, +)
      carried[id] = total
      links[li].state.rate = .mbps(total, 0)
    }
    history.append(carried)
    now += 1
    let sample = TrafficSample(
      now: Instant(.seconds(now)), interval: .seconds(1),
      links: carried.mapValues { ByteCounts(rx: UInt64($0 * 1e6 / 8), tx: 0) }, flows: flowBytes)
    policy.observe(sample, links: links.map(\.state))
  }

  static func maxMinShare(capacity: Double, demands: [Double]) -> [Double] {
    var out = [Double](repeating: 0, count: demands.count)
    var left = capacity
    var order = demands.indices.sorted { demands[$0] < demands[$1] }
    while !order.isEmpty {
      let share = left / Double(order.count)
      let i = order.removeFirst()
      out[i] = min(demands[i], share)
      left -= out[i]
    }
    return out
  }

  func count(on link: LinkID) -> Int { flows.filter { $0.link == link }.count }
  func bytes(on link: LinkID) -> Double { flows.filter { $0.link == link }.reduce(0) { $0 + $1.bytes } }
}
