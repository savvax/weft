import Testing
import WeftShared

@testable import WeftCore

/// The decision log.
@Suite struct DecisionLogTests {
  private let en0 = InterfaceID("en0", index: 1)

  private func record(_ n: Int, to address: String = "8.8.8.8", site: String? = nil, reason: Reason = .affinity)
    -> DecisionRecord
  {
    let flow = FlowRequest(
      id: FlowID(n), transport: .tcp, source: Endpoint(v4("10.0.0.1"), 1000), destination: Endpoint(v4(address), 443))
    return DecisionRecord(
      at: Instant(.seconds(n)), flow: flow, site: site,
      decision: .managed(link: en0, retry: nil, reason: reason))
  }

  @Test func keepsTheNewestRecordsOldestFirst() {
    var log = DecisionLog(capacity: 3)
    #expect(log.records.isEmpty)
    log.append(record(1))
    log.append(record(2))
    #expect(log.records.map(\.flow.id) == [1, 2])
    log.append(record(3))
    log.append(record(4))
    log.append(record(5))
    #expect(log.records.map(\.flow.id) == [3, 4, 5])
    log.append(record(6))
    #expect(log.records.map(\.flow.id) == [4, 5, 6])
    for n in 7...12 { log.append(record(n)) }  // two more turns of the ring
    #expect(log.records.map(\.flow.id) == [10, 11, 12])
  }

  @Test func zeroCapacityKeepsNothing() {
    var log = DecisionLog(capacity: 0)
    log.append(record(1))
    #expect(log.records.isEmpty)
  }

  @Test func filtersByAddress() {
    var log = DecisionLog(capacity: 10)
    log.append(record(1))
    log.append(record(2, to: "1.1.1.1"))
    log.append(record(3))
    #expect(log.filtered(address: v4("8.8.8.8"), site: nil, reason: nil).map(\.flow.id) == [1, 3])
    #expect(log.filtered(address: v4("9.9.9.9"), site: nil, reason: nil).isEmpty)
    #expect(log.filtered(address: nil, site: nil, reason: nil).map(\.flow.id) == [1, 2, 3])
  }

  @Test func filtersBySiteSuffixCaseInsensitively() {
    var log = DecisionLog(capacity: 10)
    log.append(record(1, site: "api.example.com"))
    log.append(record(2, site: "EXAMPLE.com"))
    log.append(record(3, site: "notexample.com"))
    log.append(record(4))
    #expect(log.filtered(address: nil, site: "example.com", reason: nil).map(\.flow.id) == [1, 2])
    #expect(log.filtered(address: nil, site: "API.EXAMPLE.COM", reason: nil).map(\.flow.id) == [1])
    #expect(log.filtered(address: nil, site: "com", reason: nil).map(\.flow.id) == [1, 2, 3])
    // Without a site filter records without a site match too.
    #expect(log.filtered(address: nil, site: nil, reason: nil).count == 4)
  }

  @Test func filtersByReason() {
    var log = DecisionLog(capacity: 10)
    log.append(record(1, reason: .affinity))
    log.append(record(2, reason: .explore))
    log.append(record(3, reason: .affinity))
    #expect(log.filtered(address: nil, site: nil, reason: .affinity).map(\.flow.id) == [1, 3])
    #expect(log.filtered(address: nil, site: nil, reason: .fillInOrder).isEmpty)
  }

  @Test func filtersCombine() {
    var log = DecisionLog(capacity: 10)
    log.append(record(1, site: "a.example.com", reason: .affinity))
    log.append(record(2, site: "a.example.com", reason: .explore))
    log.append(record(3, to: "1.1.1.1", site: "a.example.com", reason: .affinity))
    log.append(record(4, site: "b.other.net", reason: .affinity))
    log.append(record(5, reason: .affinity))
    #expect(log.filtered(address: v4("8.8.8.8"), site: "example.com", reason: .affinity).map(\.flow.id) == [1])
    #expect(log.filtered(address: nil, site: "example.com", reason: .explore).map(\.flow.id) == [2])
  }

  @Test func filteredFollowsTheWrappedOrder() {
    var log = DecisionLog(capacity: 3)
    log.append(record(1, reason: .affinity))
    log.append(record(2, reason: .explore))
    log.append(record(3, reason: .affinity))
    log.append(record(4, reason: .affinity))
    #expect(log.records.map(\.flow.id) == [2, 3, 4])
    #expect(log.filtered(address: nil, site: nil, reason: .affinity).map(\.flow.id) == [3, 4])
  }
}
