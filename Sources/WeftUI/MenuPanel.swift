import SwiftUI
import WeftCore

/// The menu-bar window: state and switch, helper action, one row per link, total and chart (only
/// with links: zeros say nothing), what blocks a gain when anything does, settings and quit.
public struct MenuPanel: View {
  private let model: AppModel
  /// A menu-bar app is not active while its panel is open: without this the settings window opens behind
  /// the windows of the active app, where it looks as if the button did nothing.
  private let activate: () -> Void
  private let quit: () -> Void
  @Environment(\.openSettings) private var openSettings

  public init(model: AppModel, activate: @escaping () -> Void = {}, quit: @escaping () -> Void = {}) {
    self.model = model
    self.activate = activate
    self.quit = quit
  }

  public var body: some View {
    let snapshot = model.snapshot
    VStack(alignment: .leading, spacing: 12) {
      header(state: snapshot.state)
      if case .helper(let problem) = snapshot.state { helperSection(problem) }
      if !snapshot.links.isEmpty {
        VStack(spacing: 10) {
          ForEach(Array(snapshot.links.enumerated()), id: \.offset) { _, link in
            LinkRowView(link: link, among: snapshot.links)
          }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        total(snapshot.total)
        SpeedChart(history: snapshot.history, current: snapshot.total.down)
      }
      if !snapshot.gainBlockers.isEmpty { blockers(snapshot.gainBlockers) }
      Divider()
      footer
    }
    .frame(width: 340)
    .padding(14)
    // The switch under load asks first; the system dismisses through the binding.
    .confirmationDialog(
      localized("menu.off.title"),
      isPresented: Binding(get: { model.interrupting != nil }, set: { if !$0 { model.cancelOff() } }),
      titleVisibility: .visible
    ) {
      Button(localized("menu.off.confirm"), role: .destructive) { model.confirmOff() }
      Button(localized("menu.off.cancel"), role: .cancel) { model.cancelOff() }
    } message: {
      Text(Self.offMessage(model.interrupting ?? 0))
    }
    .onAppear { model.windowShown() }
    .onDisappear { model.windowHidden() }
  }

  /// The count last, so one sentence fits every number: `.strings` has no plural forms.
  static func offMessage(_ flows: Int) -> String {
    String(
      localized: "menu.off.message", defaultValue: "Connections that will be interrupted: \(flows)",
      bundle: .module)
  }

  /// Green when links are combined, orange when Weft waits or passes through, red on a helper problem.
  static func tint(_ state: AppState) -> Color {
    switch state {
    case .off: .secondary
    case .starting: .orange
    case .helper: .red
    case .on: isCombining(state) ? .green : .orange
    }
  }

  /// Links are combined for at least one family; the menu bar icon is full strength only then.
  public static func isCombining(_ state: AppState) -> Bool {
    switch state {
    case .on(v4: .capturing, v6: _), .on(v4: _, v6: .capturing): true
    default: false
    }
  }

  private func header(state: AppState) -> some View {
    HStack(spacing: 10) {
      AppBadge(tint: Self.tint(state))
      VStack(alignment: .leading, spacing: 1) {
        Text(localized("app.name")).font(.headline)
        Text(text(state)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      }
      Spacer(minLength: 8)
      Toggle(isOn: Binding(get: { model.snapshot.state != .off }, set: { _ in model.toggle() })) {
        Text(localized("toggle.title"))
      }
      .toggleStyle(.switch)
      .labelsHidden()
      .accessibilityLabel(localized("toggle.title"))
    }
  }

  private func total(_ speed: Rate) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(localized("menu.total")).font(.headline)
      Spacer()
      Label(rate(speed.down), systemImage: "arrow.down").monospacedDigit()
      Label(rate(speed.up), systemImage: "arrow.up").monospacedDigit().foregroundStyle(.secondary)
    }
    .labelStyle(.titleAndIcon)
    .imageScale(.small)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "total", defaultValue: "Total: \(rate(speed.down))", bundle: .module))
  }

  private func blockers(_ blockers: [GainBlocker]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(localized("whyNoGain.title"), systemImage: "lightbulb").font(.subheadline.weight(.semibold))
      BulletList(items: blockers.map(text)).font(.caption).foregroundStyle(.secondary)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 10))
  }

  private var footer: some View {
    HStack {
      Button {
        activate()
        openSettings()
      } label: {
        Label(localized("menu.settings"), systemImage: "gearshape")
      }
      .keyboardShortcut(",")
      Spacer()
      Button(localized("menu.quit"), action: quit).keyboardShortcut("q")
    }
    .buttonStyle(.borderless)
  }

  /// The one action that fixes each helper problem, disabled while the installer runs; `.unavailable` only
  /// has its state line. What is running or how it ended shows under the action.
  @ViewBuilder
  private func helperSection(_ problem: HelperProblem) -> some View {
    Group {
      switch problem {
      case .notInstalled: installButton("helper.install")
      case .needsUpdate: installButton("helper.update")
      case .needsApproval: installButton("helper.approve")
      case .disabledInSettings:
        Text(localized("helper.disabledInSettings.hint")).font(.caption).foregroundStyle(.secondary)
      case .unavailable: EmptyView()
      }
      if let action = model.helperAction { HelperActionLine(action: action) }
    }
  }

  private func installButton(_ key: String.LocalizationValue) -> some View {
    Button(localized(key)) { model.installHelper() }
      .buttonStyle(.borderedProminent)
      .disabled(model.helperAction?.isRunning == true)
  }
}

@available(macOS, deprecated: 27.0, message: "PreviewProvider is deprecated in the macOS 27 SDK; #Preview needs Xcode.")
@MainActor struct MenuPanelPreviews: PreviewProvider {
  static let previews: some View = HStack(alignment: .top, spacing: 16) {
    panel(PreviewBackend.working)
    panel(PreviewBackend.helperNotInstalled)
  }

  private static func panel(_ snapshot: StatusSnapshot) -> some View {
    let model = AppModel(backend: PreviewBackend())
    model.apply(snapshot)
    return MenuPanel(model: model)
  }
}
