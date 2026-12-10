import Darwin
import Testing
import WeftShared

@testable import weft_helper

/// The IPv6 address request carries the plan's address and mask bytes (it once carried an array's pointer).
@Test func ipv6AliasRequestCarriesTheAddressAndMask() {
  let plan = TunAddressPlan.candidates[0]
  var request = Tun.aliasRequest6("utun9", plan)
  let address = withUnsafeBytes(of: &request.ifra_addr) { Array($0) }
  let mask = withUnsafeBytes(of: &request.ifra_prefixmask) { Array($0) }
  let name = withUnsafeBytes(of: &request.ifra_name) { Array($0.prefix(6)) }
  #expect(address == Routes.address(plan.local6))
  #expect(mask == Routes.address(Routes.netmask(64, family: .v6)))
  #expect(name == Array("utun9".utf8) + [0])
  #expect(request.ifra_flags == IN6_IFF_NODAD && request.ifra_lifetime.ia6t_vltime == UInt32.max)
}
