import SwiftUI
import WeftCore

/// "General": the six switches of `Settings` in three groups, each with what it does under its title; each
/// change sends the whole value.
struct GeneralSettingsView: View {
  let model: AppModel

  var body: some View {
    Form {
      Section(localized("general.traffic")) {
        toggle(\.readSiteNames, "settings.readSiteNames", note: "settings.readSiteNames.note")
        toggle(\.silentTransfer, "settings.silentTransfer", note: "settings.silentTransfer.note")
        toggle(\.swarm, "settings.swarm", note: "settings.swarm.note")
      }
      Section(localized("general.links")) {
        toggle(\.activeProbe, "settings.activeProbe", note: "settings.activeProbe.note")
      }
      Section(localized("general.app")) {
        toggle(\.launchAtLogin, "settings.launchAtLogin")
        toggle(\.updateCheck, "settings.updateCheck", note: "settings.updateCheck.note")
        if let update = model.availableUpdate {
          // A link only, nothing is downloaded or installed.
          LabeledContent(localized("settings.update.available \(update.version)")) {
            Link(localized("settings.update.page"), destination: update.page)
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  /// `WeftCore.Settings`: the name alone is ambiguous with SwiftUI's `Settings` scene.
  /// The note goes under the title, as the grouped form shows a subtitle.
  private func toggle(
    _ keyPath: WritableKeyPath<WeftCore.Settings, Bool>, _ key: String.LocalizationValue,
    note: String.LocalizationValue? = nil
  ) -> some View {
    Toggle(
      isOn: Binding(
        get: { model.snapshot.settings[keyPath: keyPath] },
        set: { on in
          var settings = model.snapshot.settings
          settings[keyPath: keyPath] = on
          model.updateSettings(settings)
        }
      )
    ) {
      Text(localized(key))
      if let note { Text(localized(note)) }
    }
  }
}
