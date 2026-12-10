import Foundation
import Observation
import WeftCore

/// The UI's state: the latest snapshot plus one method per user intent.
@MainActor @Observable public final class AppModel {
  public private(set) var snapshot: StatusSnapshot = .off
  private let backend: any Backend
  /// Typed form state the snapshot does not carry; one draft per form.
  let ruleDraft = RuleDraft()
  let logFilter = LogFilter()
  private(set) var linkDrafts: [String: LinkDraft] = [:]
  /// The newer release the update check found: its version without the `v` and the release
  /// page. Nothing is downloaded or installed.
  public private(set) var availableUpdate: (version: String, page: URL)?
  /// The running or last helper installation or removal; nil until the first one.
  public private(set) var helperAction: HelperAction?
  /// Whether the helper's files are on disk; nil until the backend looked. The snapshot knows the helper's
  /// version only while a session is open, so with Weft off this is all the Helper tab can say.
  public private(set) var helperInstalled: Bool?
  /// The last decision log the engine sent. It comes in the one snapshot that answers "Show log"; the next
  /// second's snapshot has none, so it is kept here until the next answer.
  public private(set) var decisionLog: [DecisionRecord]?

  public init(backend: any Backend) { self.backend = backend }

  /// Called by the composition root with every snapshot from the engine. Gives every new link a draft
  /// for the Links tab, so the tab never creates state while it renders.
  public func apply(_ snapshot: StatusSnapshot) {
    self.snapshot = snapshot
    if let log = snapshot.decisionLog { decisionLog = log }
    for link in snapshot.links where linkDrafts[link.name] == nil {
      linkDrafts[link.name] = LinkDraft(link)
    }
  }

  /// Turning off while managed flows exist asks first; this is the count the dialog shows,
  /// nil when no dialog is up.
  public private(set) var interrupting: Int?

  /// The switch: anything but `.off` turns Weft off, asking first while managed flows exist.
  public func toggle() {
    let flows = snapshot.counters.tcpFlows + snapshot.counters.udpSessions
    guard snapshot.state != .off, flows > 0 else { return backend.send(.setEnabled(snapshot.state == .off)) }
    interrupting = flows
  }

  /// The dialog's answers: turn off after all, or leave everything as it is.
  public func confirmOff() {
    interrupting = nil
    backend.send(.setEnabled(false))
  }

  public func cancelOff() { interrupting = nil }

  public func installHelper() {
    helperAction = .installing
    backend.send(.installHelper)
  }

  public func uninstallHelper() {
    helperAction = .uninstalling
    backend.send(.uninstallHelper)
  }

  /// The backend calls this with the installer's outcome.
  public func helperActionChanged(_ action: HelperAction) { helperAction = action }

  public func helperFilesChanged(installed: Bool) { helperInstalled = installed }

  /// `nil` restores the default role for the link kind.
  public func setRole(linkName: String, _ role: LinkRole?) {
    backend.send(.setRole(linkName: linkName, role))
  }

  /// Per-second snapshots are needed only while the window is open.
  public func windowShown() { backend.setListening(true) }

  public func windowHidden() { backend.setListening(false) }

  /// Empty text means automatic capacity: the command carries nil.
  public func setManualCapacity(linkName: String, _ rate: Rate?) {
    backend.send(.setManualCapacity(linkName: linkName, rate))
  }

  /// Nil removes the quota.
  public func setQuota(linkName: String, _ quota: Quota?) { backend.send(.setQuota(linkName: linkName, quota)) }

  /// The user chose to use a "same router" duplicate anyway.
  public func allowDuplicate(linkName: String, _ allow: Bool) {
    backend.send(.allowDuplicate(linkName: linkName, allow))
  }

  public func addRule(_ rule: Rule) { backend.send(.addRule(rule)) }

  public func removeRule(id: UInt32) { backend.send(.removeRule(id: id)) }

  /// The whole `Settings` value: the engine stores it as one piece.
  public func updateSettings(_ settings: Settings) { backend.send(.updateSettings(settings)) }

  public func calibrate() { backend.send(.calibrate) }

  /// The engine puts the log into the next snapshot; the Diagnostics tab shows it then.
  public func fetchDecisionLog() { backend.send(.fetchDecisionLog) }

  public func completeOnboarding() { backend.send(.completeOnboarding) }

  /// The backend calls this when the update check found a newer release.
  public func updateAvailable(version: String, page: URL) { availableUpdate = (version, page) }
}
