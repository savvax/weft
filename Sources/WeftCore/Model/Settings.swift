/// User settings. Each network access of Weft can be switched off.
public struct Settings: Sendable, Hashable, Codable {
  /// Read the site name from the first segment.
  public var readSiteNames = true
  /// Re-dial through the site's link before any byte left.
  public var silentTransfer = true
  /// UDP swarm mode.
  public var swarm = true
  /// Active link probe to captive.apple.com.
  public var activeProbe = true
  /// Check GitHub Releases for a new version. Off by default.
  public var updateCheck = false
  /// Start at login.
  public var launchAtLogin = true

  public init() {}
}

public enum QuotaPeriod: Sendable, Hashable, Codable {
  case day
  case month
}

/// Data quota of a link. When used up, the link is reserve until the period ends.
public struct Quota: Sendable, Hashable, Codable {
  public var bytes: UInt64
  public var period: QuotaPeriod

  public init(bytes: UInt64, period: QuotaPeriod) {
    self.bytes = bytes
    self.period = period
  }
}

/// What the user set for one link profile, plus the capacity cache for its network.
public struct LinkProfile: Sendable, Hashable, Codable {
  public var key: LinkProfileKey
  /// Nil means the default for the link kind.
  public var role: LinkRole?
  public var manualCapacity: Rate?
  public var quota: Quota?
  /// The user explicitly enabled a "same router" duplicate.
  public var allowDuplicate = false
  /// Last capacity estimate for this network.
  public var cachedCapacity: Rate?
  /// Bytes used in the current quota period and when it started (seconds since 1970, wall clock).
  public var quotaUsed: UInt64 = 0
  public var quotaPeriodStart: Int64 = 0

  public init(key: LinkProfileKey) { self.key = key }

  /// Gives the profiles that `facts` found under a key the facts refine their current key: one
  /// saved while the gateway's MAC was unknown (`gw|-`) takes the MAC, one of the old format (`-|-`) takes
  /// the network the facts identify. A key with a MAC stays when the link lost its ARP entry. Nothing is
  /// duplicated; the file catches up at the next save. Returns whether anything changed.
  @discardableResult
  public static func rekey(_ profiles: inout [LinkProfile], for facts: [LinkFacts]) -> Bool {
    var changed = false
    for fact in facts where !profiles.contains(where: { $0.key == fact.profileKey }) {
      guard let i = fact.profileIndex(in: profiles),
        fact.gatewayMAC != nil || profiles[i].key.signature == "-|-"
      else { continue }
      profiles[i].key = fact.profileKey
      changed = true
    }
    return changed
  }
}

/// The single JSON file in ~/Library/Application Support/Weft.
public struct PersistentState: Sendable, Hashable, Codable {
  public static let currentSchema = 1

  public var schema = PersistentState.currentSchema
  public var settings = Settings()
  public var rules: [Rule] = []
  public var profiles: [LinkProfile] = []
  public var onboardingDone = false

  public init() {}
}
