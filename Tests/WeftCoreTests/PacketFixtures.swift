import WeftCore
import WeftFakes
import WeftShared

typealias TP = TestPackets

let plan = TunAddressPlan.candidates[0]
let app4 = Endpoint(plan.local4, 50_000)
let app6 = Endpoint(plan.local6, 50_000)
let remote4 = Endpoint(.v4(0x5DB8_D822), 443)  // 93.184.216.34
let remote6 = Endpoint(.v6(0x2606_2800_0220_0001_0248_1893_25c8_1946), 443)

func makeNat(capacity: Int = 16_000) -> NatTable {
  NatTable(plan: plan, listenerPort4: 7001, listenerPort6: 7002, capacity: capacity)
}

func buffer(_ packet: [UInt8]) -> [UInt8] { packet + [UInt8](repeating: 0, count: 65_536 - packet.count) }

/// Runs `process` on a copy and returns the action plus the packet bytes it left (first `length` bytes).
func run(_ packet: [UInt8], _ nat: NatTable) -> (PacketAction, TP.Parsed?) {
  var b = buffer(packet)
  let action = process(&b, length: packet.count, nat: nat)
  switch action {
  case .write(let n), .reply(let n, _): return (action, TP.parse(Array(b[0..<n])))
  default: return (action, nil)
  }
}
