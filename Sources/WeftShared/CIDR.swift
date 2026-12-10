/// An address prefix such as `8.0.0.0/7` or `2000::/3`. Host bits are always zero.
public struct CIDR: Sendable, Hashable, Codable {
  public let address: IPAddress
  public let prefix: UInt8

  /// Clamps `prefix` to the family width and zeroes the host bits of `address`.
  public init(_ address: IPAddress, prefix: UInt8) {
    self.prefix = min(prefix, address.bitWidth)
    switch address {
    case .v4(let value): self.address = .v4(Self.networkBits(value, prefix: self.prefix))
    case .v6(let value): self.address = .v6(Self.networkBits(value, prefix: self.prefix))
    }
  }

  /// Parses `"1.0.0.0/8"` or `"2000::/3"`. Nil when the text is malformed, the prefix is too long,
  /// or host bits are set (`"1.0.0.1/8"` is rejected, not silently masked).
  public init?(_ text: String) {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, let address = IPAddress(String(parts[0])),
      let prefix = IPAddress.decimalByte(parts[1]), prefix <= address.bitWidth
    else { return nil }
    let masked = CIDR(address, prefix: prefix)
    guard masked.address == address else { return nil }
    self = masked
  }

  public var family: AddressFamily { address.family }

  /// True when `other` lies inside this prefix.
  public func contains(_ other: IPAddress) -> Bool {
    switch (address, other) {
    case (.v4(let network), .v4(let value)): Self.networkBits(value, prefix: prefix) == network
    case (.v6(let network), .v6(let value)): Self.networkBits(value, prefix: prefix) == network
    default: false
    }
  }

  /// True when every address of `other` lies inside this prefix (`other` is equal or more specific).
  public func contains(_ other: CIDR) -> Bool {
    other.family == family && other.prefix >= prefix && contains(other.address)
  }

  /// The two prefixes one bit longer that together equal this one; nil for a host prefix (/32, /128).
  /// `8.0.0.0/7` -> (`8.0.0.0/8`, `9.0.0.0/8`).
  public var halves: (CIDR, CIDR)? {
    guard prefix < address.bitWidth else { return nil }
    switch address {
    case .v4(let value):
      let (low, high) = Self.split(value, prefix: prefix)
      return (CIDR(.v4(low), prefix: prefix + 1), CIDR(.v4(high), prefix: prefix + 1))
    case .v6(let value):
      let (low, high) = Self.split(value, prefix: prefix)
      return (CIDR(.v6(low), prefix: prefix + 1), CIDR(.v6(high), prefix: prefix + 1))
    }
  }

  /// Keeps the first `prefix` bits. A zero prefix keeps nothing: the shift would be by the full width.
  private static func networkBits<T: FixedWidthInteger>(_ value: T, prefix: UInt8) -> T {
    prefix == 0 ? 0 : value & (~T(0) << (T.bitWidth - Int(prefix)))
  }

  /// The two halves of `value/prefix`: the high one has bit `prefix` (counted from the top) set.
  private static func split<T: FixedWidthInteger>(_ value: T, prefix: UInt8) -> (T, T) {
    let bit = T(1) << (T.bitWidth - 1 - Int(prefix))
    return (value, value | bit)
  }
}

extension CIDR: CustomStringConvertible {
  public var description: String { "\(address)/\(prefix)" }
}
