import SwiftUI

/// The Settings window: five tabs, nothing else. One size for all tabs.
public struct SettingsView: View {
  private let model: AppModel

  /// Fits the General tab, the tallest of the short ones, and two links.
  static let height: CGFloat = 560

  public init(model: AppModel) { self.model = model }

  public var body: some View {
    TabView {
      LinksSettingsView(model: model).tabItem { Label(localized("tab.links"), systemImage: "network") }
      RulesSettingsView(model: model)
        .tabItem { Label(localized("tab.rules"), systemImage: "list.bullet.rectangle") }
      GeneralSettingsView(model: model).tabItem { Label(localized("tab.general"), systemImage: "gearshape") }
      HelperSettingsView(model: model).tabItem { Label(localized("tab.helper"), systemImage: "lock.shield") }
      DiagnosticsSettingsView(model: model)
        .tabItem { Label(localized("tab.diagnostics"), systemImage: "stethoscope") }
    }
    // One size for every tab: the window does not jump when switching. A tab scrolls only when its content
    // does not fit (more links, the decision log).
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: 520, height: Self.height)
    // An open settings window is a listener, like the menu.
    .onAppear { model.windowShown() }
    .onDisappear { model.windowHidden() }
  }
}
