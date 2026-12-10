/// Everything the UI and the console show, as one value. Sent once per second while someone
/// listens, and on every state change.
public struct StatusSnapshot: Sendable, Hashable, Codable {
  public var state: AppState
  public var links: [LinkStatus]
  /// Sum of link rates, all traffic.
  public var total: Rate
  /// Total download rate in bits per second, one value per second, oldest first, at most `Tuning.chartSeconds`.
  public var history: [Double]
  /// Fraction of all link traffic that went through Weft over the last second; nil when not capturing.
  public var throughWeft: Double?
  public var helperVersion: HelperVersion?
  public var counters: EngineCounters
  /// Most important first.
  public var gainBlockers: [GainBlocker]
  public var settings: Settings
  public var rules: [Rule]
  public var onboardingDone: Bool
  /// Present only in the snapshot that follows `UserCommand.fetchDecisionLog`.
  public var decisionLog: [DecisionRecord]?
  /// The last calibration, if any ran since start.
  public var calibration: CalibrationReport?

  public init(
    state: AppState, links: [LinkStatus] = [], total: Rate = .zero, history: [Double] = [],
    throughWeft: Double? = nil, helperVersion: HelperVersion? = nil, counters: EngineCounters = EngineCounters(),
    gainBlockers: [GainBlocker] = [], settings: Settings = Settings(), rules: [Rule] = [],
    onboardingDone: Bool = false, decisionLog: [DecisionRecord]? = nil, calibration: CalibrationReport? = nil
  ) {
    self.state = state
    self.links = links
    self.total = total
    self.history = history
    self.throughWeft = throughWeft
    self.helperVersion = helperVersion
    self.counters = counters
    self.gainBlockers = gainBlockers
    self.settings = settings
    self.rules = rules
    self.onboardingDone = onboardingDone
    self.decisionLog = decisionLog
    self.calibration = calibration
  }

  public static let off = StatusSnapshot(state: .off)
}

public struct HelperVersion: Sendable, Hashable, Codable {
  public var major: UInt8
  public var minor: UInt8

  public init(major: UInt8, minor: UInt8) {
    self.major = major
    self.minor = minor
  }
}

/// One row of the menu window.
public struct LinkStatus: Sendable, Hashable, Codable {
  public var name: String
  public var hardwarePort: String
  public var kind: LinkKind
  public var role: LinkRole
  public var health: LinkHealth
  public var rate: Rate
  /// Share of total traffic over the last second, 0...1.
  public var share: Double
  public var reason: LinkReason
  /// What the user set for this link's profile (nil = default / automatic), so settings show stored values.
  public var userRole: LinkRole?
  public var manualCapacity: Rate?
  public var quota: Quota?
  public var allowDuplicate: Bool

  public init(
    name: String, hardwarePort: String, kind: LinkKind, role: LinkRole, health: LinkHealth, rate: Rate,
    share: Double, reason: LinkReason, userRole: LinkRole? = nil, manualCapacity: Rate? = nil, quota: Quota? = nil,
    allowDuplicate: Bool = false
  ) {
    self.name = name
    self.hardwarePort = hardwarePort
    self.kind = kind
    self.role = role
    self.health = health
    self.rate = rate
    self.share = share
    self.reason = reason
    self.userRole = userRole
    self.manualCapacity = manualCapacity
    self.quota = quota
    self.allowDuplicate = allowDuplicate
  }
}

/// One-line explanation per link.
public enum LinkReason: Sendable, Hashable, Codable {
  /// "working, 38 Mbit/s, 11% of traffic" - numbers come from `LinkStatus`.
  case working
  /// "idle: the fast link is not saturated".
  case idleFastNotSaturated
  /// "same router as <hardware port>".
  case sameRouter(as: String)
  /// "paused: the VPN directs all traffic".
  case pausedVPN
  case reserve
  case quotaExhausted
  case off
  case checking
  case noInternet
  case captivePortal
  case noRoute
  /// Weft is waiting (one link) or off: the link carries traffic as usual.
  case notAggregating
}

/// "Why no gain?".
public enum GainBlocker: Sendable, Hashable, Codable {
  case sameRouter
  case vpn
  case singleConnection
  case affinityHoldsAll
  case missingIPv6
  /// Second link has less than 10% of the first link's capacity.
  case secondLinkTooSlow
}

/// Counters visible in diagnostics.
public struct EngineCounters: Sendable, Hashable, Codable {
  public var malformedPackets: UInt64 = 0
  /// Protocols other than TCP, UDP, ICMP echo.
  public var unsupportedProtocol: UInt64 = 0
  /// Flows rejected because of the 16 000 / 8 000 limits.
  public var flowLimitHits: UInt64 = 0
  /// Packets dropped by the loop guard.
  public var loopDrops: UInt64 = 0
  public var tcpFlows = 0
  public var udpSessions = 0

  public init() {}
}

/// One entry of the in-memory decision log. Holds no payload.
public struct DecisionRecord: Sendable, Hashable, Codable {
  public var at: Instant
  public var flow: FlowRequest
  public var site: String?
  public var decision: Decision

  public init(at: Instant, flow: FlowRequest, site: String?, decision: Decision) {
    self.at = at
    self.flow = flow
    self.site = site
    self.decision = decision
  }
}
