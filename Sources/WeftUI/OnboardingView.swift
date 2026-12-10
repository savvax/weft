import SwiftUI
import WeftCore

/// The first-run window: what Weft does and does not do, what root gets, the firewall warning,
/// an offer to calibrate, and the two ways out - both end onboarding.
public struct OnboardingView: View {
  public static let windowID = "onboarding"
  public static let title = localized("onboarding.title")

  private let model: AppModel
  @Environment(\.dismissWindow) private var dismissWindow

  public init(model: AppModel) { self.model = model }

  public var body: some View {
    VStack(spacing: 20) {
      VStack(spacing: 10) {
        AppBadge(tint: .accentColor, size: 64)
        Text(Self.title).font(.largeTitle.bold())
      }
      VStack(alignment: .leading, spacing: 12) {
        feature(Image(systemName: "arrow.triangle.merge"), "onboarding.what.1")
        feature(Image(systemName: "laptopcomputer"), "onboarding.what.2")
        feature(Image(systemName: "speedometer"), "onboarding.doesNot.1")
        feature(Image(systemName: "hand.raised"), "onboarding.doesNot.2")
      }
      VStack(alignment: .leading, spacing: 6) {
        Label(localized("onboarding.password.title"), systemImage: "lock.shield").font(.headline)
        Text(localized("helper.root.intro"))
        BulletList(items: helperTasks())
        Text(localized("helper.root.nothingElse")).foregroundStyle(.secondary)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
      Label(localized("onboarding.firewall"), systemImage: "exclamationmark.shield")
        .font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack {
        // Calibration is offered, not pushed: a link beside the two ways out.
        Button(localized("calibrate")) { model.calibrate() }.buttonStyle(.link)
        Spacer()
        Button(localized("later"), action: finish).keyboardShortcut(.cancelAction)
        Button(localized("helper.install"), action: install).buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(28)
    .frame(width: 520)
  }

  private func feature(_ symbol: Image, _ key: String.LocalizationValue) -> some View {
    Label {
      Text(localized(key)).fixedSize(horizontal: false, vertical: true)
    } icon: {
      symbol.foregroundStyle(Color.accentColor).frame(width: 24)
    }
    .font(.body)
  }

  private func install() {
    model.installHelper()
    finish()
  }

  private func finish() {
    model.completeOnboarding()
    dismissWindow(id: Self.windowID)
  }
}
