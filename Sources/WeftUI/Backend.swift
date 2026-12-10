import WeftCore

/// What the UI needs from the rest of the app. Two implementations: the engine bridge in the
/// `Weft` module and `PreviewBackend` for previews and tests.
@MainActor public protocol Backend: AnyObject {
  func send(_ command: UserCommand)
  /// Whether per-second snapshots are needed (an open window or console).
  func setListening(_ on: Bool)
}
