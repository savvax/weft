import SwiftUI
import WeftCore

/// The add-rule section of the Rules form: match, action, strict. "Add" goes through `RuleDraft.rule(id:)`; a refusal is shown as text.
struct RuleFormView: View {
  @Bindable var draft: RuleDraft
  let linkNames: [String]
  /// `max id + 1`: the parent owns the rules and computes it.
  let nextID: UInt32
  let model: AppModel

  var body: some View {
    Section(localized("rules.add")) {
      Picker(localized("rules.match"), selection: $draft.match) {
        Text(localized("rules.match.address")).tag(RuleDraft.Match.address)
        Text(localized("rules.match.domain")).tag(RuleDraft.Match.domain)
      }
      switch draft.match {
      case .address:
        TextField(localized("rules.cidr"), text: $draft.address, prompt: Text(verbatim: "10.0.0.0/8"))
        TextField(localized("rules.port"), text: $draft.port, prompt: Text(verbatim: "443"))
      case .domain:
        TextField(localized("rules.domain"), text: $draft.domain, prompt: Text(localized("rules.domain.example")))
      }
      Picker(localized("rules.action"), selection: $draft.action) {
        Text(localized("action.distribute")).tag(RuleDraft.Action.distribute)
        Text(localized("action.only")).tag(RuleDraft.Action.only)
        Text(localized("action.primary")).tag(RuleDraft.Action.primary)
        Text(localized("action.downloader")).tag(RuleDraft.Action.downloader)
      }
      if draft.action == .only {
        Picker(localized("rules.link"), selection: $draft.linkName) {
          Text(localized("rules.link.choose")).tag("")
          ForEach(linkNames, id: \.self) { Text($0).tag($0) }
        }
        // Only `.only` reads "strict" (reject instead of falling back to the normal order).
        Toggle(localized("rules.strict"), isOn: $draft.strict)
      }
      HStack {
        if let error = draft.error { Text(text(error)).font(.caption).foregroundStyle(.red) }
        Spacer()
        Button(localized("rules.addButton"), action: add).keyboardShortcut(.defaultAction)
      }
    }
  }

  private func add() {
    switch draft.rule(id: nextID) {
    case .success(let rule):
      model.addRule(rule)
      draft.clearMatch()
    case .failure(let error): draft.error = error
    }
  }
}
