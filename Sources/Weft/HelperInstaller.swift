import Darwin
import Foundation
import WeftShared

enum InstallResult: Sendable, Equatable {
  case success
  /// The user closed the administrator-password dialog (osascript exit 1, error -128).
  case cancelled
  case failed(exitCode: Int32, stderr: String)
  /// The executable is not inside `Weft.app`: there is no helper to install.
  case notRunningFromBundle
}

/// Installs and removes the root helper through the administrator-password dialog.
/// Blocking: call it off the main thread and off the engine queue. The shell command is assembled from
/// quoted paths only; nothing that comes from the user is ever interpolated into it.
struct HelperInstaller: Sendable {
  /// The helper's exit status when it rewrote only the record (`Install.recordUpdatedStatus` in
  /// `weft-helper`, which this module cannot name: an executable is not a library).
  static let recordUpdatedStatus: Int32 = 2

  private let helperPath: String?
  private let appPath: String
  private let uid: uid_t
  /// `sudo weft helper install`: no dialog, the same command runs through `/bin/sh -c`.
  private let isRoot: Bool

  /// The user Weft runs as: the one the helper's socket and record must belong to. Bug 4: under
  /// `sudo weft helper install` both ids are 0, but `SUDO_UID` still names the user behind sudo.
  static func recordedUID(effectiveUID: uid_t, realUID: uid_t, sudoUID: String?) -> uid_t {
    guard effectiveUID == 0, let sudoUID, let recorded = UInt32(sudoUID) else { return realUID }
    return recorded
  }

  init(bundle: Bundle = .main) {
    let url = bundle.bundleURL
    helperPath = url.pathExtension == "app" ? url.appendingPathComponent("Contents/MacOS/weft-helper").path : nil
    appPath = url.path
    uid = Self.recordedUID(
      effectiveUID: geteuid(), realUID: getuid(), sudoUID: ProcessInfo.processInfo.environment["SUDO_UID"])
    isRoot = geteuid() == 0
  }

  func install(developer: Bool) -> InstallResult {
    guard let helperPath else { return .notRunningFromBundle }
    return Self.run(
      Self.installCommand(helper: helperPath, app: appPath, uid: uid, developer: developer), asRoot: isRoot)
  }

  func uninstall() -> InstallResult {
    guard let helperPath else { return .notRunningFromBundle }
    return Self.run(Self.uninstallCommand(helper: helperPath), asRoot: isRoot)
  }

  // String building and result parsing, unit-tested without touching the system.

  /// Single quotes are the shell's security boundary; a quote inside the path ends and reopens them.
  static func quote(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// The helper never runs other programs, so `launchd` registration is the shell's second step, and it
  /// runs only if the install succeeded: a failed copy must not re-register an old plist. Also only
  /// when the helper replaced its binary or plist (exit 0). A record-only update (exit
  /// `recordUpdatedStatus`) leaves the running helper alone; the script then ends with 0, since `osascript`
  /// would report any non-zero status of the script as a failure. One privileged command either way.
  ///
  /// The redirected connections reach the app's listener as incoming ones, and the macOS firewall blocks an
  /// ad-hoc signed app it was never told about (seen on a real Mac): every install, which every new build
  /// needs, also allows the app there. Its failure is not the install's.
  static func installCommand(helper: String, app: String, uid: uid_t, developer: Bool) -> String {
    let trust = developer ? " --trust-any-process" : ""
    let launchctl =
      "/bin/launchctl bootout system/\(HelperProtocol.label) 2>/dev/null; /bin/launchctl bootstrap system \(HelperProtocol.launchDaemonPlistPath)"
    let executable = quote(app + "/Contents/MacOS/Weft")
    let firewall = ["--add", "--unblockapp"].map { "\(firewallTool) \($0) \(executable) >/dev/null 2>&1" }
    return
      "\(quote(helper)) install --uid \(uid) --app \(quote(app))\(trust); rc=$?;"
      + " if [ \"$rc\" -ne 0 ] && [ \"$rc\" -ne \(recordUpdatedStatus) ]; then exit \"$rc\"; fi;"
      + " \(firewall.joined(separator: "; ")); if [ \"$rc\" -eq 0 ]; then \(launchctl); fi"
  }

  static let firewallTool = "/usr/libexec/ApplicationFirewall/socketfilterfw"

  static func uninstallCommand(helper: String) -> String {
    "/bin/launchctl bootout system/\(HelperProtocol.label) 2>/dev/null; \(quote(helper)) uninstall"
  }

  /// The command becomes one AppleScript string literal: backslash and double quote are its only escapes.
  static func appleScript(for shellCommand: String) -> String {
    let escaped = shellCommand.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return "do shell script \"\(escaped)\" with administrator privileges"
  }

  /// `Process` arguments as an array: no shell of our own around `osascript`.
  static func processArguments(for shellCommand: String, asRoot: Bool) -> [String] {
    asRoot ? ["/bin/sh", "-c", shellCommand] : ["/usr/bin/osascript", "-e", appleScript(for: shellCommand)]
  }

  static func result(exitCode: Int32, stderr: String) -> InstallResult {
    switch exitCode {
    case 0: return .success
    case 1 where stderr.contains("-128"): return .cancelled
    default: return .failed(exitCode: exitCode, stderr: stderr)
    }
  }

  /// Runs the command and waits for it. Never called from tests: it would open the password dialog.
  static func run(_ shellCommand: String, asRoot: Bool) -> InstallResult {
    let arguments = processArguments(for: shellCommand, asRoot: asRoot)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    let stderr = Pipe()
    process.standardError = stderr
    process.standardOutput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return .failed(exitCode: -1, stderr: "\(error)")
    }
    // Drained before waiting: a full pipe would deadlock the child.
    let text = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return result(exitCode: process.terminationStatus, stderr: text.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
