/// IPv4 or IPv6. One type for both families: one route table, one NAT table, one scheduler.
public enum AddressFamily: Sendable, Hashable, Codable, CaseIterable {
  case v4
  case v6
}

/// An IP address. Values are host-order integers of the network-order bytes:
/// `10.1.2.3` is `.v4(0x0A01_0203)`, `2000::1` is `.v6(0x2000_0000_..._0001)`.
public enum IPAddress: Sendable, Hashable, Codable, Comparable {
  case v4(UInt32)
  case v6(UInt128)

  public var family: AddressFamily {
    switch self {
    case .v4: .v4
    case .v6: .v6
    }
  }

  /// Bit width of the family: 32 or 128.
  public var bitWidth: UInt8 { family == .v4 ? 32 : 128 }

  /// Parses dotted-quad IPv4 (`"8.8.8.8"`) or RFC 4291 / RFC 5952 IPv6 text, including `::` compression
  /// and an embedded IPv4 tail (`"::ffff:1.2.3.4"`). Returns nil for anything else (no zone ids, no prefixes).
  public init?(_ text: String) {
    // Only IPv6 text contains a colon: an embedded IPv4 tail never stands alone.
    if text.contains(":") {
      guard let value = Self.parseV6(text) else { return nil }
      self = .v6(value)
    } else {
      guard let value = Self.parseV4(text) else { return nil }
      self = .v4(value)
    }
  }

  /// Network-order bytes: 4 for IPv4, 16 for IPv6.
  public var bytes: [UInt8] {
    switch self {
    case .v4(let value): Self.bigEndianBytes(of: value)
    case .v6(let value): Self.bigEndianBytes(of: value)
    }
  }

  /// Builds an address from exactly 4 or 16 network-order bytes; nil for any other count.
  public init?(bytes: some Collection<UInt8>) {
    if let value = Self.bigEndianValue(bytes, as: UInt32.self) {
      self = .v4(value)
    } else if let value = Self.bigEndianValue(bytes, as: UInt128.self) {
      self = .v6(value)
    } else {
      return nil
    }
  }
}

extension IPAddress {
  /// Most significant byte first.
  static func bigEndianBytes<T: FixedWidthInteger>(of value: T) -> [UInt8] {
    stride(from: T.bitWidth - 8, through: 0, by: -8).map { UInt8(truncatingIfNeeded: value >> $0) }
  }

  /// The integer encoded by exactly `T.bitWidth / 8` network-order bytes; nil for any other count.
  static func bigEndianValue<T: FixedWidthInteger>(_ bytes: some Collection<UInt8>, as type: T.Type) -> T? {
    guard bytes.count == T.bitWidth / 8 else { return nil }
    return bytes.reduce(into: T.zero) { $0 = $0 << 8 | T($1) }
  }

  /// 1-3 ASCII decimal digits with a value below 256: an IPv4 part or a prefix length. No signs, no other
  /// scripts, so nothing here can overflow or trap.
  static func decimalByte(_ text: some StringProtocol) -> UInt8? {
    guard (1...3).contains(text.count) else { return nil }
    var value: UInt32 = 0
    for scalar in text.unicodeScalars {
      guard let digit = Self.hexNibble(scalar), digit < 10 else { return nil }
      value = value * 10 + UInt32(digit)
    }
    return value <= 255 ? UInt8(value) : nil
  }

