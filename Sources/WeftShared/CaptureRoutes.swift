/// The fixed set of capture routes. The single source of this knowledge:
/// the helper installs it, the oracle strips it, the pass-through rule compares foreign routes with it.
public enum CaptureRoutes {
  /// The nine IPv4 ranges that are never captured.
  public static let excludedV4: [CIDR] = [
    CIDR(.v4(0x0000_0000), prefix: 8),  // 0.0.0.0/8: keeps the kernel's "primary path" lookup physical
    CIDR(.v4(0x0A00_0000), prefix: 8),  // 10.0.0.0/8
    CIDR(.v4(0x6440_0000), prefix: 10),  // 100.64.0.0/10: Tailscale / CGNAT
    CIDR(.v4(0x7F00_0000), prefix: 8),  // 127.0.0.0/8
    CIDR(.v4(0xA9FE_0000), prefix: 16),  // 169.254.0.0/16
    CIDR(.v4(0xAC10_0000), prefix: 12),  // 172.16.0.0/12
    CIDR(.v4(0xC0A8_0000), prefix: 16),  // 192.168.0.0/16
    CIDR(.v4(0xC612_0000), prefix: 15),  // 198.18.0.0/15: also the adapter's own addresses
    CIDR(.v4(0xE000_0000), prefix: 3),  // 224.0.0.0/3: multicast and reserved
  ]

  /// IPv6 global unicast `2000::/3`.
  public static let blocksV6: [CIDR] = [CIDR(.v6(0x2000 << 112), prefix: 3)]

  /// Capture blocks: for IPv4 the minimal prefix set covering exactly the complement of `excludedV4`
  /// (59 blocks, sorted by address); for IPv6 `blocksV6`. Computed, not hard-coded.
  public static func blocks(_ family: AddressFamily) -> [CIDR] {
    family == .v4 ? ComplementOfExclusions.blocks : blocksV6
  }

  /// Installed routes: each block split into its two halves (118 for IPv4, 2 for IPv6), sorted by address.
  public static func routes(_ family: AddressFamily) -> [CIDR] {
    // No capture block is longer than /16, so `halves` is never nil here.
    blocks(family).flatMap { block in block.halves.map { [$0.0, $0.1] } ?? [] }
  }

  /// True when `address` falls inside a capture block of its family.
  public static func covers(_ address: IPAddress) -> Bool {
    blocks(address.family).contains { $0.contains(address) }
  }
}

/// The IPv4 space minus `CaptureRoutes.excludedV4`, built once by splitting `0.0.0.0/0`: a block that
/// overlaps no exclusion is kept whole, one inside an exclusion is dropped, any other is split in two.
/// Splitting only around exclusions makes the set minimal and keeps it in address order.
private enum ComplementOfExclusions {
  static let blocks = complement(of: CIDR(.v4(0), prefix: 0))

  private static func complement(of block: CIDR) -> [CIDR] {
    let touching = CaptureRoutes.excludedV4.filter { $0.contains(block) || block.contains($0) }
    if touching.contains(where: { $0.prefix <= block.prefix }) { return [] }
    guard let (low, high) = block.halves, !touching.isEmpty else { return [block] }
    return complement(of: low) + complement(of: high)
  }
}
