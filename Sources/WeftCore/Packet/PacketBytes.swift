import WeftShared

// Byte access for the packet code. Readers return nil instead of trapping: an index is used
// only after proving it lies inside `limit`, which callers set to the validated packet length. Writers
// require the caller to have made room (`PacketWriter.reserve`) or to hold a packet that was parsed.

/// The byte at `at`, or nil when it lies outside `0..<limit` or `limit` past the buffer.
func u8(_ p: [UInt8], _ at: Int, limit: Int) -> UInt8? {
  guard at >= 0, at < limit, limit <= p.count else { return nil }
  return p[at]
}

func u16(_ p: [UInt8], _ at: Int, limit: Int) -> UInt16? {
  guard let high = u8(p, at, limit: limit), let low = u8(p, at + 1, limit: limit) else { return nil }
  return UInt16(high) << 8 | UInt16(low)
}

func u32(_ p: [UInt8], _ at: Int, limit: Int) -> UInt32? {
  guard let high = u16(p, at, limit: limit), let low = u16(p, at + 2, limit: limit) else { return nil }
  return UInt32(high) << 16 | UInt32(low)
}

/// The address at `at` in the given family, in network byte order.
func address(_ p: [UInt8], _ at: Int, family: AddressFamily, limit: Int) -> IPAddress? {
  switch family {
  case .v4:
    guard let value = u32(p, at, limit: limit) else { return nil }
    return .v4(value)
  case .v6:
    var value: UInt128 = 0
    for i in 0..<8 {
      guard let part = u16(p, at + 2 * i, limit: limit) else { return nil }
      value = value << 16 | UInt128(part)
    }
    return .v6(value)
  }
}

func put8(_ p: inout [UInt8], _ at: Int, _ value: UInt8) { p[at] = value }

func put16(_ p: inout [UInt8], _ at: Int, _ value: UInt16) {
  p[at] = UInt8(truncatingIfNeeded: value >> 8)
  p[at + 1] = UInt8(truncatingIfNeeded: value)
}

func put32(_ p: inout [UInt8], _ at: Int, _ value: UInt32) {
  put16(&p, at, UInt16(truncatingIfNeeded: value >> 16))
  put16(&p, at + 2, UInt16(truncatingIfNeeded: value))
}

/// 16-bit words per address on the wire.
func wordCount(_ family: AddressFamily) -> Int { family == .v4 ? 2 : 8 }

/// The `i`-th 16-bit word of `address` as it appears on the wire (most significant first).
func addressWord(_ address: IPAddress, _ i: Int) -> UInt16 {
  guard (0..<wordCount(address.family)).contains(i) else { return 0 }
  switch address {
  case .v4(let value): return UInt16(truncatingIfNeeded: value >> (16 * (1 - i)))
  case .v6(let value): return UInt16(truncatingIfNeeded: value >> (16 * (7 - i)))
  }
}

func putAddress(_ p: inout [UInt8], _ at: Int, _ address: IPAddress) {
  for i in 0..<wordCount(address.family) { put16(&p, at + 2 * i, addressWord(address, i)) }
}

/// Moves `count` bytes from `from` to `to` (at or after `from`, overlapping allowed): copied backwards so
/// every source byte is read before it is overwritten.
func shiftForward(_ p: inout [UInt8], from: Int, to: Int, count: Int) {
  var i = count - 1
  while i >= 0 {
    p[to + i] = p[from + i]
    i -= 1
  }
}
