import WeftShared

/// What the helper decides about one client and about its own lifetime, with no system
/// calls: inputs are requests, the once-per-second tick and the disconnect; outputs are actions the caller
/// performs in order. `now` is milliseconds of a monotonic clock.
struct Session {
  enum Action: Equatable {
    /// Send the response; `descriptor` rides along as `SCM_RIGHTS`.
    case respond(HelperResponse, descriptor: Int32?)
    /// Create the adapter; the caller answers with `opened`.
    case openTun
    /// Bring the capture routes to this state; the caller answers with `routesSet` when a reply is due.
    case setRoutes(v4: Bool, v6: Bool)
    /// The session is over: forget the adapter (state file) and close the connection.
    case end
    /// Nobody connected for `idleExit`: quit; launchd restarts the helper on demand.
    case exit
  }

  /// No request for this long while routes are installed -> routes off, session kept;
  /// the loop calls `tick` every `tickInterval`.
  static let watchdogTimeout: UInt64 = 3_000, tickInterval: UInt64 = 1_000
  /// Without a client for this long the helper exits.
  static let idleExit: UInt64 = 10_000

  private(set) var isActive = false
  private var tun: TunInfo?
  private var hasV6 = false, capturedV4 = false, capturedV6 = false
  /// A `capture` request waits for the result of its `.setRoutes`; `lastRequest` feeds the watchdog.
  private var lastRequest: UInt64 = 0, replyToRoutes = false
  private var idleSince: UInt64

  init(now: UInt64) { idleSince = now }

  /// A client that passed the check; nothing of earlier sessions survives.
  mutating func begin(now: UInt64) {
    self = Session(now: now)
    lastRequest = now
    isActive = true
  }

  /// `nil` when the bytes are not one well-formed request.
  mutating func request(_ request: HelperRequest?, now: UInt64) -> [Action] {
    guard isActive else { return [] }
    lastRequest = now
    guard let request else { return over(now: now, HelperResponse(status: .badRequest)) }
    guard request.major == HelperProtocol.major else { return over(now: now, HelperResponse(status: .versionMismatch)) }
    switch request.command {
    case .open:
      return tun == nil ? [.openTun] : over(now: now, HelperResponse(status: .badRequest))
    case .capture(let v4, let v6):
      // IPv6 routes only when the adapter got an IPv6 address.
      guard tun != nil else { return over(now: now, HelperResponse(status: .badRequest)) }
      replyToRoutes = true
      return [.setRoutes(v4: v4, v6: v6 && hasV6)]
    case .beat:
      return [.respond(HelperResponse(status: .ok, capturedV4: capturedV4, capturedV6: capturedV6), descriptor: nil)]
    case .close:
      return over(now: now, HelperResponse(status: .ok))
    }
  }

  /// The watchdog while a session runs, the idle exit while none does; call once per second.
  mutating func tick(now: UInt64) -> [Action] {
    guard isActive else { return now - idleSince >= Self.idleExit ? [.exit] : [] }
    guard capturedV4 || capturedV6, now - lastRequest >= Self.watchdogTimeout else { return [] }
    capturedV4 = false
    capturedV6 = false
    return [.setRoutes(v4: false, v6: false)]
  }

  /// EOF or an error on the connection.
  mutating func disconnect(now: UInt64) -> [Action] { isActive ? over(now: now, nil) : [] }

  /// The result of `.openTun`: nil when the adapter could not be created (the session stays for a retry).
  mutating func opened(_ descriptor: Int32, _ info: TunInfo?, hasV6: Bool) -> [Action] {
    guard isActive, tun == nil else { return [] }
    guard let info else { return [.respond(HelperResponse(status: .failed), descriptor: nil)] }
    tun = info
    self.hasV6 = hasV6
    return [.respond(HelperResponse(status: .ok, tun: info), descriptor: descriptor)]
  }

  /// What `.setRoutes` achieved: the flags are what the kernel holds, so a failed removal is retried;
  /// the answer goes to the waiting `capture` request, if any.
  mutating func routesSet(v4: Bool, v6: Bool) -> [Action] {
    capturedV4 = v4
    capturedV6 = v6
    guard replyToRoutes else { return [] }
    replyToRoutes = false
    return [.respond(HelperResponse(status: .ok, capturedV4: v4, capturedV6: v6), descriptor: nil)]
  }

  /// A stop signal: routes off, the session ends without an answer, and the helper
  /// leaves with status 0, which launchd does not count as a crash. Nothing follows, so nothing is reset.
  mutating func stop() -> [Action] { over(now: 0, nil) + [.exit] }
  /// Routes off when some are installed (they must never outlive the client's wish), then
  /// `response` if there is one, then the end of the session.
  private mutating func over(now: UInt64, _ response: HelperResponse?) -> [Action] {
    var actions: [Action] = capturedV4 || capturedV6 ? [.setRoutes(v4: false, v6: false)] : []
    self = Session(now: now)  // nothing captured, no adapter, idle from now on
    if let response { actions.append(.respond(response, descriptor: nil)) }
    actions.append(.end)
    return actions
  }
}
