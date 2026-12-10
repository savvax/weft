import Foundation

/// The helper installation or removal the user asked for: running, or how it ended.
public enum HelperAction: Equatable, Sendable {
  case installing
  case uninstalling
  case succeeded
  case cancelled
  /// One short line: the exit code and the last line the command printed.
  case failed(String)

  /// The installer is busy: the Helper buttons wait for it.
  var isRunning: Bool {
    switch self {
    case .installing, .uninstalling: true
    case .succeeded, .cancelled, .failed: false
    }
  }

  /// A failed command as one line of at most 200 characters; stderr is English whatever the language.
  public static func failure(exitCode: Int32, stderr: String) -> HelperAction {
    let head = String(
      localized: "helper.action.failed", defaultValue: "Failed, exit code \(Int(exitCode))", bundle: .module)
    guard let last = Self.lastLine(stderr) else { return .failed(head) }
    return .failed(String("\(head): \(last)".prefix(Self.failureTextLimit)))
  }

  /// The executable is not inside `Weft.app`: there is no helper to install or remove.
  public static let notRunningFromBundle = HelperAction.failed(localized("helper.action.notFromBundle"))

  private static let failureTextLimit = 200

  /// The last line that says anything; nil for blank stderr.
  private static func lastLine(_ stderr: String) -> String? {
    stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
  }
}
