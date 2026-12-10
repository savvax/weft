import Foundation
import Testing
import WeftShared

@testable import Weft

/// For `launchctlRunsOnlyWhenTheHelperWasReplaced`: the helper's exit status, the firewall and
/// launchctl calls the shell must make after it, and what the installer reports.
private let launchctlCases: [(Int32, [String], InstallResult)] = [
  (0, ["--add", "--unblockapp", "bootout", "bootstrap"], .success),
  (2, ["--add", "--unblockapp"], .success),
  (1, [], .failed(exitCode: 1, stderr: "")),
]

/// Only the string building and the result parsing: a real run opens the password dialog. The shell
/// command itself runs against fake programs, never the real helper or launchctl.
struct HelperInstallerTests {
  private let helper = "/Applications/Weft.app/Contents/MacOS/weft-helper"
  private let launchctl = "/bin/launchctl bootout system/\(HelperProtocol.label) 2>/dev/null"
  private let firewall = "/usr/libexec/ApplicationFirewall/socketfilterfw"

  @Test func installCommandIsOneLine() {
    let command = HelperInstaller.installCommand(
      helper: helper, app: "/Users/x/My Apps/Weft.app", uid: 501, developer: false)
    #expect(
      command
        == "'/Applications/Weft.app/Contents/MacOS/weft-helper' install --uid 501 --app '/Users/x/My Apps/Weft.app'"
        + "; rc=$?; if [ \"$rc\" -ne 0 ] && [ \"$rc\" -ne 2 ]; then exit \"$rc\"; fi;"
        + " \(firewall) --add '/Users/x/My Apps/Weft.app/Contents/MacOS/Weft' >/dev/null 2>&1;"
        + " \(firewall) --unblockapp '/Users/x/My Apps/Weft.app/Contents/MacOS/Weft' >/dev/null 2>&1;"
        + " if [ \"$rc\" -eq 0 ]; then \(launchctl); /bin/launchctl bootstrap system \(HelperProtocol.launchDaemonPlistPath); fi"
    )
  }

  @Test func developerFlagAddsTrustAnyProcess() {
    let command = HelperInstaller.installCommand(helper: helper, app: "/A/Weft.app", uid: 501, developer: true)
    #expect(command.hasPrefix("'\(helper)' install --uid 501 --app '/A/Weft.app' --trust-any-process; rc=$?; "))
  }

  /// Bug 4: under `sudo` both ids are 0; the record and the socket must belong to the user behind sudo.
  @Test func sudoRecordsTheUserBehindIt() {
    #expect(HelperInstaller.recordedUID(effectiveUID: 501, realUID: 501, sudoUID: "501") == 501)
    #expect(HelperInstaller.recordedUID(effectiveUID: 501, realUID: 501, sudoUID: "0") == 501)
    #expect(HelperInstaller.recordedUID(effectiveUID: 0, realUID: 0, sudoUID: "501") == 501)
    // Root without `SUDO_UID` (`su -`), or with a malformed one: root's id, which the helper refuses.
    #expect(HelperInstaller.recordedUID(effectiveUID: 0, realUID: 0, sudoUID: nil) == 0)
    #expect(HelperInstaller.recordedUID(effectiveUID: 0, realUID: 0, sudoUID: "root") == 0)
    #expect(HelperInstaller.recordedUID(effectiveUID: 0, realUID: 0, sudoUID: "501x") == 0)
  }

  @Test func uninstallCommand() {
    #expect(
      HelperInstaller.uninstallCommand(helper: "/A B/weft-helper")
        == "\(launchctl); '/A B/weft-helper' uninstall")
  }

  /// The shell re-registers the helper with launchd only when the helper said it replaced the
  /// binary or plist (exit 0); a record-only update (exit 2) is a success that leaves the running helper
  /// alone; any other status is the failure it was. Run through the real `/bin/sh` with a fake helper
  /// and a fake launchctl that notes its calls.
  @Test(arguments: launchctlCases)
  func launchctlRunsOnlyWhenTheHelperWasReplaced(status: Int32, calls: [String], result: InstallResult) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("weft-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = directory.appendingPathComponent("launchctl.log")
    let launchctl = directory.appendingPathComponent("launchctl")
    let helper = directory.appendingPathComponent("weft-helper")
    let scripts = [
      (launchctl, "#!/bin/sh\necho \"$1\" >> '\(log.path)'\n"),
      (helper, "#!/bin/sh\nexit \(status)\n"),
    ]
    for (url, text) in scripts {
      try text.write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    let command = HelperInstaller.installCommand(helper: helper.path, app: "/A/Weft.app", uid: 501, developer: false)
      .replacingOccurrences(of: "/bin/launchctl", with: HelperInstaller.quote(launchctl.path))
      .replacingOccurrences(of: HelperInstaller.firewallTool, with: HelperInstaller.quote(launchctl.path))
    #expect(HelperInstaller.run(command, asRoot: true) == result)
    let noted = (try? String(contentsOfFile: log.path, encoding: .utf8)) ?? ""
    #expect(noted.split(separator: "\n").map(String.init) == calls)
  }

  @Test func pathsWithSpacesQuotesAndBackslashesSurviveBothLayers() {
    let app = "/Users/o'brien/My \"Apps\"\\Weft.app"
    // Shell layer: single quotes around the path, a quote inside closes, escapes and reopens them.
    #expect(HelperInstaller.quote(app) == "'/Users/o'\\''brien/My \"Apps\"\\Weft.app'")
    let command = HelperInstaller.installCommand(helper: helper, app: app, uid: 501, developer: false)
    #expect(command.contains("--app '/Users/o'\\''brien/My \"Apps\"\\Weft.app'; rc=$?; "))
    // AppleScript layer: every backslash is doubled, every double quote escaped; single quotes are plain.
    let script = HelperInstaller.appleScript(for: command)
    #expect(script.hasPrefix("do shell script \"") && script.hasSuffix("\" with administrator privileges"))
    #expect(script.contains("o'\\\\''brien/My \\\"Apps\\\"\\\\Weft.app'"))
    #expect(script.contains("if [ \\\"$rc\\\" -eq 0 ]"))
    #expect(!script.contains("\n"))
  }

  @Test func processArgumentsNeverGoThroughOurOwnShell() {
    #expect(
      HelperInstaller.processArguments(for: "echo \"hi\"", asRoot: false)
        == ["/usr/bin/osascript", "-e", "do shell script \"echo \\\"hi\\\"\" with administrator privileges"])
    #expect(HelperInstaller.processArguments(for: "echo \"hi\"", asRoot: true) == ["/bin/sh", "-c", "echo \"hi\""])
  }

  @Test func resultParsing() {
    #expect(HelperInstaller.result(exitCode: 0, stderr: "") == .success)
    #expect(HelperInstaller.result(exitCode: 1, stderr: "execution error: User canceled. (-128) (-128)") == .cancelled)
    let denied = "execution error: Operation not permitted (-1400)"
    #expect(HelperInstaller.result(exitCode: 1, stderr: denied) == .failed(exitCode: 1, stderr: denied))
    #expect(
      HelperInstaller.result(exitCode: 127, stderr: "sh: launchctl: command not found")
        == .failed(exitCode: 127, stderr: "sh: launchctl: command not found"))
    #expect(HelperInstaller.result(exitCode: -1, stderr: "x") == .failed(exitCode: -1, stderr: "x"))
  }
}
