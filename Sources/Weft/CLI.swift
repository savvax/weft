import Foundation
import WeftCore
import WeftUI

enum CLICommand: Equatable {
  case status
  case on
  case off
  case doctor
  case helperInstall(developer: Bool)
  case helperUninstall
  case help
  case headless
}

/// The `weft` console: the same commands and snapshots as the window, over the control
/// socket. Reports are pure functions of the snapshot; `run` adds the socket and the exit status.
enum CLI {
  static let usage =
    "usage: weft status | on | off | doctor | helper install [--developer] | helper uninstall"
    + " | help"

  /// macOS adds `-psn_...` (Finder) and `-NS... YES` pairs (Xcode) when launching an app; never a command.
  static func withoutMacOSArguments(_ arguments: [String]) -> [String] {
    var kept: [String] = []
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      if argument.hasPrefix("-psn_") {
        index += 1
      } else if argument.hasPrefix("-NS") {
        if index + 1 < arguments.count, ["YES", "NO"].contains(arguments[index + 1]) { index += 2 } else { index += 1 }
      } else {
        kept.append(argument)
        index += 1
      }
    }
    return kept
  }

  /// Nil for anything that is not a console command (the caller decides between the GUI and exit 64).
  static func parse(_ arguments: [String]) -> CLICommand? {
    switch withoutMacOSArguments(arguments) {
    case ["status"]: return .status
    case ["on"]: return .on
    case ["off"]: return .off
    case ["doctor"]: return .doctor
    case ["helper", "install"]: return .helperInstall(developer: false)
    case ["helper", "install", "--developer"]: return .helperInstall(developer: true)
    case ["helper", "uninstall"]: return .helperUninstall
    case ["help"], ["--help"], ["-h"]: return .help
    case ["--headless"]: return .headless
    default: return nil
    }
  }

  /// Runs one command and returns the exit status: 0 ok, 3 app not running, 1 other failure,
  /// 2 password dialog cancelled; `--headless` never returns.
  static func run(_ command: CLICommand) -> Int32 {
    switch command {
    case .status:
      return request(nil) { snapshot in
        print(statusReport(snapshot))
        return 0
      }
    case .on:
      return request(.setEnabled(true)) {
        print(text($0.state))
        return 0
      }
    case .off:
      return request(.setEnabled(false)) {
        print(text($0.state))
        return 0
      }
    case .doctor:
      let report = Doctor.report(Doctor.collect())
      print(report.text)
      return report.exitStatus
    case .helperInstall(let developer):
      if developer {
        warn("Developer mode: any process of this user will be able to control the helper.")
      }
      return install(HelperInstaller().install(developer: developer), done: "Helper installed.")
    case .helperUninstall:
      return install(HelperInstaller().uninstall(), done: "Helper removed.")
    case .help:
      print(usage)
      return 0
    case .headless:
      runHeadless()
    }
  }

  /// The state line and one line per link (hardware port, role, rate, reason), as in the window.
  static func statusReport(_ snapshot: StatusSnapshot) -> String {
    ([text(snapshot.state)] + snapshot.links.map { text($0, among: snapshot.links) }).joined(separator: "\n")
  }

  private static func request(_ command: UserCommand?, _ body: (StatusSnapshot) -> Int32) -> Int32 {
    do {
      return body(try ControlClient.request(command))
    } catch ControlClient.Failure.notRunning {
      warn("Weft is not running")
      return 3
    } catch {
      warn("\(error)")
      return 1
    }
  }

  private static func install(_ result: InstallResult, done: String) -> Int32 {
    switch result {
    case .success:
      print(done)
      return 0
    case .cancelled:
      warn("Cancelled.")
      return 2
    case .failed(let exitCode, let stderr):
      warn("failed (exit \(exitCode)): \(stderr)")
      return 1
    case .notRunningFromBundle:
      warn("not running from Weft.app")
      return 1
    }
  }

  private static func warn(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
}
