import SwiftUI
import WeftCore

/// One link of the Links tab, a section of its grouped form: one value per row, label on the left and the
/// field on the right, as in System Settings. Pickers and toggles send at once; the three number fields send
/// together on "Apply" or Return, each part checked on its own.
struct LinkSettingsRow: View {
  let link: LinkStatus
  @Bindable var draft: LinkDraft
  let model: AppModel

  var body: some View {
    Section {
      rolePicker
      field("links.capacityDown", text: $draft.capacityDown, prompt: "links.auto")
      field("links.capacityUp", text: $draft.capacityUp, prompt: "links.auto")
      field("links.quotaGB", text: $draft.quotaGB, prompt: "links.noLimit")
      Picker(localized("links.period"), selection: $draft.quotaPeriod) {
        Text(localized("period.day")).tag(QuotaPeriod.day)
        Text(localized("period.month")).tag(QuotaPeriod.month)
      }
      // While allowed the link is no longer reported as a duplicate; the switch stays so it can be undone.
      if case .sameRouter = link.reason { useAnywayToggle } else if link.allowDuplicate { useAnywayToggle }
      HStack {
        if let error = draft.capacityError ?? draft.quotaError {
          Text(text(error)).font(.caption).foregroundStyle(.red)
        }
        Spacer()
        Button(localized("apply"), action: applyNumbers)
          .accessibilityLabel("\(localized("apply")): \(link.hardwarePort)")
      }
    } header: {
      header
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      LinkRowView.symbol(link.kind)
      Text(link.hardwarePort).font(.headline)
      Spacer()
      // The kind only when the port's name does not already say it ("Wi-Fi - Wi-Fi").
      Text(link.hardwarePort == text(link.kind) ? text(link.health) : "\(text(link.kind)) \u{B7} \(text(link.health))")
        .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(link.hardwarePort), \(text(link.kind)), \(text(link.health))")
  }

  /// "Default" is nil: the engine uses the role of the link kind.
  private var rolePicker: some View {
    Picker(localized("links.role"), selection: $draft.role) {
      Text(localized("role.default")).tag(nil as LinkRole?)
      ForEach(LinkRole.allCases, id: \.self) { Text(text($0)).tag($0 as LinkRole?) }
    }
    .onChange(of: draft.role) { _, role in model.setRole(linkName: link.name, role) }
  }

  /// Shown while the snapshot reports the duplicate or the user allowed it; flipping it sends
  /// `allowDuplicate`.
  private var useAnywayToggle: some View {
    Toggle(localized("links.useAnyway"), isOn: $draft.useAnyway)
      .onChange(of: draft.useAnyway) { _, on in model.allowDuplicate(linkName: link.name, on) }
  }

  /// A plain field of the grouped form: the label on the left, the number right-aligned, the prompt saying
  /// what an empty field means.
  private func field(_ label: String.LocalizationValue, text: Binding<String>, prompt: String.LocalizationValue)
    -> some View
  {
    TextField(localized(label), text: text, prompt: Text(localized(prompt))).onSubmit(applyNumbers)
  }

  private func applyNumbers() {
    apply(draft.capacity(), to: \.capacityError) { model.setManualCapacity(linkName: link.name, $0) }
    apply(draft.quota(), to: \.quotaError) { model.setQuota(linkName: link.name, $0) }
  }

  /// Success clears the message and sends the value; failure shows the message and sends nothing.
  private func apply<T>(
    _ result: Result<T, FormError>, to error: ReferenceWritableKeyPath<LinkDraft, FormError?>, send: (T) -> Void
  ) {
    switch result {
    case .success(let value):
      draft[keyPath: error] = nil
      send(value)
    case .failure(let problem): draft[keyPath: error] = problem
    }
  }
}
