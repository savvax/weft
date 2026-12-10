import WeftShared

/// Internet checksum (RFC 1071) over 16-bit big-endian words, plus the incremental update of RFC 1624.
/// Sums are kept unfolded in a UInt32: a packet has at most 65 575 bytes, so the total cannot wrap.
enum Checksum {
  /// The words in `p[from..<to]`; an odd last byte counts as the high byte of a word.
  static func sum(_ p: [UInt8], from: Int, to: Int) -> UInt32 {
    var total: UInt32 = 0
    var i = from
    while let word = u16(p, i, limit: to) {
      total &+= UInt32(word)
      i += 2
    }
    if i < to, let last = u8(p, i, limit: to) { total &+= UInt32(last) << 8 }
    return total
  }

  /// Folds the carry bits into the low 16: ones'-complement addition.
  static func fold(_ total: UInt32) -> UInt16 {
    var rest = total
    while rest >> 16 != 0 { rest = (rest & 0xFFFF) + (rest >> 16) }
    return UInt16(truncatingIfNeeded: rest)
  }

  /// The words of the pseudo-header (RFC 793 section 3.1, RFC 8200 section 8.1) for a transport segment of `length`.
  static func pseudoHeader(source: IPAddress, destination: IPAddress, `protocol`: UInt8, length: Int) -> UInt32 {
    var total = addressSum(source) &+ addressSum(destination) &+ UInt32(`protocol`)
    if source.family == .v6 { total = total &+ UInt32(length >> 16) }
    return total &+ UInt32(truncatingIfNeeded: length)
  }

  static func addressSum(_ address: IPAddress) -> UInt32 {
    (0..<wordCount(address.family)).reduce(0) { $0 &+ UInt32(addressWord(address, $1)) }
  }

  /// Equation 3 of RFC 1624 for one changed word: `total` is the unfolded sum, `old` and `new` the word
  /// before and after. Each term is at most 16 bits, so the fold at the end is exact.
  static func updated(_ total: UInt32, old: UInt16, new: UInt16) -> UInt32 {
    total &+ UInt32(~old) &+ UInt32(new)
  }
}
