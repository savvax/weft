import WeftShared

/// A user rule. Rules are checked in order; the first match wins.
public struct Rule: Sendable, Hashable, Codable, Identifiable {
  public var id: UInt32
  public var match: RuleMatch
  public var action: RuleAction
  /// With "strict", a pinned link that is unavailable rejects the flow instead of falling back.
  public var strict: Bool

  public init(id: UInt32, match: RuleMatch, action: RuleAction, strict: Bool = false) {
    self.id = id
    self.match = match
    self.action = action
    self.strict = strict
  }
}

public enum RuleMatch: Sendable, Hashable, Codable {
  /// Destination inside `cidr`, and port equal to `port` when given. Applies from the first packet.
  case address(CIDR, port: UInt16?)
  /// Site name equal to `suffix` or ending with "." + `suffix`, case-insensitive.
  case domain(suffix: String)
}

public enum RuleAction: Sendable, Hashable, Codable {
  /// Normal scheduling.
  case distribute
  /// Only through this link (by interface name).
  case only(linkName: String)
  /// Always the primary link of the family (still passes through Weft).
  case primary
  /// "Downloader" preset: every flow is bulk.
  case downloader
}
