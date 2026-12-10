import Testing
import WeftShared

@testable import WeftCore

/// Regression: the profile key names the network without IPv4 facts, and a profile saved under
/// a key the facts have since refined is found and re-keyed, never duplicated.
@Suite struct LinkProfileKeyTests {
  private let en1 = InterfaceID("en1", index: 5)
  private let mac = "aa:aa:aa:aa:aa:02"

  private func wifi(
    gateway4: IPAddress? = IPAddress("172.20.10.1"), gateway6: IPAddress? = nil,
    subnet4: CIDR? = CIDR("172.20.10.0/28"),
    subnet6: CIDR? = nil, mac: String? = "aa:aa:aa:aa:aa:02"
  ) -> LinkFacts {
    LinkFacts(
      id: en1, kind: .wifi, hardwarePort: "Wi-Fi", subnet4: subnet4, subnet6: subnet6, gateway4: gateway4,
      gateway6: gateway6, gatewayMAC: mac)
  }

  private func signature(_ facts: LinkFacts) -> String { facts.profileKey.signature }

  private func key(_ signature: String, port: String = "Wi-Fi") -> LinkProfileKey {
    LinkProfileKey(hardwarePort: port, signature: signature)
  }

  @Test func signatureNamesTheNetworkMostSpecificFirst() {
    #expect(signature(wifi()) == "172.20.10.1|\(mac)")  // the format profiles were always saved with
    #expect(signature(wifi(mac: nil)) == "172.20.10.1|-")  // ARP not resolved yet
    #expect(signature(wifi(gateway4: nil, gateway6: IPAddress("fe80::1"), mac: nil)) == "fe80::1|-")
    #expect(
      signature(wifi(gateway4: nil, subnet6: CIDR("2001:db8:1:2::/64"), mac: nil))
        == "172.20.10.0/28,2001:db8:1:2::/64|-")
    #expect(
      signature(wifi(gateway4: nil, subnet4: nil, subnet6: CIDR("2001:db8:1:2::/64"), mac: nil))
        == "2001:db8:1:2::/64|-")
    #expect(signature(wifi(gateway4: nil, subnet4: nil, mac: nil)) == "-|-")  // no address at all: no link
  }

  /// The audit's case: two IPv6-only networks on one port shared the one `-|-` profile.
  @Test func ipv6OnlyNetworksOnOnePortGetDifferentKeys() {
    let a = wifi(gateway4: nil, gateway6: IPAddress("fe80::1"), mac: nil)
    let b = wifi(gateway4: nil, gateway6: IPAddress("fe80::2"), mac: nil)
    #expect(a.profileKey.signature != b.profileKey.signature && a.profileKey.hardwarePort == b.profileKey.hardwarePort)
  }

  @Test func profileIsFoundAcrossTheMacArrivingAndLeaving() {
    let resolved = wifi()
    let pending = wifi(mac: nil)
    var profile = LinkProfile(key: pending.profileKey)
    profile.role = .reserve
    // The MAC arrives: the provisional profile is the same network's.
    #expect(resolved.profileIndex(in: [profile]) == 0 && pending.profileIndex(in: [profile]) == 0)
    // The MAC is gone again: the profile kept with a MAC still applies, the smallest signature first
    // whatever the array order; a router with another MAC is another network.
    let bb = LinkProfile(key: key("172.20.10.1|bb:bb:bb:bb:bb:02"))
    let aa = LinkProfile(key: resolved.profileKey)
    #expect(pending.profileIndex(in: [bb, aa]) == 1 && pending.profileIndex(in: [aa, bb]) == 0)
    #expect(wifi(mac: "cc:cc:cc:cc:cc:02").profileIndex(in: [bb]) == nil)
    // Another hardware port, another gateway: nothing.
    #expect(wifi().profileIndex(in: [LinkProfile(key: key("172.20.10.1|\(mac)", port: "Ethernet"))]) == nil)
    #expect(wifi(gateway4: IPAddress("10.0.0.1")).profileIndex(in: [aa]) == nil)
  }

  /// Compatibility: `-|-` was the key of every link without an IPv4 gateway; it is used for such a link
  /// again, and for nothing else.
  @Test func legacyNoGatewayProfileMatchesLinksWithoutAnIPv4Gateway() {
    let legacy = LinkProfile(key: key("-|-"))
    let v6only = wifi(gateway4: nil, gateway6: IPAddress("fe80::1"), mac: nil)
    #expect(v6only.profileIndex(in: [legacy]) == 0)
    #expect(wifi(gateway4: nil, mac: nil).profileIndex(in: [legacy]) == 0)
    #expect(wifi(mac: nil).profileIndex(in: [legacy]) == nil && wifi().profileIndex(in: [legacy]) == nil)
    #expect(
      LinkFacts(id: en1, kind: .ethernet, hardwarePort: "Ethernet", gateway6: IPAddress("fe80::1")).profileIndex(in: [
        legacy
      ])
        == nil)
  }

  @Test func rekeyMovesAProfileToTheCurrentKeyOnce() {
    var pending = LinkProfile(key: key("172.20.10.1|-"))
    pending.role = .reserve
    var profiles = [pending]
    #expect(LinkProfile.rekey(&profiles, for: [wifi()]))
    #expect(profiles.map(\.key) == [wifi().profileKey] && profiles[0].role == .reserve)
    #expect(!LinkProfile.rekey(&profiles, for: [wifi()]) && profiles.count == 1)
    // The old format's `-|-` takes the network the facts identify, once: the second link of the same port
    // without an IPv4 gateway gets nothing.
    var legacy = LinkProfile(key: key("-|-"))
    legacy.quota = Quota(bytes: 1, period: .day)
    profiles = [legacy]
    let a = wifi(gateway4: nil, gateway6: IPAddress("fe80::1"), mac: nil)
    let b = wifi(gateway4: nil, gateway6: IPAddress("fe80::2"), mac: nil)
    #expect(LinkProfile.rekey(&profiles, for: [a, b]))
    #expect(profiles.map(\.key) == [a.profileKey] && profiles[0].quota == Quota(bytes: 1, period: .day))
    #expect(b.profileIndex(in: profiles) == nil && !LinkProfile.rekey(&profiles, for: [a, b]))
  }

  /// The other way round is no refinement: a link that lost its ARP entry keeps using the profile saved
  /// with the MAC, which stays where it is.
  @Test func rekeyLeavesAKeyWithAMacAloneWhenTheMacIsUnknownNow() {
    var profiles = [LinkProfile(key: wifi().profileKey)]
    #expect(!LinkProfile.rekey(&profiles, for: [wifi(mac: nil)]))
    #expect(profiles.map(\.key) == [wifi().profileKey] && wifi(mac: nil).profileIndex(in: profiles) == 0)
  }
}
