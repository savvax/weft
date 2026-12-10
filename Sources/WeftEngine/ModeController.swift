import WeftCore
import WeftShared

/// What one evaluation of the mode controller changed.
struct ModeChange {
  /// Modes in force now.
  var modes: FamilyModes
  /// Capture flags to send to the helper; nil when they equal the ones last requested.
  var capture: (v4: Bool, v6: Bool)?
  /// Families that just stopped capturing: their managed flows are closed.
  var stopped: [AddressFamily]
}

/// Executes `ModeMachine` against the helper. Evaluated on every route or
/// link event and on every tick; only a change of the wanted capture flags reaches the helper.
@EngineActor final class ModeController {
  private let tuning: Tuning
  private var machine: ModeMachine
  /// What the helper was last told, or last said it holds: a wish that differs from it is sent again.
  private var requested: (v4: Bool, v6: Bool) = (false, false)
  /// What the helper's last reply said is installed; false for a flag whose request is still unanswered.
  private var confirmed: (v4: Bool, v6: Bool) = (false, false)
  private(set) var applied: FamilyModes

  init(tuning: Tuning) {
    self.tuning = tuning
    machine = ModeMachine(tuning: tuning)
    applied = machine.current
  }

  /// A new session: the helper starts without routes, and the exit delay counts from scratch.
  func reset() {
    machine = ModeMachine(tuning: tuning)
    applied = machine.current
    requested = (false, false)
    confirmed = (false, false)
  }

  func update(desired: FamilyModes, now: Instant) -> ModeChange {
    let before = applied
    applied = machine.update(desired: desired, now: now)
    let wanted = (v4: applied.v4 == .capturing, v6: applied.v6 == .capturing)
    let capture = wanted == requested ? nil : wanted
    requested = wanted
    if capture != nil { confirmed = (false, false) }
    var stopped: [AddressFamily] = []
    for family in AddressFamily.allCases where before[family] == .capturing && applied[family] != .capturing {
      stopped.append(family)
    }
    return ModeChange(modes: applied, capture: capture, stopped: stopped)
  }

  /// `.captureSet`: these flags are installed now. A mismatch with what Weft wants is
  /// requested again by the next evaluation.
  func confirm(v4: Bool, v6: Bool) {
    requested = (v4, v6)
    confirmed = (v4, v6)
  }

  /// The kernel lost the capture routes of `family` (a VPN client, `route flush`), so as far
  /// as Weft knows nothing of it is installed: the next evaluation asks for them again, at most once per
  /// evaluation, like after a reply that says the same.
  func lost(_ family: AddressFamily) {
    switch family {
    case .v4:
      requested.v4 = false
      confirmed.v4 = false
    case .v6:
      requested.v6 = false
      confirmed.v6 = false
    }
  }

  /// Families whose capture routes are (to be) installed.
  var capturing: [AddressFamily] {
    AddressFamily.allCases.filter { applied[$0] == .capturing }
  }

  /// Families the helper confirmed captured and Weft still wants captured: the only ones whose routes in
  /// the kernel are checked against its word.
  var confirmedCapturing: [AddressFamily] {
    var out: [AddressFamily] = []
    if confirmed.v4, applied.v4 == .capturing { out.append(.v4) }
    if confirmed.v6, applied.v6 == .capturing { out.append(.v6) }
    return out
  }
}
