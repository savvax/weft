import SwiftUI
import WeftCore

/// "Rules": the rules in order, each with a delete button, and the add form.
struct RulesSettingsView: View {
  let model: AppModel

  var body: some View {
    let rules = model.snapshot.rules
    Form {
      Section {
        if rules.isEmpty { Text(localized("rules.none")).foregroundStyle(.secondary) }
        ForEach(rules) { rule in ruleRow(rule) }
      } header: {
        Text(localized("tab.rules"))
      }
      RuleFormView(
        draft: model.ruleDraft, linkNames: model.snapshot.links.map(\.name),
        nextID: (rules.map(\.id).max() ?? 0) + 1, model: model)
    }
    .formStyle(.grouped)
  }

  private func ruleRow(_ rule: Rule) -> some View {
    HStack {
      Text(text(rule))
      Spacer()
      Button(role: .destructive) {
        model.removeRule(id: rule.id)
      } label: {
        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("\(localized("rules.remove")): \(text(rule))")
    }
  }
}
