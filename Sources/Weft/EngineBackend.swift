import Dispatch
import Foundation
import WeftCore
import WeftEngine
import WeftShared
import WeftUI

/// The UI's bridge to the engine: commands hop to `EngineActor`, snapshots hop back to the
/// main actor, and only values cross. Helper installation blocks on a password dialog, calibration on
/// `networkQuality`, so both leave the main actor: never on the main thread, never on the engine queue.
@MainActor final class EngineBackend: Backend {
  private let engine: Engine?
  /// The composition root's listener count: windows and console requests together. Nil in
  /// tests, which then tell the engine directly.
  private let composition: Composition?
  private let installer: HelperInstaller
  private let calibrator: Calibrator
  private let loginItems: LaunchAtLogin
  private let updates: UpdateChecker
  private weak var model: AppModel?
  /// The latest engine snapshot: its links are the ones to calibrate, and it carries the calibration report.
  private var latest = StatusSnapshot.off
  private var calibration: CalibrationReport?
  private var calibrating = false
  /// Snapshots repeat the settings every second; only a change touches the login items.
  private var launchAtLoginApplied: Bool?

  init(
    engine: Engine?, composition: Composition? = nil, installer: HelperInstaller = HelperInstaller(),
    calibrator: Calibrator = Calibrator(),
    loginItems: LaunchAtLogin = LaunchAtLogin(), updates: UpdateChecker = UpdateChecker()
  ) {
    self.engine = engine
    self.composition = composition
    self.installer = installer
    self.calibrator = calibrator
    self.loginItems = loginItems
    self.updates = updates
  }

  func send(_ command: UserCommand) {
    switch command {
    case .installHelper, .uninstallHelper:
      let installer = self.installer
      let installing = command == .installHelper
      // Detached, so the blocking process does not inherit the main actor. The outcome reaches the model
      // on the main actor, which asks the engine to try again after a successful install.
      Task.detached(priority: .userInitiated) {
        let result = installing ? installer.install(developer: false) : installer.uninstall()
        Task { @MainActor in self.installed(result, installing: installing) }
      }
    case .calibrate:
      calibrate()
    case .updateSettings(let settings):
      applyLaunchAtLogin(settings.launchAtLogin)
      forward(command)
    default:
      forward(command)
    }
  }

  /// `InstallResult` is this module's type; the texts are the UI's.
  private static func action(_ result: InstallResult) -> HelperAction {
    switch result {
    case .success: .succeeded
    case .cancelled: .cancelled
    case .failed(let exitCode, let stderr): .failure(exitCode: exitCode, stderr: stderr)
    case .notRunningFromBundle: .notRunningFromBundle
    }
  }

  /// The outcome shows under the action. After a successful install, update or approve the engine is
  /// asked to enable again: the state is still `.helper(_)`, which only an enable can leave,
  /// so "Done." would otherwise sit under the button until the switch is flipped off and on. A removal
  /// changes nothing for the switch. The console's `weft on` never passes here.
  func installed(_ result: InstallResult, installing: Bool) {
    model?.helperActionChanged(Self.action(result))
    lookForHelper()
    if installing, result == .success, case .helper = latest.state { forward(.setEnabled(true)) }
  }

  func setListening(_ on: Bool) {
    if on { lookForHelper() }
    guard let engine else { return }
    Task { @EngineActor in
      if let composition { composition.listener(on) } else { engine.setListening(on) }
    }
  }

  /// The composition root calls this once: every engine snapshot is applied to the model on the main actor.
  func connect(model: AppModel) {
    self.model = model
    lookForHelper()
    guard let engine else { return }
    Task { @EngineActor in
      engine.onSnapshot = { snapshot in Task { @MainActor in self.receive(snapshot) } }
    }
  }

  /// The helper's plist and binary, as `weft doctor` checks them: two `stat` calls, when a window opens.
  private func lookForHelper() {
    let files = FileManager.default
    model?.helperFilesChanged(
      installed: files.fileExists(atPath: HelperProtocol.launchDaemonPlistPath)
        && files.fileExists(atPath: HelperProtocol.installedHelperPath))
  }

  /// Every engine snapshot passes here, the first one from the composition root: the settings' side
  /// effects run (the login item once at start), the last calibration rides along.
  func receive(_ snapshot: StatusSnapshot) {
    latest = snapshot
    applyLaunchAtLogin(snapshot.settings.launchAtLogin)
    updates.check(enabled: snapshot.settings.updateCheck) { version, page in
      Task { @MainActor in self.model?.updateAvailable(version: version, page: page) }
    }
    var shown = snapshot
    shown.calibration = calibration
    model?.apply(shown)
  }

  /// One run at a time, off this thread; each report reaches the model at once instead of with
  /// the next snapshot (the settings window does not listen for per-second snapshots).
  private func calibrate() {
    guard !calibrating else { return }
    calibrating = true
    let calibrator = self.calibrator
    let interfaces = latest.links.map(\.name)
    // A plain queue, not a task: `run` blocks for minutes on the processes, which would sit on one of the
    // few cooperative threads.
    DispatchQueue.global(qos: .userInitiated).async {
      calibrator.run(interfaces: interfaces) { report in Task { @MainActor in self.calibrated(report) } }
    }
  }

  private func calibrated(_ report: CalibrationReport) {
    calibration = report
    if report.phase != .running { calibrating = false }
    if let engine { Task { @EngineActor in engine.calibrated(report) } }
    var shown = latest
    shown.calibration = report
    model?.apply(shown)
  }

  private func applyLaunchAtLogin(_ on: Bool) {
    guard on != launchAtLoginApplied else { return }
    launchAtLoginApplied = on
    loginItems.apply(enabled: on)
  }

  private func forward(_ command: UserCommand) {
    guard let engine else { return }
    Task { @EngineActor in engine.handle(command) }
  }
}
