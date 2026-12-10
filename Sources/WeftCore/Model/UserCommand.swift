/// Everything a user can ask for. The menu window and the `weft` console send the same values.
public enum UserCommand: Sendable, Hashable, Codable {
  case setEnabled(Bool)
  /// Nil restores the default role for the link kind.
  case setRole(linkName: String, LinkRole?)
  case setManualCapacity(linkName: String, Rate?)
  case setQuota(linkName: String, Quota?)
  case allowDuplicate(linkName: String, Bool)
  case addRule(Rule)
  case removeRule(id: UInt32)
  case updateSettings(Settings)
  /// Run `networkQuality` per link and together. Handled by the app module.
  case calibrate
  /// Put the decision log into the next snapshot.
  case fetchDecisionLog
  /// Need the administrator password; handled by the app module, never by the engine.
  case installHelper
  case uninstallHelper
  case completeOnboarding
}
