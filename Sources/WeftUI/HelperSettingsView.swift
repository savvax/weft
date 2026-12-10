import SwiftUI
import WeftCore

/// "Helper": the state with its actions, and exactly what root does.
struct HelperSettingsView: View {
  let model: AppModel

  var body: some View {
    Form {
      Section {
        LabeledContent {
          actions
        } label: {
          Label {
            Text(stateLine)
          } icon: {
            (healthy ? Image(systemName: "checkmark.seal.fill") : Image(systemName: "exclamationmark.triangle.fill"))
              .foregroundStyle(healthy ? .green : .orange)
          }
        }
        // A success is already said by the state line above.
        if let action = model.helperAction, action != .succeeded { HelperActionLine(action: action) }
      }
      Section(localized("helper.root.title")) {
        Text(localized("helper.root.intro"))
        BulletList(items: helperTasks())
        Text(localized("helper.root.nothingElse")).foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
  }

  /// Install while there is no working helper, approve a new version, uninstall an installed one. Installing
  /// over a working helper did nothing visible, so that button is not offered then.
  @ViewBuilder
  private var actions: some View {
    HStack {
      switch model.snapshot.state {
      case .helper(.needsApproval):
        Button(localized("helper.approve")) { model.installHelper() }.buttonStyle(.borderedProminent)
      case .helper(.disabledInSettings):
        // Installing again changes nothing: the switch is in System Settings.
        Text(localized("helper.disabledInSettings.hint")).font(.caption).foregroundStyle(.secondary)
      case .helper(.needsUpdate):
        Button(localized("helper.update")) { model.installHelper() }.buttonStyle(.borderedProminent)
      case _ where !healthy:
        Button(localized("helper.install")) { model.installHelper() }.buttonStyle(.borderedProminent)
      default: EmptyView()
      }
      if installed {
        Button(role: .destructive) {
          model.uninstallHelper()
        } label: {
          Text(localized("helper.uninstall"))
        }
      }
    }
    .disabled(busy)
  }

  /// A session reported a version, or the files are on disk (with Weft off no session tells).
  private var installed: Bool { model.snapshot.helperVersion != nil || model.helperInstalled == true }

  /// Installed and no helper problem in the state.
  private var healthy: Bool {
    if case .helper = model.snapshot.state { return false }
    return installed
  }

  private var busy: Bool { model.helperAction?.isRunning == true }

  /// The problem line when there is one; otherwise the version a session reported, or what the files on disk
  /// say; "unknown" before the backend looked.
  private var stateLine: String {
    if case .helper(let problem) = model.snapshot.state { return text(problem) }
    if let version = model.snapshot.helperVersion {
      return String(
        localized: "helper.installed",
        defaultValue: "Installed, version \(Int(version.major)).\(Int(version.minor))", bundle: .module)
    }
    switch model.helperInstalled {
    case true?: return localized("helper.installed.off")
    case false?: return text(HelperProblem.notInstalled)
    case nil: return localized("helper.stateUnknown")
    }
  }
}
