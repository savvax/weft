import WeftCore
import WeftShared

let en0 = InterfaceID("en0", index: 4)
let en1 = InterfaceID("en1", index: 5)
let utun9 = InterfaceID("utun9", index: 30)

func v4(_ s: String) -> IPAddress { IPAddress(s)! }
func cidr(_ s: String) -> CIDR { CIDR(s)! }

/// en0 and en1 each with a gateway; en0 is the primary (first default route).
func physicalRoutes(v6: Bool = false) -> [Route] {
  var r = [
    Route(destination: cidr("0.0.0.0/0"), gateway: v4("192.168.1.1"), interface: en0),
    Route(destination: cidr("0.0.0.0/0"), gateway: v4("172.20.10.1"), interface: en1, isScoped: true),
    Route(destination: cidr("192.168.1.0/24"), gateway: nil, interface: en0),
    Route(destination: cidr("172.20.10.0/28"), gateway: nil, interface: en1),
  ]
  if v6 {
    r.append(Route(destination: cidr("::/0"), gateway: IPAddress("fe80::1"), interface: en0))
  }
  return r
}

func twoLinks(v6: Bool = false) -> [LinkState] {
  [
    LinkState(id: en0, kind: .ethernet, hasIPv6: v6),
    LinkState(id: en1, kind: .wifi, hasIPv6: v6),
  ]
}
