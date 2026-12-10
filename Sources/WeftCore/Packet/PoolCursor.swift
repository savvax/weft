/// Where the round-robin allocator of `NatTable` stands in one family's pool: the port moves
/// first, then the address. The cursor never steps back, so an endpoint freed by `remove` is left alone
/// until the whole pool has been handed out once more (TIME_WAIT).
struct PoolCursor: Sendable {
  /// Pool ports run from 1024 (above the privileged range) to 65535.
  static let firstPort: UInt16 = 1024
  static let portCount = Int(UInt16.max) - Int(firstPort) + 1

  /// Index into the pool addresses of the family.
  var address = 0
  var port = firstPort

  mutating func advance(addressCount: Int) {
    if port == .max {
      port = Self.firstPort
      address = (address + 1) % max(addressCount, 1)
    } else {
      port += 1
    }
  }
}
