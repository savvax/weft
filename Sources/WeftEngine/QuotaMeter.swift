import WeftCore

/// Counts each link's bytes against the quota of its profile, once per tick, from the interface
/// counters `Meters` reads too. The bytes go into the profiles, so they survive a restart.
/// The meter reads no clock: `now` is an argument and the start of the current period comes from the app
/// (`Engine.periodStart`); without it quotas are not counted at all. Who is exhausted is the registry's
/// business (`quotaUsed >= quota.bytes`), so a quota changed by a command is honoured at once.
@EngineActor struct QuotaMeter {
  /// Quota progress is saved at most this often. The store coalesces writes, but a busy hotspot would still
  /// rewrite the file every two seconds; this way a crash loses at most a minute of counting.
  static let saveInterval: Duration = .seconds(60)

  /// Counters of the last call, per interface name.
  private var last: [String: ByteCounts] = [:]
  /// Start of the current save window; the first call opens it and every save opens a new one.
  private var windowStart: Instant?

  init() {}

  /// One tick: for every current link with a quota, starts a new period when its start differs from the
  /// stored one, then adds the bytes moved since the last call. Returns whether the profiles are to be
  /// saved at once (a quota became exhausted or a period started); plain progress is saved at most once
  /// per `saveInterval`.
  mutating func count(
    _ counters: [String: ByteCounts], of facts: [LinkFacts], in profiles: inout [LinkProfile],
    periodStart: (@EngineActor (QuotaPeriod) -> Int64)?, at now: Instant
  ) -> Bool {
    defer { last = counters }
    guard let periodStart else { return false }
    if windowStart == nil { windowStart = now }
    var saveNow = false
    var moved = false
    for fact in facts {
      guard let i = fact.profileIndex(in: profiles), let quota = profiles[i].quota
      else { continue }
      let start = periodStart(quota.period)
      if start != profiles[i].quotaPeriodStart {
        profiles[i].quotaUsed = 0
        profiles[i].quotaPeriodStart = start
        saveNow = true
      }
      let bytes = Self.delta(counters[fact.id.name], since: last[fact.id.name])
      let before = profiles[i].quotaUsed
      profiles[i].quotaUsed += bytes.rx + bytes.tx
      moved = moved || bytes.rx + bytes.tx > 0
      if before < quota.bytes && profiles[i].quotaUsed >= quota.bytes { saveNow = true }
    }
    if !saveNow, moved, let started = windowStart, now - started >= Self.saveInterval { saveNow = true }
    if saveNow { windowStart = now }  // every save opens a new window
    return saveNow
  }

  /// Bytes since the last call. A counter that went backwards belongs to a re-created interface: it adds
  /// nothing this tick, like an interface seen for the first time.
  private static func delta(_ counts: ByteCounts?, since previous: ByteCounts?) -> ByteCounts {
    guard let counts, let previous else { return ByteCounts(rx: 0, tx: 0) }
    return ByteCounts(
      rx: counts.rx >= previous.rx ? counts.rx - previous.rx : 0,
      tx: counts.tx >= previous.tx ? counts.tx - previous.tx : 0)
  }
}
