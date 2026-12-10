import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

typealias TP = TestPackets

let en0 = InterfaceID("en0", index: 4)
let en1 = InterfaceID("en1", index: 5)
let utun9 = InterfaceID("utun9", index: 30)
let plan = TunAddressPlan.candidates[0]
let app = Endpoint(plan.local4, 50_000)
let remote = Endpoint(.v4(0x5DB8_D822), 443)  // 93.184.216.34

func route(_ text: String, _ iface: InterfaceID, gateway: String? = nil, scoped: Bool = false) -> Route {
  Route(destination: CIDR(text)!, gateway: gateway.flatMap(IPAddress.init), interface: iface, isScoped: scoped)
}

let physicalRoutes = [
  route("0.0.0.0/0", en0, gateway: "192.168.1.1"),
  route("0.0.0.0/0", en1, gateway: "172.20.10.1", scoped: true),
  route("192.168.1.0/24", en0),
  route("172.20.10.0/28", en1),
]

/// Weft's adapter, as the helper names it in `TunInfo(unit: 7)`; `utun9` stands for a foreign VPN's.
let adapter = InterfaceID("utun7", index: 7)
/// The IPv4 capture routes as the helper installs them: on the adapter, link-layer.
let captureRoutes = CaptureRoutes.routes(.v4).map { Route(destination: $0, gateway: nil, interface: adapter) }

let ethernet = LinkFacts(
  id: en0, kind: .ethernet, hardwarePort: "Ethernet", subnet4: CIDR("192.168.1.0/24"),
  gateway4: IPAddress("192.168.1.1"), gatewayMAC: "aa:aa:aa:aa:aa:01")
let wifi = LinkFacts(
  id: en1, kind: .wifi, hardwarePort: "Wi-Fi", subnet4: CIDR("172.20.10.0/28"), gateway4: IPAddress("172.20.10.1"),
  gatewayMAC: "aa:aa:aa:aa:aa:02")

/// An engine wired to fakes, with helpers to bring it to the capturing state.
@EngineActor final class Harness {
  let tun = FakeTun()
  let helper = FakeHelper()
  let routes = FakeRoutes(RoutingTable(physicalRoutes))
  let links = FakeLinks([ethernet, wifi])
  let tcp = FakeTcp()
  let datagrams = FakeDatagrams()
  let probe = FakeProbe()
  let store: FakeStore
  let clock = FakeClock()
  let engine: Engine
  var snapshots: [StatusSnapshot] = []

  /// `stored` is the file the app would have saved before: profiles of an older format, for one.
  init(tuning: Tuning = .standard, stored: PersistentState = PersistentState()) {
    let store = FakeStore(stored)
    self.store = store
    let ports = EnginePorts(
      helper: helper, routes: routes, links: links, tcp: tcp, datagrams: datagrams, probe: probe, store: store)
    let clock = self.clock
    engine = Engine(ports: ports, tuning: tuning, now: { clock.now })
    engine.onSnapshot = { [unowned self] in self.snapshots.append($0) }
    engine.start()
  }

  /// Enabled, helper session open, adapter handed over.
  func open() {
    engine.handle(.setEnabled(true))
    helper.emit(.opened(TunInfo(unit: 7, plan: 0, mtu: 1500), version: HelperVersion(major: 1, minor: 0), tun: tun))
  }

  /// Open and IPv4 capture confirmed by the helper. From here on the fake routing table holds the capture
  /// routes, as the kernel would: a table a test sets without them means they were removed.
  func capture() {
    open()
    routes.table = RoutingTable(physicalRoutes + captureRoutes)
    helper.emit(.captureSet(v4: true, v6: false))
  }

  func tick(_ seconds: Int = 1) {
    for _ in 0..<seconds {
      clock.advance(.seconds(1))
      engine.tick()
    }
  }

  var listener: Endpoint { Endpoint(plan.local4, tcp.listening[plan.local4] ?? 0) }

  /// Sends a SYN and returns the dial it caused.
  @discardableResult func syn(from: Endpoint = app, to: Endpoint = remote, seq: UInt32 = 1000) -> FakeTcp.Dial? {
    let before = tcp.dials.count
    tun.inject(TP.tcp(from: from, to: to, flags: .syn, seq: seq))
    return tcp.dials.count > before ? tcp.dials.last : nil
  }

  /// A complete managed TCP flow: SYN, dial, connect, rewritten SYN, accept. Returns (app side, outgoing side).
  func establish(from: Endpoint = app, to: Endpoint = remote) -> (app: FakeStream, out: FakeStream)? {
    guard let dial = syn(from: from, to: to) else { return nil }
    let out = FakeStream()
    tcp.connect(dial.id, out)
    guard let rewritten = tun.takeWritten().last, rewritten.flags == .syn else { return nil }
    let inbound = FakeStream()
    tcp.accept(inbound, from: rewritten.sourceEndpoint)
    return (inbound, out)
  }
}
