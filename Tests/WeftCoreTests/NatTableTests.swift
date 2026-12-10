import Testing
import WeftCore
import WeftFakes
import WeftShared

struct NatTableTests {
  /// Unique for any combination of addresses and ports, including foreign sources (VMs, sharing).
  @Test func mappingIsABijection() throws {
    var nat = makeNat()
    var seen: [Endpoint: FlowKey] = [:]
    let sources = [app4.address, IPAddress.v4(0xC0A8_0202), .v4(0x0A00_0005)]
    let dests = [remote4.address, .v4(0x0101_0101)]
    for s in sources {
      for d in dests {
        for sp in [UInt16(1), 50_000, 65_535] {
          for dp in [UInt16(80), 443] {
            let key = FlowKey(source: Endpoint(s, sp), destination: Endpoint(d, dp))
            let poolOpt = nat.insert(key)
            let pool = try #require(poolOpt)
            #expect(seen[pool] == nil, "pool endpoint reused: \(pool)")
            seen[pool] = key
            #expect(nat.insert(key) == pool)  // idempotent
            #expect(plan.network4.contains(pool.address) && pool.address != plan.local4)
            #expect(pool.address != plan.network4.address && pool.port >= 1024)
          }
        }
      }
    }
    for (pool, key) in seen {
      #expect(nat.flow(forPool: pool) == key && nat.pool(for: key) == pool)
    }
    #expect(nat.count == seen.count)
  }

  @Test func capacityAndRemoval() throws {
    var nat = makeNat(capacity: 2)
    let a = FlowKey(source: app4, destination: remote4)
    let b = FlowKey(source: Endpoint(app4.address, 2), destination: remote4)
    let c = FlowKey(source: Endpoint(app4.address, 3), destination: remote4)
    let paOpt = nat.insert(a)
    let pa = try #require(paOpt)
    #expect(nat.insert(b) != nil && nat.insert(c) == nil)
    nat.remove(a)
    #expect(nat.flow(forPool: pa) == nil && nat.pool(for: a) == nil)
    let pcOpt = nat.insert(c)
    let pc = try #require(pcOpt)
    #expect(pc != pa)  // no reuse before the pool wraps around (TIME_WAIT)
  }

  @Test func familiesHaveSeparatePools() throws {
    var nat = makeNat()
    let p6Opt = nat.insert(FlowKey(source: app6, destination: remote6))
    let p6 = try #require(p6Opt)
    #expect(plan.network6.contains(p6.address) && p6.address != plan.local6)
  }

  /// The port moves first; only when every port of an address is taken does the next address begin.
  @Test func roundRobinAdvancesPortThenAddress() throws {
    let small = TunAddressPlan(network4: CIDR(.v4(0xC612_0000), prefix: 29), network6: plan.network6)
    var nat = NatTable(plan: small, listenerPort4: 7001, listenerPort6: 7002, capacity: 400_000)
    func flow(_ port: UInt16) -> FlowKey { FlowKey(source: Endpoint(small.local4, port), destination: remote4) }
    #expect(nat.insert(flow(1)) == Endpoint(.v4(0xC612_0002), 1024))
    #expect(nat.insert(flow(2)) == Endpoint(.v4(0xC612_0002), 1025))
    var last = Endpoint(.v4(0), 0)
    for port in 3...64_513 {
      let endpoint = nat.insert(flow(UInt16(port)))
      last = try #require(endpoint)
    }
    // 64 512 ports per address (1024...65535): the 64 513th flow opens the next address.
    #expect(last == Endpoint(.v4(0xC612_0003), 1024))
  }

  /// A freed endpoint waits until the cursor has handed out the rest of the pool (TIME_WAIT).
  @Test func wrapAroundSkipsEndpointsInUse() throws {
    let tiny = TunAddressPlan(network4: CIDR(.v4(0xC612_0000), prefix: 30), network6: plan.network6)
    var nat = NatTable(plan: tiny, listenerPort4: 7001, listenerPort6: 7002, capacity: 1_000_000)
    func flow(_ port: UInt16) -> FlowKey { FlowKey(source: Endpoint(tiny.local4, port), destination: remote4) }
    // A /30 leaves one pool address: 198.18.0.2.
    var endpoints: [Endpoint] = []
    for port in 0..<64_512 {
      let endpoint = nat.insert(flow(UInt16(port)))
      endpoints.append(try #require(endpoint))
    }
    #expect(nat.count == 64_512 && Set(endpoints).count == 64_512)
    #expect(nat.insert(flow(65_000)) == nil)  // the pool is exhausted, whatever the capacity
    nat.remove(flow(1))
    // The cursor is back at the first port, which is in use: it skips it to the freed second one.
    #expect(nat.insert(flow(65_000)) == Endpoint(.v4(0xC612_0002), 1025))
    #expect(nat.insert(flow(65_001)) == nil)
  }
}
