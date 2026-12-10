import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

/// One monitor and one routing socket for the whole suite: each `LinkMonitor` starts an unscoped
/// `NWPathMonitor`, a watcher per interface and configd round trips, which a monitor per test would
/// multiply for nothing.
@EngineActor private let monitor = LinkMonitor()
@EngineActor private let routes = RouteSocket()

/// `LinkMonitor` and its pure helpers against this Mac: read-only, no root.
@Suite @EngineActor struct LinkMonitorTests {
  @Test func candidatesAreEnAndFethOnly() {
    for name in ["en0", "en12", "feth0", "feth9"] { #expect(InterfaceAddresses.isCandidate(name)) }
    let excluded = [
      "utun0", "ipsec0", "bridge0", "bridge100", "awdl0", "llw0", "anpi0", "anpi1", "ap1", "nan0", "gif0",
      "stf0", "lo0", "vmenet0",
    ]
    for name in excluded { #expect(!InterfaceAddresses.isCandidate(name)) }
  }

  @Test func prefixIsTheLeadingOnesOfTheNetmask() {
    #expect(InterfaceAddresses.prefixLength(ofNetmask: 0xffff_ff00) == 24)
    #expect(InterfaceAddresses.prefixLength(ofNetmask: 0xffff_ffff) == 32)
    #expect(InterfaceAddresses.prefixLength(ofNetmask: 0) == 0)
    #expect(InterfaceAddresses.prefixLength(ofNetmask: 0xffff_00ff) == 16)
  }

  /// Regression: the IPv6 prefix of an interface, and which one names its network.
  @Test func ipv6PrefixIsTheLeadingOnesOfTheNetmask() {
    let address = IPAddress("2001:db8::1")!.bytes
    let ones = [UInt8](repeating: 0xff, count: 8) + [UInt8](repeating: 0, count: 8)
    #expect(InterfaceAddresses.prefix6(address, ones) == CIDR("2001:db8::/64"))
    #expect(InterfaceAddresses.prefix6(address, [UInt8](repeating: 0xff, count: 16)) == CIDR("2001:db8::1/128"))
    #expect(InterfaceAddresses.prefix6(address, [UInt8](repeating: 0xff, count: 4)) == nil)
    let linkLocal = CIDR("fe80::/64")!
    let global = CIDR("2001:db8:1:2::/64")!
    let other = CIDR("2001:db8:8:8::/64")!
    #expect(InterfaceAddresses.preferred(nil, linkLocal) == linkLocal)
    #expect(InterfaceAddresses.preferred(linkLocal, global) == global)
    #expect(InterfaceAddresses.preferred(global, linkLocal) == global)
    #expect(
      InterfaceAddresses.preferred(global, other) == global && InterfaceAddresses.preferred(other, global) == global)
  }

  @Test func kindFollowsTypeThenTetherNames() {
    #expect(HardwarePorts.kind(type: "Ethernet", hardwarePort: "Ethernet Adapter (en5)", name: "en5") == .ethernet)
    #expect(HardwarePorts.kind(type: "IEEE80211", hardwarePort: "Wi-Fi", name: "en0") == .wifi)
    #expect(HardwarePorts.kind(type: "Ethernet", hardwarePort: "iPhone USB", name: "en7") == .tether)
    #expect(HardwarePorts.kind(type: "Ethernet", hardwarePort: "Bluetooth PAN", name: "en8") == .tether)
    #expect(HardwarePorts.kind(type: "Ethernet", hardwarePort: "USB LAN", name: "feth0") == .tether)
    #expect(HardwarePorts.kind(type: "Bridge", hardwarePort: "Thunderbolt Bridge", name: "bridge0") == .other)
    #expect(HardwarePorts.kind(type: nil, hardwarePort: "en4", name: "en4") == .other)
  }

  @Test func portsOfThisMacAreNamed() {
    let ports = HardwarePorts.read()
    #expect(ports["en0"] != nil, "every Mac has an en0")
    #expect(ports.values.allSatisfy { !$0.type.isEmpty && !$0.name.isEmpty })
  }

  /// Interfaces that are up without an address (Thunderbolt bridge members, idle adapters) are not
  /// listed; everything listed has an index, a hardware port and a gateway that the table confirms.
  @Test func currentListsAddressedCandidates() {
    let facts = monitor.current()
    #expect(!facts.isEmpty, "this Mac has an addressed en* interface")
    let names = facts.map(\.id.name)
    #expect(names == Set(names).sorted())
    #expect(facts.allSatisfy { InterfaceAddresses.isCandidate($0.id.name) && $0.id.index > 0 })
    #expect(facts.allSatisfy { !$0.hardwarePort.isEmpty })
    for fact in facts {
      if let subnet = fact.subnet4 { #expect(subnet.family == .v4) }
      if let subnet = fact.subnet6 { #expect(subnet.family == .v6) }
      if let mac = fact.gatewayMAC { #expect(mac == mac.lowercased() && mac.count == 17) }
    }
    let table = routes.snapshot().routes
    for fact in facts {
      for gateway in [fact.gateway4, fact.gateway6].compactMap({ $0 }) {
        #expect(table.contains { $0.isDefault && $0.interface == fact.id && $0.gateway == gateway })
      }
    }
  }

  @Test func countersCoverCurrentInterfacesAndNeverDecrease() {
    let names = Set(monitor.current().map(\.id.name))
    let first = monitor.counters()
    #expect(first.keys.allSatisfy { InterfaceAddresses.isCandidate($0) })
    #expect(names.isSubset(of: first.keys))
    let second = monitor.counters()
    for (name, counts) in first {
      if let later = second[name] {
        #expect(later.rx >= counts.rx && later.tx >= counts.tx, "\(name)")
      }
    }
  }

  /// The unscoped path monitor's first report installs a path monitor for at least the main interface;
  /// the monitor must take whatever else arrives and keep answering.
  @Test func monitorLivesAndTakesPathUpdates() async throws {
    monitor.onChange = { _ = monitor.current() }
    let names = Set(monitor.current().map(\.id.name))
    try await waitUntil("the path monitors") { !Set(monitor.monitored).isDisjoint(with: names) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(Set(monitor.monitored).allSatisfy { InterfaceAddresses.isCandidate($0) })
    #expect(!monitor.current().isEmpty)
  }

  /// Regression: a second monitor on purpose. Releasing it must release it and close its routing socket.
  @Test func releasingTheMonitorClosesItsSocket() async throws {
    var fresh: LinkMonitor? = LinkMonitor()
    let fd = try #require(fresh).routeFD
    try #require(fd >= 0, "the kernel refused the routing socket")
    let mark = try markSocket(fd)
    weak let released = fresh
    fresh = nil
    #expect(released == nil)
    // `deinit` cancelled the source; its cancel handler closes the descriptor a few queue turns later.
    try await waitUntil("the descriptor is closed") { !isMarked(fd, mark) }
  }
}