  /// Exactly four decimal parts 0-255 (`"01.2.3.4"` is 1.2.3.4); nothing else.
  static func parseV4(_ text: some StringProtocol) -> UInt32? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var value: UInt32 = 0
    for part in parts {
      guard let byte = decimalByte(part) else { return nil }
      value = value << 8 | UInt32(byte)
    }
    return value
  }

  /// RFC 4291: 1-4 hex digits per group, at most one `::` standing for at least one zero group, and an
  /// optional dotted-quad tail worth two groups.
  static func parseV6(_ text: String) -> UInt128? {
    // Splitting keeps the empty parts, so a colon never seen as a group separator is still visible.
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    let head: [Substring]
    let tail: [Substring]
    let compressed: Bool
    if let first = parts.firstIndex(where: \.isEmpty) {
      guard let last = parts.lastIndex(where: \.isEmpty) else { return nil }
      // The empty part inside `::` always exists; the head or the tail part is also empty exactly when
      // `::` touches that end of the text. Any further empty part is a stray or third colon.
      let touchingEnds = (first == parts.startIndex ? 1 : 0) + (last == parts.index(before: parts.endIndex) ? 1 : 0)
      // ...and all of them are one run: ":1:" has two empty parts at the ends with a group between.
      guard last - first == touchingEnds, parts[first...last].allSatisfy(\.isEmpty) else { return nil }
      head = Array(parts[..<first])
      tail = Array(parts[parts.index(after: last)...])
      compressed = true
    } else {
      head = []
      tail = parts
      compressed = false
    }
    guard let headValues = hexGroups(head, allowIPv4Tail: false),
      let tailValues = hexGroups(tail, allowIPv4Tail: true)
    else { return nil }
    let count = headValues.count + tailValues.count
    guard compressed ? count <= 7 : count == 8 else { return nil }
    let zeros = Array(repeating: UInt16(0), count: 8 - count)
    return (headValues + zeros + tailValues).reduce(UInt128(0)) { $0 << 16 | UInt128($1) }
  }

  private static func hexGroups(_ parts: [Substring], allowIPv4Tail: Bool) -> [UInt16]? {
    var values: [UInt16] = []
    for (index, part) in parts.enumerated() {
      if allowIPv4Tail && index == parts.count - 1 && part.contains(".") {
        guard let quad = parseV4(part) else { return nil }
        values += [UInt16(truncatingIfNeeded: quad >> 16), UInt16(truncatingIfNeeded: quad)]
      } else {
        guard let group = hexGroup(part) else { return nil }
        values.append(group)
      }
    }
    return values
  }

  private static func hexGroup(_ part: some StringProtocol) -> UInt16? {
    guard (1...4).contains(part.count) else { return nil }
    var value: UInt16 = 0
    for scalar in part.unicodeScalars {
      guard let digit = hexNibble(scalar) else { return nil }
      value = value << 4 | UInt16(digit)
    }
    return value
  }

  /// 0-15 for an ASCII hex digit; nil for everything else, so no other script and no sign is ever a digit.
  private static func hexNibble(_ scalar: Unicode.Scalar) -> UInt8? {
    switch scalar.value {
    case 0x30...0x39: UInt8(scalar.value - 0x30)
    case 0x41...0x46: UInt8(scalar.value - 0x37)
    case 0x61...0x66: UInt8(scalar.value - 0x57)
    default: nil
    }
  }
}

extension IPAddress: CustomStringConvertible {
  /// Dotted quad for IPv4; RFC 5952 canonical text for IPv6 (lowercase, longest zero run compressed).
  public var description: String {
    switch self {
    case .v4(let value): "\(value >> 24).\(value >> 16 & 0xff).\(value >> 8 & 0xff).\(value & 0xff)"
    case .v6(let value): Self.canonicalV6(value)
    }
  }

  /// RFC 5952 section 4: lowercase without leading zeros; the longest run of two or more zero groups becomes
  /// `::`, the first one on ties; a single zero group stays.
  private static func canonicalV6(_ value: UInt128) -> String {
    let groups = stride(from: 112, through: 0, by: -16).map { UInt16(truncatingIfNeeded: value >> $0) }
    var start = 0
    var length = 0
    var i = 0
    while i < 8 {
      guard groups[i] == 0 else {
        i += 1
        continue
      }
      var end = i
      while end < 8 && groups[end] == 0 { end += 1 }
      if end - i > length {
        length = end - i
        start = i
      }
      i = end
    }
    let text = groups.map { String($0, radix: 16) }
    guard length > 1 else { return text.joined(separator: ":") }
    return text[..<start].joined(separator: ":") + "::" + text[(start + length)...].joined(separator: ":")
  }
}

/// Address and port of one end of a TCP connection or UDP session.
public struct Endpoint: Sendable, Hashable, Codable {
  public var address: IPAddress
  public var port: UInt16

  public init(_ address: IPAddress, _ port: UInt16) {
    self.address = address
    self.port = port
  }
}
