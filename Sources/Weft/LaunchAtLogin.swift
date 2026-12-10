import Dispatch
import Foundation
import ServiceManagement

/// Start at login without administrator rights: `SMAppService` for the app itself; ad-hoc
/// signed builds may be refused, then a user LaunchAgent does the same job. Nil `executable` (not
/// running from `Weft.app`, as in tests) makes every call a no-op.
struct LaunchAtLogin: Sendable {
  /// What is in place right now; `weft doctor` prints it later.
  enum Mechanism: String, Sendable {
    case appService
    case launchAgent
    case off
  }

  static let label = "org.weft.app"
  static let agentURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(label).plist")

  /// `Contents/MacOS/Weft` of the running bundle.
  let executable: String?
  /// Serial, so two quick flips of the setting reach launchd in order.
  private let queue = DispatchQueue(label: "org.weft.login-item", qos: .utility)

  init(bundle: Bundle = .main) {
    executable = bundle.bundleURL.pathExtension == "app" ? bundle.executableURL?.path : nil
  }

  /// Brings the system in line with the setting. Returns at once: the launchd round trip blocks, so it
  /// runs on the queue, never on the caller's thread.
  func apply(enabled: Bool) {
    queue.async { self.setEnabled(enabled) }
  }

  var active: Mechanism {
    guard executable != nil else { return .off }
    if registered { return .appService }
    return FileManager.default.fileExists(atPath: Self.agentURL.path) ? .launchAgent : .off
  }

  /// `SMAppService` knows the app: enabled, or waiting for the user's approval in System Settings.
  private var registered: Bool {
    [SMAppService.Status.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
  }

  private func setEnabled(_ enabled: Bool) {
    guard let executable else { return }
    guard enabled else {
      try? SMAppService.mainApp.unregister()  // not registered is fine too
      try? FileManager.default.removeItem(at: Self.agentURL)
      return
    }
    // A second registration could be refused; the agent is then the fallback and would start the app twice.
    if !registered {
      do {
        try SMAppService.mainApp.register()
      } catch {
        writeAgent(executable: executable)
        return
      }
    }
    try? FileManager.default.removeItem(at: Self.agentURL)
  }

  /// Written atomically, then the mode is forced: `.atomic` alone follows the umask or an old file's mode.
  private func writeAgent(executable: String) {
    do {
      let data = try Self.launchAgentPlist(executable: executable)
      try FileManager.default.createDirectory(
        at: Self.agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: Self.agentURL, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: Self.agentURL.path)
    } catch {
      // Then nothing starts the app at login; `active` says `.off` to `weft doctor`.
    }
  }

  /// The agent that starts the app at login.
  static func launchAgentPlist(executable: String) throws -> Data {
    let agent: [String: Any] = ["Label": label, "ProgramArguments": [executable], "RunAtLoad": true]
    return try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
  }
}
